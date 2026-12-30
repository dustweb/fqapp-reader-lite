import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:http/http.dart' as http;

import '../models/legado_book_source.dart';
import 'backend_transport.dart' show BackendRequest;
import 'legado_source_store.dart';
import 'legado_webview_client.dart';

/// Parsed Legado URL specification: `url,{"method":"POST","body":"...","headers":{...},"charset":"gbk","webView":true}`.
class LegadoRequestSpec {
  const LegadoRequestSpec({
    required this.url,
    this.method = 'GET',
    this.body,
    this.headers = const {},
    this.charsetName = '',
    this.useWebView = false,
    this.webJs = '',
    this.sourceRegex = '',
    this.webViewDelayTime = 0,
    this.js = '',
    this.bodyJs = '',
    this._retry,
  });

  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;
  final String charsetName;
  final bool useWebView;
  final String webJs;
  final String sourceRegex;
  final int webViewDelayTime;
  final String js;
  final String bodyJs;
  // An explicit 0 disables even the single broken connection recovery.
  final int? _retry;
  int get retry => _retry ?? 0;

  LegadoRequestSpec copyWith({
    String? url,
    bool? useWebView,
    String? webJs,
    String? sourceRegex,
  }) => LegadoRequestSpec(
    url: url ?? this.url,
    method: method,
    body: body,
    headers: headers,
    charsetName: charsetName,
    useWebView: useWebView ?? this.useWebView,
    webJs: webJs ?? this.webJs,
    sourceRegex: sourceRegex ?? this.sourceRegex,
    webViewDelayTime: webViewDelayTime,
    js: js,
    bodyJs: bodyJs,
    retry: _retry,
  );
}

/// Decoded HTTP response returned by [LegadoHttpClient].
class LegadoHttpResponse {
  const LegadoHttpResponse({
    required this.url,
    required this.statusCode,
    required this.body,
    required this.bodyBytes,
    required this.headers,
    this.redirected = false,
  });

  final String url;
  final int statusCode;
  final String body;
  final Uint8List bodyBytes;
  final Map<String, String> headers;
  final bool redirected;

  LegadoHttpResponse withBody(String value) => LegadoHttpResponse(
    url: url,
    statusCode: statusCode,
    body: value,
    bodyBytes: utf8.encode(value),
    headers: headers,
    redirected: redirected,
  );
}

/// Preserve the failure message for callers that handle [StateError], while
/// letting batch downloads distinguish a missing page from a rate limit.
class LegadoHttpStatusError extends StateError {
  LegadoHttpStatusError(this.statusCode, super.message);

  final int statusCode;
}

/// One source operation, including queued session work and JS requests.
/// WebView policy is independent of cancellation (see LegadoBackgroundProbe).
class LegadoHttpCancellation extends BackendRequest {
  static final _key = Object();
  static LegadoHttpCancellation? get current =>
      Zone.current[_key] as LegadoHttpCancellation?;

  Future<T> run<T>(Future<T> Function() task) =>
      runZoned(task, zoneValues: {_key: this});

  void check() {
    if (isCancelled) throw http.RequestAbortedException();
  }

  Future<T> _untilCancelled<T>(Future<T> task) => Future.any<T>([
    task,
    whenCancelled.then<T>((_) => throw http.RequestAbortedException()),
  ]);
}

/// One fixed request window per source, shared by search, reader and prefetch
/// clients. A timer releases waiters without blocking the UI isolate.
class _SourceRequestWindow {
  _SourceRequestWindow(this.limit, this.intervalMs);

  final int limit;
  final int intervalMs;
  int used = 0;
  final expired = Completer<void>();
  late final Timer timer;

  static final _active = <String, _SourceRequestWindow>{};

  static Future<void> acquire(
    LegadoBookSource source,
    Stopwatch? callTimer,
    Duration timeout,
  ) async {
    final fields = source.concurrentRate.split('/');
    if (fields.length > 2) return;
    final limit = fields.length == 1 ? 1 : int.tryParse(fields.first.trim());
    final intervalMs = int.tryParse(fields.last.trim());
    if (limit == null || limit <= 0 || intervalMs == null || intervalMs <= 0) {
      return;
    }
    // Multiple local variants of one website share its request budget.
    final key = source.bookSourceUrl.trim();
    final cancellation = LegadoHttpCancellation.current;
    while (true) {
      LegadoBackgroundProbe.current?.check();
      cancellation?.check();
      var window = _active[key];
      if (window == null ||
          window.limit != limit ||
          window.intervalMs != intervalMs) {
        if (window != null) {
          window.timer.cancel();
          window.expired.complete();
        }
        window = _SourceRequestWindow(limit, intervalMs);
        _active[key] = window;
        window.timer = Timer(Duration(milliseconds: intervalMs), () {
          _active.remove(key)?.expired.complete();
        });
      }
      if (window.used < limit) {
        window.used++;
        return;
      }
      final probe = LegadoBackgroundProbe.current;
      final remaining = callTimer != null && callTimer.isRunning
          ? timeout - callTimer.elapsed
          : null;
      if (remaining != null && remaining <= Duration.zero) {
        throw TimeoutException('书源请求超时', timeout);
      }
      final expired = window.expired.future;
      var wait = probe == null
          ? expired
          : Future.any([expired, probe.abortTrigger]);
      wait = cancellation?._untilCancelled(wait) ?? wait;
      if (remaining != null) wait = wait.timeout(remaining);
      await wait;
    }
  }
}

/// HTTP client implementing Legado URL templates, charset encoding/decoding
/// (UTF-8/GBK/GB18030/Big5), custom headers, and per-source isolated cookies.
class LegadoHttpClient {
  LegadoHttpClient({http.Client? client, LegadoSourceStore? store})
    : _client = client ?? _createClient(),
      _ownsClient = client == null,
      _store = store ?? LegadoSourceStore.instance;

  static const _connectTimeout = Duration(seconds: 15);
  static const callTimeout = Duration(seconds: 60);

  // Keep http.runWithClient and any existing platform overrides. Only apply
  // the connection limit to native clients created inside this factory.
  static http.Client _createClient() {
    final parent = Zone.current;
    return HttpOverrides.runZoned(
      http.Client.new,
      createHttpClient: (context) {
        final client = parent.run(() => HttpClient(context: context));
        final configured = client.connectionTimeout;
        if (configured == null || configured > _connectTimeout) {
          client.connectionTimeout = _connectTimeout;
        }
        return client;
      },
    );
  }

  // Legado's default selects desktop markup. Mobile layouts often use
  // different selectors. Source headers and URL options still take priority.
  static const defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36';

  final http.Client _client;
  final bool _ownsClient;
  final LegadoSourceStore _store;
  bool _closed = false;

  void close() {
    _closed = true;
    if (_ownsClient) _client.close();
  }

  static final _pageToken = RegExp(r'\{\{\s*page\s*\}\}');
  static final _searchTokens = RegExp(
    r'\{\{(?:key|page|baseUrl)\}\}|\bsearch(?:Key|Page)\b(?!\s*=)',
  );

  /// Resolve [rawUrl] against [baseUrl] according to RFC 3986.
  static String resolveUrl(String baseUrl, String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) {
      final scheme = Uri.tryParse(baseUrl)?.scheme ?? 'https';
      return '$scheme:$trimmed';
    }
    // Uri.resolve would otherwise percent-encode options on relative links.
    if (trimmed.contains(',')) {
      // A relative pagination link may contain an unquoted numeric page.
      // Validate its options now, but leave the page for the actual request.
      final (path, options) = splitUrlAndOptions(trimmed, page: 1);
      if (path != trimmed) {
        if (_pageToken.hasMatch(trimmed)) {
          return '${resolveUrl(baseUrl, path)}${trimmed.substring(path.length)}';
        }
        return '${resolveUrl(baseUrl, path)},${jsonEncode(options)}';
      }
    }
    final base = Uri.tryParse(
      baseUrl.contains(',') ? splitUrlAndOptions(baseUrl).$1 : baseUrl.trim(),
    );
    if (base == null) return trimmed;
    try {
      return base.resolve(trimmed).toString();
    } catch (_) {
      return trimmed;
    }
  }

  /// Encode [value] using the requested charset (`gbk`/`gb2312`/`gb18030`/UTF-8)
  /// as percent-encoded URI bytes, matching Legado's `charset` URL option.
  static String encodeQueryComponent(String value, {String charsetName = ''}) {
    final cs = charsetName.trim().toLowerCase();
    if (cs == 'gbk' || cs == 'gb2312' || cs == 'gb18030') {
      final bytes = gbk.encode(value);
      final sb = StringBuffer();
      for (final b in bytes) {
        final isUnreserved =
            (b >= 0x41 && b <= 0x5A) ||
            (b >= 0x61 && b <= 0x7A) ||
            (b >= 0x30 && b <= 0x39) ||
            b == 0x2D ||
            b == 0x5F ||
            b == 0x2E ||
            b == 0x7E;
        if (isUnreserved) {
          sb.writeCharCode(b);
        } else {
          sb.write('%${b.toRadixString(16).toUpperCase().padLeft(2, '0')}');
        }
      }
      return sb.toString();
    }
    return Uri.encodeComponent(value);
  }

  /// Split a Legado URL expression into URL part and optional trailing JSON
  /// option object (`url,{...}`).
  static (String urlPart, Map<String, dynamic> options) splitUrlAndOptions(
    String rawExpr, {
    int? page,
  }) {
    // Page is numeric, so it can occur outside JSON strings. Keep the search
    // key untouched until we can escape it according to the body type.
    Map<String, dynamic>? parseOptions(String raw) => _tryDecodeLooseJsonObject(
      page == null ? raw : raw.replaceAll(_pageToken, '$page'),
    );

    final trimmed = rawExpr.trim();
    final commaBrace = trimmed.indexOf(',{');
    if (commaBrace > 0) {
      final urlPart = trimmed.substring(0, commaBrace).trim();
      final optStr = trimmed.substring(commaBrace + 1).trim();
      final parsed = parseOptions(optStr);
      if (parsed != null) {
        return (urlPart, parsed);
      }
    }
    // Also support `, {` with whitespace between comma and brace.
    final m = RegExp(r',\s*(\{[\s\S]*\})$').firstMatch(trimmed);
    if (m != null) {
      final urlPart = trimmed.substring(0, m.start).trim();
      final parsed = parseOptions(m.group(1)!);
      if (parsed != null) {
        return (urlPart, parsed);
      }
    }
    return (trimmed, const {});
  }

  static Map<String, dynamic>? _tryDecodeLooseJsonObject(String raw) {
    try {
      final v = jsonDecode(raw);
      if (v is Map) return v.cast<String, dynamic>();
    } catch (_) {
      // Community Legado sources occasionally use single quotes or unquoted keys.
      try {
        var fixed = raw.replaceAll("'", '"');
        fixed = fixed.replaceAllMapped(
          RegExp(r'([{,]\s*)([a-zA-Z_][a-zA-Z0-9_]*)(\s*:)'),
          (m) => '${m[1]}"${m[2]}"${m[3]}',
        );
        final v = jsonDecode(fixed);
        if (v is Map) return v.cast<String, dynamic>();
      } catch (_) {}
    }
    return null;
  }

  /// Parse a Legado `header` JSON string (or loginHeader JSON) into a flat map.
  static Map<String, String> parseHeaderString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const {};
    final map = _tryDecodeLooseJsonObject(trimmed);
    if (map == null) return const {};
    return {
      for (final e in map.entries)
        if (e.key.trim().isNotEmpty) e.key.trim(): e.value.toString(),
    };
  }

  /// Build a [LegadoRequestSpec] from a Legado URL template string, replacing
  /// `{{key}}`, `{{page}}`, `{{baseUrl}}`, and optional custom [variables].
  static LegadoRequestSpec buildRequestSpec(
    String rawTemplate, {
    required String baseUrl,
    String key = '',
    int page = 1,
    Map<String, String> variables = const {},
    Map<String, String> sourceHeaders = const {},
  }) {
    final (rawUrlPart, opts) = splitUrlAndOptions(rawTemplate, page: page);
    final charsetName = (opts['charset'] ?? '').toString().trim();
    final encodedKey = encodeQueryComponent(key, charsetName: charsetName);

    String interpolate(String input, {required bool encodeKey}) {
      // Expand once, keeping query/form names like searchKey={{key}} and
      // literal placeholder names inside the user's keyword intact.
      var out = input.replaceAllMapped(_searchTokens, (match) {
        return switch (match[0]) {
          '{{key}}' || 'searchKey' => encodeKey ? encodedKey : key,
          '{{page}}' || 'searchPage' => '$page',
          _ => baseUrl,
        };
      });
      // Reuse the last alternative for later pages.
      out = out.replaceAllMapped(RegExp(r'<([^<>]*,[^<>]*)>'), (m) {
        final choices = m.group(1)!.split(',');
        return choices[(page - 1).clamp(0, choices.length - 1)].trim();
      });
      // Replace `{{@get:{k}}}` and `{{k}}` from variables.
      out = out.replaceAllMapped(
        RegExp(r'\{\{@get:\{?([^}\s]+)\}?\}\}'),
        (m) => variables[m.group(1)] ?? '',
      );
      for (final entry in variables.entries) {
        out = out.replaceAll('{{${entry.key}}}', entry.value);
      }
      return out;
    }

    final resolvedUrl = resolveUrl(
      baseUrl,
      interpolate(rawUrlPart, encodeKey: true),
    );
    final method = (opts['method'] ?? 'GET').toString().trim().toUpperCase();
    final value = opts['body'];
    // Expand JSON string values before encoding. Quotes and newlines in a
    // search key must stay inside their original JSON string.
    Object? interpolateJson(Object? item) {
      if (item is String) return interpolate(item, encodeKey: false);
      if (item is List) return item.map(interpolateJson).toList();
      if (item is Map) {
        return {
          for (final entry in item.entries)
            entry.key: interpolateJson(entry.value),
        };
      }
      return item;
    }

    String? body;
    if (value is Map || value is List) {
      body = jsonEncode(interpolateJson(value));
    } else if (value != null) {
      final rawBody = value.toString();
      final structured =
          rawBody.trimLeft().startsWith('{') ||
          rawBody.trimLeft().startsWith('[');
      if (structured) {
        try {
          body = jsonEncode(interpolateJson(jsonDecode(rawBody)));
        } on FormatException {
          // Some templates contain raw numeric expressions such as {{page}}.
          body = interpolate(rawBody, encodeKey: false);
        }
      } else {
        body = interpolate(rawBody, encodeKey: true);
      }
    }

    final headers = <String, String>{'User-Agent': defaultUserAgent};
    mergeHeaders(headers, sourceHeaders);
    final optHeaders = opts['headers'];
    if (optHeaders is Map || optHeaders is String) {
      final extra = optHeaders is Map
          ? optHeaders
          : parseHeaderString(optHeaders.toString());
      mergeHeaders(headers, {
        for (final entry in extra.entries)
          entry.key.toString(): interpolate(
            entry.value.toString(),
            encodeKey: false,
          ),
      });
    }
    final webView = opts['webView']?.toString().trim().toLowerCase() ?? '';
    final useWebView =
        webView.isNotEmpty && webView != 'false' && webView != '0';
    final webJs = (opts['webJs'] ?? '').toString().trim();
    final sourceRegex = (opts['sourceRegex'] ?? '').toString().trim();

    return LegadoRequestSpec(
      url: resolvedUrl,
      method: method.isEmpty ? 'GET' : method,
      body: body,
      headers: headers,
      charsetName: charsetName,
      useWebView: useWebView,
      webJs: webJs,
      sourceRegex: sourceRegex,
      webViewDelayTime: (int.tryParse('${opts['webViewDelayTime']}') ?? 0)
          .clamp(0, 30000),
      retry: int.tryParse('${opts['retry']}')?.clamp(0, 3),
      js: (opts['js'] ?? '').toString().trim(),
      bodyJs: (opts['bodyJs'] ?? '').toString().trim(),
    );
  }

  static void mergeHeaders(
    Map<String, String> target,
    Map<String, String> extra,
  ) {
    for (final entry in extra.entries) {
      final name = entry.key.trim();
      if (name.isEmpty) continue;
      target.removeWhere((key, _) => key.toLowerCase() == name.toLowerCase());
      target[name] = entry.value;
    }
  }

  /// Decode HTTP response bytes respecting explicit [charsetHint], response
  /// `Content-Type` header, and HTML `<meta charset=...>` declaration.
  static String decodeResponseBytes(
    Uint8List bytes, {
    String charsetHint = '',
    String contentType = '',
  }) {
    String detected = charsetHint.trim().toLowerCase();
    if (detected.isEmpty) {
      final ctMatch = RegExp(
        r'charset=([a-zA-Z0-9_-]+)',
        caseSensitive: false,
      ).firstMatch(contentType);
      if (ctMatch != null) {
        detected = ctMatch.group(1)!.toLowerCase();
      }
    }
    if (detected.isEmpty && bytes.isNotEmpty) {
      final headLen = bytes.length < 2048 ? bytes.length : 2048;
      final headAscii = latin1.decode(bytes.sublist(0, headLen));
      final metaMatch = RegExp(
        r'<meta[^>]+charset=["\x27]?\s*([a-zA-Z0-9_-]+)',
        caseSensitive: false,
      ).firstMatch(headAscii);
      if (metaMatch != null) {
        detected = metaMatch.group(1)!.toLowerCase();
      }
    }

    if (detected == 'gbk' ||
        detected == 'gb2312' ||
        detected == 'gb18030' ||
        detected == 'gb_2312-80') {
      try {
        return gbk.decode(bytes);
      } catch (_) {}
    }
    if (detected == 'big5') {
      try {
        final enc = Charset.getByName('big5');
        if (enc != null) return enc.decode(bytes);
      } catch (_) {}
    }
    try {
      return utf8.decode(bytes);
    } catch (_) {
      try {
        return gbk.decode(bytes);
      } catch (_) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    }
  }

  /// Execute an HTTP request scoped to [source] with isolated cookies and
  /// login headers. Never touches host Fanqie cookies or account state.
  ///
  /// Book operations supply [bookStage] to check the response before applying
  /// selectors. JS and login scripts need the original HTTP status and body.
  /// Domain checks disable [followRedirects] to inspect the origin's own reply.
  Future<LegadoHttpResponse> send(
    LegadoRequestSpec spec, {
    LegadoBookSource? source,
    Duration timeout = callTimeout,
    String? bookStage,
    bool deferStatusCheck = false,
    bool followRedirects = true,
  }) async {
    final webView = spec.useWebView && source != null;
    final version = source == null
        ? null
        : _store.sessionVersion(source.sourceKey);
    if (!const {'GET', 'HEAD', 'POST'}.contains(spec.method) || webView) {
      final response = await _sendOnce(
        spec,
        source,
        timeout,
        version: version,
        followRedirects: followRedirects && source == null,
      );
      if (bookStage != null && !deferStatusCheck) {
        checkStatus(response, bookStage, webView: webView);
      }
      return response;
    }

    final enabledSource =
        source != null && _store.findByUrl(source.sourceId)?.enabled == true
        ? source
        : null;
    var current = spec;
    var sameOrigin = true;
    // A redirect is part of the same call. An explicit retry starts a new
    // call, while recovery from a dropped connection shares the deadline.
    final callTimer = Stopwatch();
    final seen = <(String, Uri)>{};
    for (var hop = 0; ; hop++) {
      final uri = Uri.parse(current.url);
      seen.add((current.method, uri.removeFragment()));
      final response = await _sendOnce(
        current,
        source,
        timeout,
        version: version,
        followRedirects: false,
        redirected: hop != 0,
        allowSourceHeaders: sameOrigin,
        callTimer: callTimer,
        recover:
            bookStage != null && spec.method != 'POST' && spec._retry == null,
      );
      final status = response.statusCode;
      if (!followRedirects || status < 300 || status >= 400) {
        if (bookStage != null && !deferStatusCheck) {
          checkStatus(response, bookStage);
        }
        return response;
      }
      final prefix = '${bookStage ?? '脚本请求'}失败（HTTP $status）';
      final canFollow = current.method == 'POST'
          ? const {301, 302, 303}.contains(status)
          : const {301, 302, 303, 307, 308}.contains(status);
      // Keep raw non-redirect statuses (e.g. 304) and POST responses
      // available to scripts. Like IOClient, only follow a script POST on 303.
      if (bookStage == null &&
          (!canFollow || (current.method == 'POST' && status != 303))) {
        return response;
      }
      if (!canFollow) throw StateError('$prefix，无法自动完成该跳转');
      if (hop >= 5) throw StateError('$prefix，跳转次数超过 5 次');
      final location = response.headers.entries
          .where((entry) => entry.key.toLowerCase() == 'location')
          .firstOrNull
          ?.value
          .trim();
      if (location == null || location.isEmpty) {
        if (bookStage == null) return response;
        throw StateError('$prefix，缺少跳转地址');
      }
      final Uri target;
      try {
        target = uri.resolve(location).removeFragment();
      } on FormatException {
        throw StateError('$prefix，跳转地址无效');
      }
      if ((target.scheme != 'http' && target.scheme != 'https') ||
          target.host.isEmpty ||
          target.userInfo.isNotEmpty) {
        throw StateError('$prefix，跳转地址无效');
      }
      // A public GET may move domains. Once it leaves the original origin,
      // never reattach source headers or store cookies from the new site.
      sameOrigin = sameOrigin && target.origin == uri.origin;
      if (!sameOrigin && spec.method == 'POST') {
        throw StateError('$prefix，书源要求跨站跳转，已停止请求');
      }
      final method = spec.method == 'HEAD' ? 'HEAD' : 'GET';
      if (seen.contains((method, target))) {
        throw StateError('$prefix，检测到循环跳转');
      }
      if (enabledSource != null &&
          _store.findByUrl(enabledSource.sourceId)?.enabled != true) {
        throw StateError('书源「${enabledSource.bookSourceName}」已禁用或移除');
      }
      current = LegadoRequestSpec(
        url: target.toString(),
        method: method,
        headers: sameOrigin ? spec.headers : const {},
        charsetName: spec.charsetName,
        retry: spec.method == 'POST' ? spec.retry : spec._retry,
      );
    }
  }

  static void checkStatus(
    LegadoHttpResponse response,
    String stage, {
    bool webView = false,
  }) {
    final status = response.statusCode;
    if (status >= 200 && status < 300) return;
    // Some native WebViews only report the rendered DOM/JS result.
    if (webView && status == 0 && response.body.trim().isNotEmpty) return;
    final reason = switch (status) {
      0 => '未取得有效响应',
      400 => '请求参数错误，请检查书源规则',
      401 => '站点要求登录',
      403 => '站点拒绝访问',
      404 => '页面不存在，请检查书源地址',
      408 => '站点响应超时',
      429 => '请求过于频繁，请稍后重试',
      >= 300 && < 400 => '网页跳转未完成',
      >= 500 && < 600 => '站点服务异常，请稍后重试',
      _ => '站点返回异常状态',
    };
    throw LegadoHttpStatusError(status, '$stage失败（HTTP $status），$reason');
  }

  Future<LegadoHttpResponse> _sendOnce(
    LegadoRequestSpec spec,
    LegadoBookSource? source,
    Duration timeout, {
    required bool followRedirects,
    required int? version,
    bool redirected = false,
    bool allowSourceHeaders = true,
    Stopwatch? callTimer,
    bool recover = false,
  }) async {
    // A source may opt into bounded retries. Each attempt still passes the
    // rate limiter and cancellation checks. Never replay a form or WebView.
    final read =
        !spec.useWebView && (spec.method == 'GET' || spec.method == 'HEAD');
    final retries = read ? spec.retry.clamp(0, 3) : 0;
    final wasEnabled =
        (retries > 0 || recover) &&
        source != null &&
        _store.findByUrl(source.sourceId)?.enabled == true;
    for (var attempt = 0; ; attempt++) {
      if (attempt > 0) {
        LegadoBackgroundProbe.current?.check();
        if (retries > 0) {
          callTimer
            ?..stop()
            ..reset();
        }
        if (wasEnabled && _store.findByUrl(source.sourceId)?.enabled != true) {
          throw StateError('书源「${source.bookSourceName}」已禁用或移除');
        }
      }
      try {
        final response = await _attempt(
          spec,
          source,
          timeout,
          followRedirects: followRedirects,
          version: version,
          redirected: redirected,
          allowSourceHeaders: allowSourceHeaders,
          callTimer: callTimer,
        );
        if (attempt >= retries ||
            !const {408, 500, 502, 503, 504}.contains(response.statusCode)) {
          return response;
        }
      } on http.ClientException catch (error) {
        if (error is http.RequestAbortedException) rethrow;
        // IOClient reports EOF before a response as a ClientException. Do
        // not implicitly retry HTTP errors, timeouts or partial bodies.
        final earlyClose =
            error.message ==
                'Connection closed before full header was received' ||
            error.message == 'Connection closed before response was received';
        if (attempt >= retries && !(recover && attempt == 0 && earlyClose)) {
          rethrow;
        }
      } on TimeoutException {
        if (attempt >= retries) rethrow;
      }
    }
  }

  Future<LegadoHttpResponse> _attempt(
    LegadoRequestSpec spec,
    LegadoBookSource? source,
    Duration timeout, {
    required bool followRedirects,
    required int? version,
    bool redirected = false,
    required bool allowSourceHeaders,
    required Stopwatch? callTimer,
  }) async {
    final probe = LegadoBackgroundProbe.current;
    final cancellation = LegadoHttpCancellation.current;
    probe?.check();
    cancellation?.check();
    final uri = Uri.parse(spec.url);
    final headers = <String, String>{...spec.headers};

    if (source != null && source.concurrentRate.trim().isNotEmpty) {
      final wasEnabled = _store.findByUrl(source.sourceId)?.enabled == true;
      await _SourceRequestWindow.acquire(source, callTimer, timeout);
      if (wasEnabled && _store.findByUrl(source.sourceId)?.enabled != true) {
        throw StateError('书源「${source.bookSourceName}」已禁用或移除');
      }
    }
    if (_closed) throw StateError('书源请求已关闭');
    // A source may explicitly request a separate API or image host. Keep its
    // URL-specific headers but never mix two origins in the saved state.
    final useSourceState =
        source != null && allowSourceHeaders && source.sharesOrigin(uri);
    if (useSourceState) {
      try {
        final loginHdr = await _store.getLoginHeader(source.sourceKey);
        if (loginHdr.isNotEmpty) {
          mergeHeaders(headers, parseHeaderString(loginHdr));
        }
      } catch (_) {
        // Optional per-source login header storage failure must not fail requests.
      }
      if (source.enabledCookieJar) {
        try {
          final cookie = await _store.getCookieHeader(source.sourceKey);
          if (cookie.isNotEmpty) {
            final key = headers.keys
                .where((k) => k.toLowerCase() == 'cookie')
                .firstOrNull;
            if (key == null) {
              headers['Cookie'] = cookie;
            } else if (!spec.useWebView && headers[key]!.trim().isNotEmpty) {
              headers[key] = _mergeCookies(cookie, headers[key]!);
            }
          }
        } catch (_) {
          // Optional cookie jar failure degrades to cookieless request.
        }
      }
    }

    probe?.check();
    cancellation?.check();
    if (source != null && version != _store.sessionVersion(source.sourceKey)) {
      throw StateError('书源「${source.bookSourceName}」登录状态已清除，请重新请求');
    }
    if (spec.useWebView && source != null) {
      final wv = await LegadoWebViewClient.fetch(
        request: cancellation,
        source: source,
        url: spec.url,
        method: spec.method,
        body: spec.body,
        js: spec.webJs.isEmpty ? null : spec.webJs,
        sourceRegex: spec.sourceRegex.isEmpty ? null : spec.sourceRegex,
        webViewDelayTime: spec.webViewDelayTime,
        headers: headers,
        store: _store,
      );
      final bodyText = spec.sourceRegex.isNotEmpty && wv.overrideUrl.isNotEmpty
          ? wv.overrideUrl
          : wv.jsResult.isNotEmpty
          ? wv.jsResult
          : wv.html;
      return LegadoHttpResponse(
        url: wv.url.isNotEmpty ? wv.url : spec.url,
        redirected: wv.url.isNotEmpty && wv.url != spec.url,
        statusCode: wv.statusCode,
        body: bodyText,
        bodyBytes: Uint8List.fromList(utf8.encode(bodyText)),
        headers: wv.cookieHeader.isEmpty
            ? const {}
            : {'set-cookie': wv.cookieHeader},
      );
    }

    final abort = Completer<void>();
    final req = http.AbortableRequest(
      spec.method,
      uri,
      abortTrigger: probe == null
          ? abort.future
          : Future.any([probe.abortTrigger, abort.future]),
    );
    req.followRedirects = followRedirects;
    if (redirected) {
      // Redirects in checked mode never replay a request body.
      headers.removeWhere((name, _) {
        final key = name.toLowerCase();
        return key.startsWith('content-') ||
            key == 'transfer-encoding' ||
            key == 'expect';
      });
    }
    req.headers.addAll(headers);
    req.headers.putIfAbsent('User-Agent', () => defaultUserAgent);
    req.headers.putIfAbsent('Cache-Control', () => 'no-cache');
    final connection = req.headers.putIfAbsent(
      'Connection',
      () => 'Keep-Alive',
    );
    if (connection.toLowerCase() == 'keep-alive') {
      req.headers.putIfAbsent('Keep-Alive', () => '300');
    }
    if (spec.body != null && spec.method != 'GET' && spec.method != 'HEAD') {
      final cs = spec.charsetName.toLowerCase();
      if (cs == 'gbk' || cs == 'gb2312' || cs == 'gb18030') {
        req.bodyBytes = gbk.encode(spec.body!);
      } else {
        req.bodyBytes = utf8.encode(spec.body!);
      }
      if (!req.headers.keys.any((k) => k.toLowerCase() == 'content-type')) {
        req.headers['Content-Type'] =
            spec.body!.trimLeft().startsWith('{') ||
                spec.body!.trimLeft().startsWith('[')
            ? 'application/json; charset=utf-8'
            : 'application/x-www-form-urlencoded';
      }
    }

    // Start after the initial rate-limit wait. Subsequent attempts must
    // still fit the original budget, including any additional waits.
    callTimer?.start();
    final remaining = timeout - (callTimer?.elapsed ?? Duration.zero);
    if (remaining <= Duration.zero) throw TimeoutException('书源请求超时', timeout);
    // Headers and body share one budget. Waiting for headers alone must not
    // use the shorter socket-connect timeout or restart the clock on success.
    final pending = _client.send(req).then((response) async {
      // A client may attach to the abort signal only after TCP connect.
      if (abort.isCompleted) {
        await response.stream.listen((_) {}).cancel();
        throw http.RequestAbortedException(uri);
      }
      return (response, await response.stream.toBytes());
    });
    late final (http.StreamedResponse, Uint8List) result;
    try {
      final read = probe?.untilCancelled(pending) ?? pending;
      result = await (cancellation?._untilCancelled(read) ?? read).timeout(
        remaining,
      );
    } catch (_) {
      abort.complete();
      rethrow;
    }
    final (streamed, bytes) = result;
    probe?.check();
    cancellation?.check();
    final respHeaders = <String, String>{...streamed.headers};

    if (useSourceState &&
        source.enabledCookieJar &&
        version == _store.sessionVersion(source.sourceKey)) {
      // package:http joins multiple Set-Cookie fields with commas. Its
      // splitter handles the comma inside an Expires date correctly.
      final setCookie = streamed.headersSplitValues['set-cookie'];
      if (setCookie != null && setCookie.isNotEmpty) {
        try {
          await _store.applySetCookies(source.sourceKey, setCookie);
        } catch (_) {
          // Cookie persistence failure must not discard a successful HTTP response.
        }
      }
    }

    final body = decodeResponseBytes(
      bytes,
      charsetHint: spec.charsetName,
      contentType: respHeaders['content-type'] ?? '',
    );

    // IOClient can report the last Location header verbatim. Resolve it
    // before using it as the base for relative book and chapter links.
    final responseUri = switch (streamed) {
      http.BaseResponseWithUrl(:final url) => url,
      _ => streamed.request?.url ?? uri,
    };
    final finalUri = responseUri.hasScheme
        ? responseUri
        : uri.resolveUri(responseUri);
    return LegadoHttpResponse(
      url: finalUri.toString(),
      redirected: redirected || streamed.isRedirect || finalUri != uri,
      statusCode: streamed.statusCode,
      body: body,
      bodyBytes: bytes,
      headers: respHeaders,
    );
  }

  static String _mergeCookies(String stored, String explicit) {
    final values = <String, String>{};
    for (final part in [...stored.split(';'), ...explicit.split(';')]) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      values[part.substring(0, eq).trim()] = part.substring(eq + 1).trim();
    }
    return values.entries.map((p) => '${p.key}=${p.value}').join('; ');
  }
}
