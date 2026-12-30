import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:js_interpreter/js_interpreter.dart' show JSParser;

import '../models/legado_book_source.dart';
import 'backend_transport.dart' show BackendRequest;
import 'legado_source_store.dart';

/// Restrict one background operation, including requests from nested JS.
/// A foreground reader may use the same service and WebView concurrently.
class LegadoBackgroundProbe {
  LegadoBackgroundProbe(this.isCurrent);

  final bool Function() isCurrent;
  final _stop = Completer<void>();
  bool _requiresInteraction = false;
  static final _key = Object();
  static LegadoBackgroundProbe? get current =>
      Zone.current[_key] as LegadoBackgroundProbe?;

  Future<void> get abortTrigger => _stop.future;

  void cancel() {
    if (!_stop.isCompleted) _stop.complete();
  }

  void check() {
    if (_requiresInteraction) {
      throw const LegadoWebViewUnavailableException('书架查更需要手动验证，请打开图书');
    }
    if (_stop.isCompleted || !isCurrent()) throw StateError('已停止书架查更');
  }

  /// Stop waiting promptly even if an injected client ignores abortTrigger.
  /// Put the deadline outside the race so cancellation clears its timer.
  Future<T> untilCancelled<T>(Future<T> task) => Future.any<T>([
    task,
    abortTrigger.then<T>((_) => throw StateError('已取消后台检测')),
  ]);

  Future<T> run<T>(Duration timeout, Future<T> Function() task) async {
    try {
      check();
      return await untilCancelled(
        runZoned(task, zoneValues: {_key: this}),
      ).timeout(timeout);
    } finally {
      cancel();
    }
  }
}

/// Explicit exception thrown when native WebView fetching is unavailable on the
/// current platform (e.g. desktop without a WebView bridge or headless tests)
/// or cancelled by the user. Callers must surface this clearly instead of
/// pretending success.
class LegadoWebViewUnavailableException implements Exception {
  const LegadoWebViewUnavailableException(
    this.message, {
    this.cancelled = false,
  });

  final String message;
  final bool cancelled;

  @override
  String toString() => message;
}

/// Result returned by a real native WebView render/fetch pass.
class LegadoWebViewResult {
  const LegadoWebViewResult({
    required this.url,
    required this.html,
    this.cookieHeader = '',
    this.jsResult = '',
    this.overrideUrl = '',
    this.statusCode = 200,
  });

  final String url;
  final String html;
  final String cookieHeader;
  final String jsResult;
  final String overrideUrl;
  final int statusCode;
}

typedef LegadoWebViewHandler =
    Future<LegadoWebViewResult> Function({
      required LegadoBookSource source,
      String? url,
      String? html,
      String? method,
      String? body,
      String? js,
      String? sourceRegex,
      String? title,
      Map<String, String> headers,
      String initialCookie,
      bool interactive,
    });

/// Real native WebView fetch bridge for Legado JSON book sources:
/// - Routes `java.webView`, `java.webViewGetSource`, `java.webViewGetOverrideUrl`,
///   `java.startBrowser` / `java.startBrowserAwait`, URL `{"webView":true}`, and
///   `ruleContent.webJs` to a visible interactive native WebView on Android/iOS.
/// - Writes back cookies strictly per [LegadoBookSource.sourceKey], refusing
///   protected Fanqie/Bytedance hosts so user's real Fanqie account login state
///   is never touched or leaked.
/// - Explicitly degrades with [LegadoWebViewUnavailableException] on desktop
///   platforms without a native WebView host rather than faking success.
class LegadoWebViewClient {
  LegadoWebViewClient._();

  static const MethodChannel _channel = MethodChannel('fqapp/legado_webview');

  /// Test hook allowing unit tests to verify WebView routing, cookie isolation,
  /// and desktop degradation without requiring a device platform channel.
  @visibleForTesting
  static LegadoWebViewHandler? debugHandler;

  /// Hosts belonging to the built-in Fanqie account login flow. Legado WebView
  /// fetch strictly refuses to read, write, or clear cookies for these hosts.
  static const List<String> _protectedHostSuffixes = [
    'fanqienovel.com',
    'fqnovel.com',
    'snssdk.com',
    'bytedance.com',
    'toutiao.com',
    'douyin.com',
  ];

  static bool isProtectedHost(String urlOrHost) {
    final host = (Uri.tryParse(urlOrHost)?.host ?? urlOrHost)
        .trim()
        .toLowerCase();
    if (host.isEmpty) return false;
    for (final suffix in _protectedHostSuffixes) {
      if (host == suffix || host.endsWith('.$suffix')) return true;
    }
    return false;
  }

  static bool get isNativeSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static Future<LegadoWebViewResult> fetch({
    required LegadoBookSource source,
    BackendRequest? request,
    String? url,
    String? html,
    String method = 'GET',
    String? body,
    String? js,
    String? sourceRegex,
    int webViewDelayTime = 0,
    String? title,
    Map<String, String> headers = const {},
    bool interactive = false,
    LegadoSourceStore? store,
  }) async {
    void checkCancelled() {
      if (request?.isCancelled == true) throw http.RequestAbortedException();
    }

    // A native WebView may outlive the originating search. Stop waiting and
    // discard its late cookies even when the platform cannot close the view.
    Future<T> waitForPage<T>(Future<T> page) => request == null
        ? page
        : Future.any([
            page,
            request.whenCancelled.then<T>(
              (_) => throw http.RequestAbortedException(),
            ),
          ]);

    checkCancelled();
    final probe = LegadoBackgroundProbe.current;
    if (probe != null) {
      // Some optional JS rules catch platform errors. Keep this probe
      // invalidated so its partial directory cannot be committed later.
      probe._requiresInteraction = true;
      probe.check();
    }
    final activeStore = store ?? LegadoSourceStore.instance;
    final version = activeStore.sessionVersion(source.sourceKey);
    final targetUrl = (url ?? '').trim();
    final useSourceState =
        source.enabledCookieJar &&
        source.sharesOrigin(Uri.tryParse(targetUrl)) &&
        !isProtectedHost(targetUrl);
    final initialCookie = useSourceState
        ? await activeStore.getCookieHeader(source.sourceKey)
        : '';
    checkCancelled();
    if (version != activeStore.sessionVersion(source.sourceKey)) {
      throw const LegadoWebViewUnavailableException('书源登录状态已清除，请重新打开页面');
    }

    final override = debugHandler;
    LegadoWebViewResult result;
    if (override != null) {
      result = await waitForPage(
        override(
          source: source,
          url: targetUrl.isEmpty ? null : targetUrl,
          html: html,
          method: method,
          body: body,
          js: js,
          sourceRegex: sourceRegex,
          title: title,
          headers: headers,
          initialCookie: initialCookie,
          interactive: interactive,
        ),
      );
    } else {
      if (!isNativeSupportedPlatform) {
        throw LegadoWebViewUnavailableException(
          '当前桌面端（${Platform.operatingSystem}）未提供原生 WebView 抓取环境，'
          '无法执行「${source.bookSourceName}」的 WebView 渲染/人机验证（已明确降级，未伪装成功）。',
        );
      }
      try {
        // Legado webJs accepts both a final JS expression and a function body.
        final evaluate = scriptForEvaluation(js);
        final raw = await waitForPage(
          _channel.invokeMapMethod<String, dynamic>('fetch', {
            'sourceName': source.bookSourceName,
            'sourceUrl': source.bookSourceUrl,
            'sourceKey': source.sourceKey,
            'url': targetUrl,
            'html': html ?? '',
            'method': method.toUpperCase(),
            'body': body ?? '',
            'js': evaluate,
            'sourceRegex': sourceRegex ?? '',
            'webViewDelayTime': webViewDelayTime.clamp(0, 30000),
            'title': (title != null && title.trim().isNotEmpty)
                ? title.trim()
                : '${source.bookSourceName} · WebView',
            'headers': headers,
            'initialCookie': initialCookie,
            'interactive': interactive,
          }),
        );
        if (raw == null) {
          throw const LegadoWebViewUnavailableException(
            '用户取消了 WebView 验证抓取',
            cancelled: true,
          );
        }
        result = LegadoWebViewResult(
          url: (raw['url'] ?? targetUrl).toString(),
          html: (raw['html'] ?? '').toString(),
          cookieHeader: (raw['cookie'] ?? '').toString(),
          jsResult: (raw['jsResult'] ?? '').toString(),
          overrideUrl: (raw['overrideUrl'] ?? '').toString(),
          statusCode: (raw['statusCode'] as num?)?.toInt() ?? 200,
        );
      } on MissingPluginException {
        throw LegadoWebViewUnavailableException(
          '当前平台未注册原生 WebView 抓取通道（fqapp/legado_webview），已明确降级。',
        );
      } on PlatformException catch (e) {
        if (e.code == 'CANCELLED') {
          throw const LegadoWebViewUnavailableException(
            '用户取消了 WebView 验证抓取',
            cancelled: true,
          );
        }
        throw LegadoWebViewUnavailableException(
          'WebView 抓取失败（${e.code}）：${e.message ?? '未知错误'}',
        );
      }
    }

    checkCancelled();
    // Write back cookies strictly under this Legado source's isolated key,
    // never touching protected Fanqie/Bytedance domains.
    final resolvedHostUrl = result.url.isNotEmpty ? result.url : targetUrl;
    if (result.cookieHeader.trim().isEmpty) return result;
    if (!useSourceState ||
        version != activeStore.sessionVersion(source.sourceKey) ||
        !source.sharesOrigin(Uri.tryParse(resolvedHostUrl)) ||
        isProtectedHost(resolvedHostUrl)) {
      return LegadoWebViewResult(
        url: result.url,
        html: result.html,
        jsResult: result.jsResult,
        overrideUrl: result.overrideUrl,
        statusCode: result.statusCode,
      );
    }
    await activeStore.mergeCookiesFromHeader(
      source.sourceKey,
      result.cookieHeader,
    );
    return result;
  }

  @visibleForTesting
  static String scriptForEvaluation(String? raw) {
    final script = raw?.trim() ?? '';
    if (!RegExp(r'\breturn\b').hasMatch(script)) return script;
    // A callback, comment or string may contain "return". Preserve the
    // completion value of valid scripts without executing the script twice.
    try {
      JSParser.parseString(script);
      return script;
    } catch (_) {
      return '(function(){\n$script\n})()';
    }
  }
}
