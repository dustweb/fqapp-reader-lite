import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:js_interpreter/js_interpreter.dart';
import 'package:pointycastle/export.dart' as pc;

import '../models/legado_book_source.dart';
import 'app_log.dart';
import 'chapter_text_formatter.dart' show chapterTitleKey;
import 'legado_http_client.dart';
import 'legado_source_store.dart';
import 'legado_webview_client.dart';

/// Callback wired by [LegadoRuleEngine] so JS rules can call `java.getString`,
/// `java.getStringList`, and `java.getElements` against the active document.
typedef LegadoRuleQueryString =
    String Function(
      String rule,
      String content,
      LegadoJsContext ctx,
      bool isUrl,
    );
typedef LegadoRuleQueryList =
    List<String> Function(
      String rule,
      String content,
      LegadoJsContext ctx,
      bool isUrl,
    );

typedef _ScriptCall = ({int start, int close, int? owner});

/// Mutable execution context shared across chained rules & JS invocations
/// during a single search / explore / bookInfo / toc / content flow.
class LegadoJsContext {
  LegadoJsContext({
    required this.source,
    required this.baseUrl,
    this.result = '',
    this.key = '',
    this.page = 1,
    this.commentId = '',
    this.content = '',
    this.deferSourceVariable = false,
    Map<String, String>? variables,
    Map<String, String>? bookVariables,
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) : variables = variables ?? <String, String>{},
       book = book ?? <String, dynamic>{},
       chapter = chapter ?? <String, dynamic>{} {
    this.bookVariables =
        bookVariables ?? (this.chapter.isEmpty ? this.variables : {});
  }

  final LegadoBookSource source;
  String baseUrl;
  dynamic result;
  String key;
  int page;
  String commentId;
  String content;
  Map<String, String>? sourceHeaders;
  final Map<String, String> variables;
  late final Map<String, String> bookVariables;
  final Map<String, dynamic> book;
  final Map<String, dynamic> chapter;
  String get chapterTitle => chapter['title']?.toString() ?? '';
  final List<String> logs = <String>[];
  // When a search page might be a detail page, scripts can still read their
  // own writes. Only publish the variable after the book has been confirmed.
  final bool deferSourceVariable;
  String? pendingSourceVariable;

  // AnalyzeRule.get checks chapter-local state before book defaults. Its
  // reserved names always refer to the current book and chapter.
  String getVariable(String key) {
    if (key == 'bookName' && book.containsKey('name')) {
      return book['name']?.toString() ?? '';
    }
    if (key == 'title' && chapter.containsKey('title')) return chapterTitle;
    final local = variables[key];
    if (local != null && local.isNotEmpty) return local;
    return bookVariables[key] ?? '';
  }

  /// A list can set defaults for all rows. Each row gets its own mutable
  /// values and document so a script cannot modify a sibling or page link.
  LegadoJsContext row({bool isChapter = false}) => LegadoJsContext(
    source: source,
    baseUrl: baseUrl,
    key: key,
    page: page,
    content: content,
    book: isChapter ? book : {'name': '', 'author': ''},
    chapter: isChapter ? {'title': '', 'url': ''} : null,
    variables: isChapter ? {} : Map.of(variables),
    bookVariables: isChapter ? bookVariables : null,
  )..sourceHeaders = sourceHeaders;
}

/// Full-capability Legado JavaScript execution engine built on pure-Dart
/// `js_interpreter` (ES6+), implementing Legado's `java.*`, `cookie.*`,
/// `cache.*`, `source.*`, `book.*`, and `chapter.*` host APIs with no sandbox
/// restrictions.
class LegadoJsEngine {
  LegadoJsEngine({
    required LegadoHttpClient httpClient,
    LegadoSourceStore? store,
    LegadoRuleQueryString? queryString,
    LegadoRuleQueryList? queryList,
  }) : _http = httpClient,
       _store = store ?? LegadoSourceStore.instance {
    _queryString = queryString;
    _queryList = queryList;
  }

  final LegadoHttpClient _http;
  final LegadoSourceStore _store;
  LegadoRuleQueryString? _queryString;
  LegadoRuleQueryList? _queryList;
  List<String> Function(String rule, String content, String baseUrl)?
  _queryElements;
  String Function(String content, String name)? _elementAttribute;

  static final Map<String, ({String value, int? expiresAtMs})> _memCache = {};

  void attachRuleCallbacks({
    required LegadoRuleQueryString queryString,
    required LegadoRuleQueryList queryList,
    List<String> Function(String rule, String content, String baseUrl)?
    queryElements,
    String Function(String content, String name)? elementAttribute,
  }) {
    _queryString = queryString;
    _queryList = queryList;
    _queryElements = queryElements;
    _elementAttribute = elementAttribute;
  }

  static const _alwaysAsyncJavaMethods = <String>{
    'ajax',
    'ajaxAll',
    'connect',
    'post',
    'head',
    'webView',
    'webViewGetSource',
    'webViewGetOverrideUrl',
    'startBrowser',
    'startBrowserAwait',
  };

  // Tokenize interpolations separately, keeping offsets in the original source.
  // The interpreter cannot await in a template interpolation. Only expressions
  // that turn out to need await will be expanded when applying the edits.
  static List<Token> _templateTokens(
    String code,
    List<Token> tokens,
    List<({int templateStart, int templateEnd, int start, int end})>
    expressions,
  ) {
    final result = <Token>[];
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      final tagged =
          i > 0 &&
          const {
            TokenType.identifier,
            TokenType.rightParen,
            TokenType.rightBracket,
          }.contains(tokens[i - 1].type);
      if (token.type != TokenType.templateString || tagged) {
        result.add(token);
        continue;
      }
      final parts = <Token>[];
      for (var p = token.start + 1; p < token.end - 1; p++) {
        if (code[p] == r'\') {
          p++;
          continue;
        }
        if (!code.startsWith(r'${', p)) continue;
        // Try closing braces with the lexer rather than counting characters:
        // braces in strings, comments and regex literals are not delimiters.
        for (var close = p + 2; close < token.end - 1; close++) {
          if (code[close] != '}') continue;
          List<Token> inner;
          try {
            final source = code.substring(p + 2, close);
            inner = JSLexer('$source;').tokenize();
            // An unfinished comment can otherwise silently swallow the brace.
            if (inner.length < 2 ||
                inner[inner.length - 2].start != source.length) {
              continue;
            }
            inner = inner.sublist(0, inner.length - 2);
          } on LexerError {
            continue;
          }
          var depth = 0;
          for (final t in inner) {
            if (const {
              TokenType.leftBrace,
              TokenType.leftParen,
              TokenType.leftBracket,
            }.contains(t.type)) {
              depth++;
            }
            if (const {
              TokenType.rightBrace,
              TokenType.rightParen,
              TokenType.rightBracket,
            }.contains(t.type)) {
              depth--;
            }
          }
          if (depth != 0) continue;
          expressions.add((
            templateStart: token.start,
            templateEnd: token.end,
            start: p,
            end: close,
          ));
          final shifted = inner
              .where((t) => t.type != TokenType.eof)
              .map(
                (t) => Token(
                  type: t.type,
                  lexeme: t.lexeme,
                  literal: t.literal,
                  line: t.line,
                  column: t.column,
                  start: t.start + p + 2,
                  end: t.end + p + 2,
                ),
              )
              .toList();
          parts.add(Token.simple(TokenType.leftParen, '(', 0, 0, p, p));
          parts.addAll(_templateTokens(code, shifted, expressions));
          parts.add(
            Token.simple(TokenType.rightParen, ')', 0, 0, close, close),
          );
          p = close;
          break;
        }
      }
      if (parts.isEmpty) {
        result.add(token);
      } else {
        result.add(
          Token.simple(
            TokenType.leftParen,
            '(',
            0,
            0,
            token.start,
            token.start,
          ),
        );
        result.addAll(parts);
        result.add(
          Token.simple(TokenType.rightParen, ')', 0, 0, token.end, token.end),
        );
      }
    }
    return result;
  }

  /// Lift Legado's synchronous network/WebView calls into parenthesized
  /// `(await java.<fn>(...))` so chained calls like `java.ajax(u).match(...)`
  /// and `java.startBrowserAwait(u, t).body()` work natively without rewriting
  /// community scripts.
  static String liftAsyncHostCalls(String script) {
    if (!script.contains('java')) return script;
    // Use the interpreter's tokens so code samples inside strings, regexes,
    // comments and WebView payloads stay untouched. Keep original offsets
    // until all nested calls have been located.
    final code = script;
    final templates =
        <({int templateStart, int templateEnd, int start, int end})>[];
    final tokens = _templateTokens(code, JSLexer(code).tokenize(), templates);
    final opens = <int>[];
    final matching = <int, int>{};
    final commas = <int>{};
    final objects = <String?>[];
    final parents = <int, int?>{};
    final definitions = <(int?, String), int>{};
    final aliases = <(int?, String), String>{};
    final calls = <_ScriptCall, String>{};
    final pending = <_ScriptCall>[];
    final edits = <int, ({int end, String text})>{};
    void insert(int offset, String text) {
      final old = edits[offset];
      edits[offset] = (
        end: old?.end ?? offset,
        text: '${old?.text ?? ''}$text',
      );
    }

    // Locate function bodies before walking calls. Expression arrows have no
    // braces, so a brace stack alone cannot determine which function owns await.
    final delimiters = <int>[];
    for (var i = 0; i < tokens.length; i++) {
      final type = tokens[i].type;
      if (const {
        TokenType.leftParen,
        TokenType.leftBrace,
        TokenType.leftBracket,
      }.contains(type)) {
        delimiters.add(i);
      } else if (const {
            TokenType.rightParen,
            TokenType.rightBrace,
            TokenType.rightBracket,
          }.contains(type) &&
          delimiters.isNotEmpty) {
        final open = delimiters.removeLast();
        matching[open] = i;
        matching[i] = open;
      }
    }
    final bodies = <int, ({int start, int end})>{};
    for (var i = 0; i < tokens.length; i++) {
      if (tokens[i].type == TokenType.keywordFunction) {
        final params = i + (tokens[i + 1].type == TokenType.identifier ? 2 : 1);
        final close = matching[params];
        if (close != null &&
            close + 1 < tokens.length &&
            tokens[close + 1].type == TokenType.leftBrace) {
          bodies[i] = (start: close + 1, end: matching[close + 1]!);
        }
      } else if (tokens[i].type == TokenType.arrow) {
        final start = tokens[i - 1].type == TokenType.rightParen
            ? matching[i - 1]!
            : i - 1;
        final body = i + 1;
        var end = body;
        if (tokens[body].type == TokenType.leftBrace) {
          end = matching[body]!;
        } else {
          while (end < tokens.length &&
              !const {
                TokenType.comma,
                TokenType.semicolon,
                TokenType.rightParen,
                TokenType.rightBrace,
                TokenType.rightBracket,
                TokenType.eof,
              }.contains(tokens[end].type)) {
            final close = matching[end];
            if (close != null && close > end) end = close;
            end++;
          }
          end--;
        }
        bodies[start] = (start: body, end: end);
      }
    }
    int? ownerAt(int index) {
      int? owner;
      for (final entry in bodies.entries) {
        if (entry.value.start <= index &&
            index <= entry.value.end &&
            (owner == null || entry.value.start >= bodies[owner]!.start)) {
          owner = entry.key;
        }
      }
      return owner;
    }

    for (final fn in bodies.keys) {
      parents[fn] = ownerAt(fn);
    }

    // Match only direct names and dotted references, e.g. section.content.init.
    // Don't assume every object with a method of the same name is asynchronous.
    int pathStart(int end) {
      var i = end;
      while (i >= 2 &&
          tokens[i - 1].type == TokenType.dot &&
          tokens[i - 2].type == TokenType.identifier) {
        i -= 2;
      }
      return i;
    }

    String path(int start, int end) =>
        tokens.getRange(start, end + 1).map((t) => t.lexeme).join();

    String? assignedName(int value) {
      if (value < 2 || tokens[value - 2].type != TokenType.identifier) {
        return null;
      }
      if (tokens[value - 1].type == TokenType.assign) {
        return path(pathStart(value - 2), value - 2);
      }
      final parent = objects.lastOrNull;
      if (parent != null && tokens[value - 1].type == TokenType.colon) {
        return '$parent.${tokens[value - 2].lexeme}';
      }
      return null;
    }

    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (bodies.containsKey(i)) {
        final owner = parents[i];
        final name =
            assignedName(i) ??
            (token.type == TokenType.keywordFunction &&
                    tokens[i + 1].type == TokenType.identifier
                ? tokens[i + 1].lexeme
                : null);
        if (name != null) definitions[(owner, name)] = i;
      }
      if (token.type == TokenType.assign &&
          i > 0 &&
          tokens[i - 1].type == TokenType.identifier &&
          i + 1 < tokens.length &&
          tokens[i + 1].type == TokenType.identifier) {
        var end = i + 1;
        while (end + 2 < tokens.length &&
            tokens[end + 1].type == TokenType.dot &&
            tokens[end + 2].type == TokenType.identifier) {
          end += 2;
        }
        if (end + 1 == tokens.length ||
            const {
              TokenType.semicolon,
              TokenType.comma,
              TokenType.rightBrace,
              TokenType.eof,
            }.contains(tokens[end + 1].type) ||
            code
                .substring(tokens[end].end, tokens[end + 1].start)
                .contains('\n')) {
          aliases[(ownerAt(i), path(pathStart(i - 1), i - 1))] = path(
            i + 1,
            end,
          );
        }
      }
      switch (token.type) {
        case TokenType.leftBrace:
          objects.add(
            bodies.values.any((body) => body.start == i)
                ? null
                : assignedName(i),
          );
        case TokenType.rightBrace:
          if (objects.isNotEmpty) objects.removeLast();
        case TokenType.leftParen:
          opens.add(i);
        case TokenType.comma:
          if (opens.isNotEmpty) commas.add(opens.last);
        case TokenType.rightParen:
          if (opens.isEmpty) continue;
          final open = matching[i] = opens.removeLast();
          if (open < 1) continue;
          final method = tokens[open - 1];
          if (method.type != TokenType.identifier && method.lexeme != 'get') {
            continue;
          }
          final start = pathStart(open - 1);
          final prev = start > 0 ? tokens[start - 1].type : null;
          if (prev == TokenType.dot ||
              prev == TokenType.optionalChaining ||
              prev == TokenType.keywordFunction ||
              prev == TokenType.keywordNew) {
            continue;
          }
          final call = (start: start, close: i, owner: ownerAt(start));
          if (open - start != 3 || tokens[start].lexeme != 'java') {
            calls[call] = path(start, open - 1);
            continue;
          }
          if (method.lexeme == 'get') {
            final args = code.substring(tokens[open].end, token.start);
            if (!commas.contains(open) &&
                !args.contains('http://') &&
                !args.contains('https://')) {
              continue;
            }
            edits[method.start] = (end: method.end, text: '__httpGet');
          } else if (!_alwaysAsyncJavaMethods.contains(method.lexeme)) {
            continue;
          }
          pending.add(call);
        default:
          break;
      }
    }
    // Resolve forward references and propagate through helper calls. Explicitly
    // async functions already have a Promise contract chosen by their author.
    if (pending.isEmpty) return script;
    String resolveAlias(String name, int? scope, Set<(int?, String)> seen) {
      final parts = name.split('.');
      for (var length = parts.length; length > 0; length--) {
        final prefix = parts.take(length).join('.');
        var current = scope;
        while (true) {
          final key = (current, prefix);
          final target = aliases[key];
          if (target != null && seen.add(key)) {
            final resolved = resolveAlias(target, current, seen);
            return [resolved, ...parts.skip(length)].join('.');
          }
          if (current == null) break;
          current = parents[current];
        }
      }
      return name;
    }

    final callers = <int, List<_ScriptCall>>{};
    calls.forEach((call, name) {
      final resolved = resolveAlias(name, call.owner, {});
      var scope = call.owner;
      while (true) {
        final fn = definitions[(scope, resolved)];
        if (fn != null) {
          (callers[fn] ??= []).add(call);
          break;
        }
        if (scope == null) break;
        scope = parents[scope];
      }
    });
    final promoted = <int>{};
    for (var i = 0; i < pending.length; i++) {
      final call = pending[i];
      if (call.start == 0 ||
          tokens[call.start - 1].type != TokenType.keywordAwait) {
        insert(tokens[call.start].start, '(await ');
        insert(tokens[call.close].end, ')');
      }
      final owner = call.owner;
      if (owner == null ||
          !promoted.add(owner) ||
          (owner > 0 && tokens[owner - 1].type == TokenType.keywordAsync)) {
        continue;
      }
      insert(tokens[owner].start, 'async ');
      pending.addAll(callers[owner] ?? const []);
    }
    final expanded = <(int, int)>{};
    for (final expression in templates) {
      if (!pending.any(
        (call) =>
            tokens[call.start].start > expression.start &&
            tokens[call.close].end <= expression.end,
      )) {
        continue;
      }
      if (expanded.add((expression.templateStart, expression.templateEnd))) {
        insert(expression.templateStart, '(');
        insert(expression.templateEnd, ')');
      }
      final prefix = edits[expression.start]?.text ?? '';
      edits[expression.start] = (
        end: expression.start + 2,
        text: '$prefix` + (',
      );
      final suffix = edits[expression.end]?.text ?? '';
      edits[expression.end] = (end: expression.end + 1, text: '$suffix) + `');
    }
    if (edits.isEmpty) return code;
    final sb = StringBuffer();
    var pos = 0;
    for (final offset in edits.keys.toList()..sort()) {
      final edit = edits[offset]!;
      sb.write(code.substring(pos, offset));
      sb.write(edit.text);
      pos = edit.end;
    }
    sb.write(code.substring(pos));
    return sb.toString();
  }

  // evalAsync supports top-level await and returns a script's completion value.
  // Only explicit top-level returns need a function. Parse before executing so
  // a failed request or a side effect never causes the script to run twice.
  static String _asyncScript(String script) {
    if (!RegExp(r'\breturn\b').hasMatch(script)) return script;
    try {
      JSParser.parseString(script, allowTopLevelAwait: true);
      return script;
    } on ParseError {
      return '(async () => {\n$script\n})()';
    }
  }

  /// Evaluate a source's dynamic header only once per request. Network calls
  /// made by the header itself must not recursively invoke the header script.
  Future<Map<String, String>> resolveSourceHeaders(LegadoJsContext ctx) async {
    final existing = ctx.sourceHeaders;
    if (existing != null) return existing;
    final raw = ctx.source.header.trim();
    final lower = raw.toLowerCase();
    if (!lower.startsWith('@js:') && !lower.startsWith('<js>')) {
      return ctx.sourceHeaders = LegadoHttpClient.parseHeaderString(raw);
    }
    ctx.sourceHeaders = const {};
    final code = _script(raw);
    final value = await eval(
      code.startsWith('{') && code.endsWith('}') ? '($code)' : code,
      ctx,
    );
    return ctx.sourceHeaders = _coerceHeaderMap(value);
  }

  static String _script(String raw) {
    final trimmed = raw.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('@js:')) return trimmed.substring(4).trim();
    if (lower.startsWith('<js>') && lower.endsWith('</js>')) {
      return trimmed.substring(4, trimmed.length - 5).trim();
    }
    return trimmed;
  }

  Future<LegadoRequestSpec> applyUrlScript(
    LegadoRequestSpec spec,
    LegadoJsContext ctx,
  ) async {
    if (spec.js.isEmpty) return spec;
    ctx.result = spec.url;
    final value = (await eval(_script(spec.js), ctx))?.toString().trim() ?? '';
    if (value.isEmpty) return spec;
    final url = LegadoHttpClient.resolveUrl(spec.url, value);
    final target = Uri.tryParse(url);
    if (target == null ||
        !target.hasAuthority ||
        (target.scheme != 'https' && target.scheme != 'http') ||
        target.userInfo.isNotEmpty ||
        target.origin != Uri.parse(spec.url).origin) {
      throw StateError('书源 URL 脚本返回了无效地址或跨站地址');
    }
    return spec.copyWith(url: url);
  }

  Future<LegadoHttpResponse> applyBodyScript(
    LegadoRequestSpec spec,
    LegadoHttpResponse response,
    LegadoJsContext ctx,
  ) async {
    if (spec.bodyJs.isEmpty || spec.useWebView) return response;
    ctx.result = response.body;
    final value = await eval(_script(spec.bodyJs), ctx);
    return value == null
        ? response
        : response.withBody(
            value is Map || value is List
                ? jsonEncode(value)
                : value.toString(),
          );
  }

  /// The caller validates the final status after loginCheckJs has inspected
  /// the original response, including non-success statuses.
  Future<LegadoHttpResponse> checkLogin(
    LegadoHttpResponse response,
    LegadoJsContext ctx,
    String stage,
  ) async {
    final code = _script(ctx.source.loginCheckJs);
    if (code.isEmpty) return response;
    final value = await eval(code, ctx, response: response);
    if (value is! Map ||
        value['code'] is! num ||
        value['body'] is! String ||
        value['url'] is! String) {
      throw StateError('$stage失败，登录检查未返回有效响应');
    }
    final url = value['url'] as String;
    final body = value['body'] as String;
    final status = (value['code'] as num).toInt();
    if (url == response.url &&
        body == response.body &&
        status == response.statusCode) {
      return response;
    }
    final target = Uri.tryParse(url);
    if (target == null ||
        !target.hasAuthority ||
        (target.scheme != 'https' && target.scheme != 'http') ||
        target.userInfo.isNotEmpty ||
        target.origin != Uri.parse(response.url).origin) {
      throw StateError('$stage失败，登录检查返回了无效地址或跨站地址');
    }
    return LegadoHttpResponse(
      url: url,
      statusCode: status,
      body: body,
      bodyBytes: utf8.encode(body),
      headers: _coerceHeaderMap(value['headers']),
      redirected: response.redirected || url != response.url,
    );
  }

  /// Run directory formatting in one shared scope, after pagination and
  /// reversal, so the one-based index and gInt agree with the visible order.
  Future<List<String>> formatChapterTitles(
    String script,
    List<Map<String, Object>> chapters,
  ) async {
    final code = _script(script);
    final interpreter = JSInterpreter()..setGlobal('gInt', 0);
    final titles = <String>[];
    var reportedError = false;
    for (var i = 0; i < chapters.length; i++) {
      if (i > 0 && i % 64 == 0) {
        await Future<void>.delayed(Duration.zero);
        LegadoBackgroundProbe.current?.check();
      }
      final chapter = chapters[i];
      interpreter.setGlobal('index', i + 1);
      interpreter.setGlobal('chapter', chapter);
      interpreter.setGlobal('title', chapter['title']);
      String? value;
      try {
        value = _jsToDart(interpreter.eval(code))?.toString().trim();
      } catch (error) {
        // Legado keeps the original title on an individual formatting error.
        // Report only once per directory, without logging the source script.
        if (!reportedError) {
          reportedError = true;
          AppLog.w(
            'legado',
            '目录第 ${i + 1} 项标题格式化失败，保留原题（${error.runtimeType}）',
          );
        }
      }
      titles.add(
        value == null || value.isEmpty ? chapter['title'] as String : value,
      );
    }
    return titles;
  }

  /// Execute a Legado JS snippet against [ctx] and return the resulting value.
  Future<dynamic> eval(
    String rawCode,
    LegadoJsContext ctx, {
    LegadoHttpResponse? response,
    Object? ruleContent,
  }) async {
    final code = _script(rawCode);
    if (code.isEmpty) return ctx.result;

    LegadoHttpCancellation.current?.check();
    final sessionVersion = _store.sessionVersion(ctx.source.sourceKey);
    try {
      await _store.hydrateSourceSession(
        ctx.source.sourceKey,
        loadCookies: ctx.source.enabledCookieJar || code.contains('cookie'),
      );
    } catch (_) {
      // Optional session hydration failure must not crash JS rule evaluation.
    }

    LegadoHttpCancellation.current?.check();
    final interpreter = JSInterpreter();
    // The original row is the query scope, even after a selector has replaced
    // result with a single field. A request script still sees the full page.
    final document =
        ruleContent ?? (ctx.content.isNotEmpty ? ctx.content : ctx.result);
    _registerHostChannels(
      interpreter,
      ctx,
      _documentString(document),
      sessionVersion,
    );

    // Bootstrap Legado globals (`java`, `cookie`, `cache`, `source`, `book`,
    // `chapter`, `title`, `result`, `baseUrl`, `key`, `page`) and optional `jsLib`.
    interpreter.setGlobal(
      'result',
      response == null
          ? ctx.result
          : {
              'url': response.url,
              'body': response.body,
              'code': response.statusCode,
              'headers': response.headers,
            },
    );
    interpreter.setGlobal('src', document);
    interpreter.setGlobal('baseUrl', ctx.baseUrl);
    interpreter.setGlobal('title', ctx.chapterTitle);
    interpreter.setGlobal(
      'nextChapterUrl',
      ctx.chapter['nextChapterUrl'] ?? '',
    );
    interpreter.setGlobal('key', ctx.key);
    interpreter.setGlobal('page', ctx.page);
    interpreter.setGlobal('commentId', ctx.commentId);

    interpreter.eval(_legadoBootstrapJs);
    if (response != null) interpreter.eval('result = _wrapResponse(result)');

    if (ctx.source.jsLib.trim().isNotEmpty) {
      try {
        interpreter.eval(ctx.source.jsLib);
      } catch (e) {
        ctx.logs.add('[jsLib error] $e');
      }
    }

    final lifted = liftAsyncHostCalls(code);
    final usesAsync =
        RegExp(r'\bawait\b').hasMatch(lifted) ||
        code.contains('sendMessageAsync') ||
        code.contains('async ');

    final jsVal = usesAsync
        ? await interpreter.evalAsync(_asyncScript(lifted))
        : interpreter.eval(code);
    final out = response != null && jsVal is JSObject
        ? _jsToDart(jsVal.getProperty('__response'))
        : _jsToDart(jsVal);

    // Sync mutated globals back to context.
    final updatedBase = interpreter.getGlobal('baseUrl');
    if (updatedBase is String && updatedBase.isNotEmpty) {
      ctx.baseUrl = updatedBase;
    } else if (updatedBase is JSValue &&
        !updatedBase.isUndefined &&
        !updatedBase.isNull) {
      ctx.baseUrl = updatedBase.toString();
    }
    return out;
  }

  dynamic _jsToDart(JSValue? val) {
    if (val == null || val.isUndefined || val.isNull) return null;
    if (val.isPrimitive) return val.primitiveValue;
    if (val is JSArray) {
      return val.elements.map(_jsToDart).toList(growable: false);
    }
    if (val is JSObject) {
      final markup = val.getProperty('__legadoElementHtml');
      if (markup.isString && val.getProperty('outerHtml').isFunction) {
        return markup.primitiveValue;
      }
      final map = <String, dynamic>{};
      for (final key in val.getPropertyNames()) {
        map[key] = _jsToDart(val.getProperty(key));
      }
      return map;
    }
    return val.toString();
  }

  static String _documentString(Object? value) => value is Map || value is List
      ? jsonEncode(value)
      : value?.toString() ?? '';

  void _registerHostChannels(
    JSInterpreter interpreter,
    LegadoJsContext ctx,
    String document,
    int sessionVersion,
  ) {
    final sourceKey = ctx.source.sourceKey;
    // A suspended script must not restore session state after the user has
    // cleared this source. Other scripts and other sources remain independent.
    bool sessionIsCurrent() =>
        LegadoHttpCancellation.current?.isCancelled != true &&
        _store.sessionVersion(sourceKey) == sessionVersion;

    Future<LegadoHttpResponse> fetch(
      String url, [
      Map<String, String> extraHeaders = const {},
      Object? callTimeout,
    ]) async {
      final spec = LegadoHttpClient.buildRequestSpec(
        url,
        baseUrl: ctx.baseUrl,
        key: ctx.key,
        page: ctx.page,
        variables: ctx.variables,
        sourceHeaders: {...await resolveSourceHeaders(ctx), ...extraHeaders},
      );
      final request = await applyUrlScript(spec, ctx);
      // Legado's ajax/connect overloads take milliseconds. A source can
      // shorten this call's budget without extending the application's limit.
      final millis = _milliseconds(callTimeout);
      final response = await _http.send(
        request,
        source: ctx.source,
        timeout:
            millis > 0 && millis < LegadoHttpClient.callTimeout.inMilliseconds
            ? Duration(milliseconds: millis)
            : LegadoHttpClient.callTimeout,
      );
      return applyBodyScript(request, response, ctx);
    }

    // ── Async network channels ───────────────────────────────────────────────
    interpreter.onMessage('legado_ajax', (dynamic msg) async {
      final args = msg is List ? msg : [msg];
      final resp = await fetch(
        args.first.toString(),
        const {},
        args.elementAtOrNull(1),
      );
      return resp.body;
    });

    interpreter.onMessage('legado_ajax_all', (dynamic msg) async {
      final urls = (msg is List ? msg : [msg])
          .map((e) => e.toString())
          .toList();
      final results = <Map<String, dynamic>>[];
      for (final u in urls) {
        final resp = await fetch(u);
        results.add({
          'url': resp.url,
          'code': resp.statusCode,
          'body': resp.body,
          'headers': resp.headers,
        });
      }
      return results;
    });

    interpreter.onMessage('legado_connect', (dynamic msg) async {
      final args = msg is List ? msg : [msg];
      final urlExpr = args.isNotEmpty ? args[0].toString() : '';
      final extraHeaders = args.length > 1 && args[1] != null
          ? _coerceHeaderMap(args[1])
          : const <String, String>{};
      final resp = await fetch(urlExpr, extraHeaders, args.elementAtOrNull(2));
      return {
        'url': resp.url,
        'code': resp.statusCode,
        'body': resp.body,
        'headers': resp.headers,
      };
    });

    Future<Map<String, String>> webViewHeaders(String url) async {
      final headers = {...await resolveSourceHeaders(ctx)};
      // Match getHeaderMap(true) without sharing one site's login state
      // with other origins or the built-in account's protected hosts.
      if (ctx.source.sharesOrigin(Uri.tryParse(url)) &&
          !LegadoWebViewClient.isProtectedHost(url)) {
        final login = await _store.getLoginHeader(sourceKey);
        LegadoHttpClient.mergeHeaders(
          headers,
          LegadoHttpClient.parseHeaderString(login),
        );
      }
      LegadoHttpCancellation.current?.check();
      if (!sessionIsCurrent()) throw StateError('书源登录状态已清除，请重新请求');
      return headers;
    }

    Future<LegadoWebViewResult> renderWebView(dynamic msg) async {
      final args = msg is List ? msg : [msg];
      String? argument(int i) {
        final value = args.elementAtOrNull(i)?.toString() ?? '';
        return value.isEmpty ? null : value;
      }

      final rawUrl = argument(1) ?? '';
      final resolvedUrl = rawUrl.isEmpty
          ? ctx.baseUrl
          : LegadoHttpClient.resolveUrl(ctx.baseUrl, rawUrl);
      final headers = await webViewHeaders(resolvedUrl);
      return LegadoWebViewClient.fetch(
        request: LegadoHttpCancellation.current,
        source: ctx.source,
        url: resolvedUrl,
        html: argument(0),
        js: argument(2),
        sourceRegex: argument(3),
        webViewDelayTime: _milliseconds(args.elementAtOrNull(4)),
        headers: headers,
        store: _store,
      );
    }

    interpreter.onMessage('legado_webview', (dynamic msg) async {
      final wv = await renderWebView(msg);
      return wv.jsResult.isNotEmpty ? wv.jsResult : wv.html;
    });

    interpreter.onMessage('legado_webview_source', (dynamic msg) async {
      final wv = await renderWebView(msg);
      return msg.length > 3 && msg[3] != null ? wv.overrideUrl : wv.html;
    });

    interpreter.onMessage('legado_webview_override', (dynamic msg) async {
      // Older templates use (html, url, regex). Legado adds the script before
      // the pattern and returns only a matched resource or navigation.
      final legacy = msg is List && msg.length == 3;
      final wv = await renderWebView(
        legacy ? [msg[0], msg[1], null, msg[2]] : msg,
      );
      return legacy && wv.overrideUrl.isEmpty ? wv.url : wv.overrideUrl;
    });

    interpreter.onMessage('legado_start_browser', (dynamic msg) async {
      final args = msg is List ? msg : [msg];
      final rawUrl = args.isNotEmpty && args[0] != null
          ? args[0].toString()
          : ctx.baseUrl;
      final title = args.length > 1 && args[1] != null
          ? args[1].toString()
          : '';
      final resolvedUrl = LegadoHttpClient.resolveUrl(ctx.baseUrl, rawUrl);
      final headers = await webViewHeaders(resolvedUrl);
      final wv = await LegadoWebViewClient.fetch(
        request: LegadoHttpCancellation.current,
        source: ctx.source,
        url: resolvedUrl,
        title: title,
        headers: headers,
        interactive: true,
        store: _store,
      );
      return {
        'url': wv.url,
        'code': wv.statusCode,
        'body': wv.html,
        'headers': wv.cookieHeader.isEmpty
            ? const <String, String>{}
            : {'set-cookie': wv.cookieHeader},
      };
    });

    interpreter.onMessage('legado_post', (dynamic msg) async {
      final args = msg is List ? msg : [msg];
      final url = args.isNotEmpty ? args[0].toString() : '';
      final body = args.length > 1 && args[1] != null ? args[1].toString() : '';
      final extraHeaders = args.length > 2 && args[2] != null
          ? _coerceHeaderMap(args[2])
          : const <String, String>{};
      final resolved = LegadoHttpClient.resolveUrl(ctx.baseUrl, url);
      final spec = LegadoRequestSpec(
        url: resolved,
        method: 'POST',
        body: body,
        headers: {
          'User-Agent': LegadoHttpClient.defaultUserAgent,
          ...await resolveSourceHeaders(ctx),
          ...extraHeaders,
        },
      );
      final resp = await _http.send(spec, source: ctx.source);
      return {
        'url': resp.url,
        'code': resp.statusCode,
        'body': resp.body,
        'headers': resp.headers,
      };
    });

    interpreter.onMessage('legado_head', (dynamic msg) async {
      final args = msg is List ? msg : [msg];
      final url = args.isNotEmpty ? args[0].toString() : '';
      final extraHeaders = args.length > 1 && args[1] != null
          ? _coerceHeaderMap(args[1])
          : const <String, String>{};
      final resolved = LegadoHttpClient.resolveUrl(ctx.baseUrl, url);
      final spec = LegadoRequestSpec(
        url: resolved,
        method: 'HEAD',
        headers: {
          'User-Agent': LegadoHttpClient.defaultUserAgent,
          ...await resolveSourceHeaders(ctx),
          ...extraHeaders,
        },
      );
      final resp = await _http.send(spec, source: ctx.source);
      return {
        'url': resp.url,
        'code': resp.statusCode,
        'body': resp.body,
        'headers': resp.headers,
      };
    });

    // ── Synchronous parsing & variable channels ──────────────────────────────
    interpreter.onMessage('legado_put_var', (dynamic msg) {
      final args = msg as List;
      final k = args[0].toString();
      final v = args.length > 1 && args[1] != null ? args[1].toString() : '';
      ctx.variables[k] = v;
      return v;
    });

    interpreter.onMessage('legado_get_var', (dynamic msg) {
      final k = (msg is List ? msg[0] : msg).toString();
      return ctx.getVariable(k);
    });

    interpreter.onMessage('legado_set_content', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      document = ctx.content = _documentString(args.firstOrNull);
      if (args.length > 1 && args[1] != null && args[1].toString().isNotEmpty) {
        ctx.baseUrl = args[1].toString();
      }
      return true;
    });

    interpreter.onMessage('legado_get_string', (dynamic msg) {
      final args = msg as List;
      final rule = args[0].toString();
      final isUrl = args.length > 1 && args[1] == true;
      final doc = args.length > 2 && args[2] != null
          ? _documentString(args[2])
          : document;
      return _queryString?.call(rule, doc, ctx, isUrl) ?? '';
    });

    interpreter.onMessage('legado_get_string_list', (dynamic msg) {
      final args = msg as List;
      final rule = args[0].toString();
      final isUrl = args.length > 1 && args[1] == true;
      final doc = args.length > 2 && args[2] != null
          ? _documentString(args[2])
          : document;
      final values =
          _queryList?.call(rule, doc, ctx, isUrl) ?? const <String>[];
      return isUrl ? values.toSet().toList(growable: false) : values;
    });

    interpreter.onMessage('legado_get_elements', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      var rule = args[0].toString().trim();
      if (rule.startsWith('@@')) rule = rule.substring(2).trim();
      final doc = args.length > 1 && args[1] != null
          ? _documentString(args[1])
          : document;
      return _queryElements?.call(rule, doc, ctx.baseUrl) ?? const [];
    });

    interpreter.onMessage('legado_element_attr', (dynamic msg) {
      final args = msg as List;
      return _elementAttribute?.call(args[0].toString(), args[1].toString()) ??
          '';
    });

    // ── Crypto & encoding channels ───────────────────────────────────────────
    interpreter.onMessage('legado_base64_encode', (dynamic msg) {
      final s = (msg is List ? msg[0] : msg).toString();
      return base64Encode(utf8.encode(s));
    });

    interpreter.onMessage('legado_base64_decode', (dynamic msg) {
      final s = (msg is List ? msg[0] : msg).toString().trim();
      final padded = base64.normalize(s.replaceAll(RegExp(r'\s+'), ''));
      final bytes = base64Decode(padded);
      return utf8.decode(bytes, allowMalformed: true);
    });

    interpreter.onMessage('legado_hex_decode', (dynamic msg) {
      final hex = (msg is List ? msg[0] : msg).toString().replaceAll(
        RegExp(r'\s+'),
        '',
      );
      final bytes = _hexToBytes(hex);
      return utf8.decode(bytes, allowMalformed: true);
    });

    interpreter.onMessage('legado_hex_encode', (dynamic msg) {
      final s = (msg is List ? msg[0] : msg).toString();
      return _bytesToHex(Uint8List.fromList(utf8.encode(s)));
    });

    interpreter.onMessage('legado_md5', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      final s = args[0].toString();
      final is16 = args.length > 1 && args[1] == true;
      final hex = md5.convert(utf8.encode(s)).toString();
      return is16 ? hex.substring(8, 24) : hex;
    });

    interpreter.onMessage('legado_digest_hex', (dynamic msg) {
      final args = msg as List;
      final data = utf8.encode(args[0].toString());
      final alg = (args.length > 1 ? args[1].toString() : 'sha256')
          .toLowerCase()
          .replaceAll('-', '');
      final hash = switch (alg) {
        'md5' => md5.convert(data),
        'sha1' => sha1.convert(data),
        'sha384' => sha384.convert(data),
        'sha512' => sha512.convert(data),
        _ => sha256.convert(data),
      };
      return hash.toString();
    });

    interpreter.onMessage('legado_hmac_hex', (dynamic msg) {
      final args = msg as List;
      final data = utf8.encode(args[0].toString());
      final alg = args[1].toString().toLowerCase().replaceAll('-', '');
      final key = utf8.encode(args[2].toString());
      final hashFn = switch (alg) {
        'hmacmd5' || 'md5' => md5,
        'hmacsha1' || 'sha1' => sha1,
        'hmacsha512' || 'sha512' => sha512,
        _ => sha256,
      };
      return Hmac(hashFn, key).convert(data).toString();
    });

    interpreter.onMessage('legado_symmetric_crypto', (dynamic msg) {
      final args = msg as List;
      final op = args[0].toString();
      final transformation = args[1].toString();
      final keyStr = args[2].toString();
      final ivStr = args[3]?.toString() ?? '';
      final input = args[4].toString();
      return _runSymmetricCrypto(
        op: op,
        transformation: transformation,
        keyStr: keyStr,
        ivStr: ivStr,
        input: input,
      );
    });

    interpreter.onMessage('legado_encode_uri', (dynamic msg) {
      final args = msg as List;
      final s = args[0].toString();
      final enc = args.length > 1 && args[1] != null ? args[1].toString() : '';
      return LegadoHttpClient.encodeQueryComponent(s, charsetName: enc);
    });

    interpreter.onMessage('legado_time_format', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      final ts = _milliseconds(args.firstOrNull);
      final utc = args.length >= 3;
      // Legado passes the raw millisecond offset to SimpleTimeZone.
      final date = DateTime.fromMillisecondsSinceEpoch(
        utc ? ts + _milliseconds(args[2]) : ts,
        isUtc: utc,
      );
      return _formatDate(date, utc ? args[1].toString() : 'yyyy/MM/dd HH:mm');
    });

    interpreter.onMessage('legado_num_chapter', (dynamic msg) {
      final text = (msg is List ? msg.first : msg).toString();
      final chapter = RegExp('第.+?章').firstMatch(text)?[0];
      return chapter == null ? text : chapterTitleKey(chapter);
    });

    interpreter.onMessage('legado_html_format', (dynamic msg) {
      final raw = (msg is List ? msg[0] : msg).toString();
      return raw
          .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'</p>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'<[^>]+>'), '')
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .trim();
    });

    interpreter.onMessage('legado_random_uuid', (dynamic _) {
      final rng = Random.secure();
      final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
      bytes[6] = (bytes[6] & 0x0f) | 0x40;
      bytes[8] = (bytes[8] & 0x3f) | 0x80;
      final hex = _bytesToHex(Uint8List.fromList(bytes));
      return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
          '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
    });

    interpreter.onMessage('legado_log', (dynamic msg) {
      final line = (msg is List ? msg[0] : msg).toString();
      ctx.logs.add(line);
      return line;
    });

    // ── Isolated per-source cookie, cache, source, book, chapter channels ───
    interpreter.onMessage('legado_cookie_get', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      final key = args.length > 1 && args[1] != null
          ? args[1].toString()
          : null;
      return _store.getCookieHeaderSync(sourceKey, key: key);
    });

    interpreter.onMessage('legado_cookie_set', (dynamic msg) {
      if (!sessionIsCurrent()) return false;
      final args = msg as List;
      final cookieStr = args.length > 1
          ? args[1].toString()
          : args[0].toString();
      _store.setCookieSync(sourceKey, cookieStr);
      return true;
    });

    interpreter.onMessage('legado_cookie_remove', (dynamic _) {
      if (!sessionIsCurrent()) return false;
      _store.removeCookies(sourceKey);
      // removeCookies invalidates the in-memory state synchronously. The
      // script that requested the removal may immediately set a new value.
      sessionVersion = _store.sessionVersion(sourceKey);
      return true;
    });

    interpreter.onMessage('legado_cache_get', (dynamic msg) {
      final k = '$sourceKey::${(msg is List ? msg[0] : msg)}';
      final entry = _memCache[k];
      if (entry == null) return null;
      if (entry.expiresAtMs != null &&
          DateTime.now().millisecondsSinceEpoch > entry.expiresAtMs!) {
        _memCache.remove(k);
        return null;
      }
      return entry.value;
    });

    interpreter.onMessage('legado_cache_put', (dynamic msg) {
      final args = msg as List;
      final k = '$sourceKey::${args[0]}';
      final v = args[1]?.toString() ?? '';
      final ttlSec = args.length > 2 && args[2] is num
          ? (args[2] as num).toInt()
          : 0;
      final exp = ttlSec > 0
          ? DateTime.now().millisecondsSinceEpoch + ttlSec * 1000
          : null;
      _memCache[k] = (value: v, expiresAtMs: exp);
      return true;
    });

    interpreter.onMessage('legado_cache_delete', (dynamic msg) {
      final k = '$sourceKey::${(msg is List ? msg[0] : msg)}';
      _memCache.remove(k);
      return true;
    });

    interpreter.onMessage('legado_source_op', (dynamic msg) {
      final args = msg as List;
      final op = args[0].toString();
      return switch (op) {
        'getKey' => ctx.source.bookSourceUrl,
        'getBookSourceName' => ctx.source.bookSourceName,
        'getBookSourceGroup' => ctx.source.bookSourceGroup,
        'getBookSourceType' => ctx.source.bookSourceType,
        'getVariable' =>
          ctx.pendingSourceVariable ?? _store.getSourceVariableSync(sourceKey),
        'setVariable' => () {
          if (!sessionIsCurrent()) return '';
          final v = args.length > 1 && args[1] != null
              ? args[1].toString()
              : '';
          if (ctx.deferSourceVariable) {
            ctx.pendingSourceVariable = v;
          } else {
            _store.setSourceVariable(sourceKey, v);
          }
          return v;
        }(),
        'getLoginHeader' => _store.getLoginHeaderSync(sourceKey),
        'putLoginHeader' => () {
          if (!sessionIsCurrent()) return false;
          final h = args.length > 1 && args[1] != null
              ? args[1].toString()
              : '';
          _store.putLoginHeader(sourceKey, h);
          return true;
        }(),
        'getLoginHeaderMap' => LegadoHttpClient.parseHeaderString(
          _store.getLoginHeaderSync(sourceKey),
        ),
        'getLoginInfoMap' => _loginDefaults(ctx.source.loginUi),
        _ => '',
      };
    });

    interpreter.onMessage('legado_book_op', (dynamic msg) {
      final args = msg as List;
      final op = args[0].toString();
      if (op == 'get') return ctx.book[args[1].toString()] ?? '';
      if (op == 'putVar') {
        ctx.bookVariables[args[1].toString()] = args[2]?.toString() ?? '';
        return true;
      }
      if (op == 'getVar') return ctx.bookVariables[args[1].toString()] ?? '';
      return '';
    });

    interpreter.onMessage('legado_chapter_op', (dynamic msg) {
      final args = msg as List;
      if (args[0] == 'putVar') {
        ctx.variables[args[1].toString()] = args[2]?.toString() ?? '';
        return true;
      }
      if (args[0] == 'getVar') return ctx.variables[args[1].toString()] ?? '';
      return ctx.chapter[args[0].toString()] ?? '';
    });
  }

  // Form defaults are independent of transport headers. Do not execute a
  // dynamic login UI while a source is merely being parsed.
  static Map<String, String> _loginDefaults(String loginUi) {
    if (!loginUi.trimLeft().startsWith('[')) return const {};
    try {
      final fields = jsonDecode(loginUi);
      if (fields is! List) return const {};
      return {
        for (final field in fields.whereType<Map>())
          if (field['type'] != 'button' && field['name'] is String)
            field['name'] as String: field['default']?.toString() ?? '',
      };
    } on FormatException {
      return const {};
    }
  }

  static int _milliseconds(Object? value) {
    final n = value is num ? value : num.tryParse(value.toString());
    return n != null && n.isFinite ? n.toInt() : 0;
  }

  // Numeric SimpleDateFormat fields used by book-source timestamps.
  static final _dateField = RegExp(r"'(?:[^']|'')*'|y+|M+|d+|H+|m+|s+|S+");
  static String _formatDate(DateTime d, String pattern) {
    return pattern.replaceAllMapped(_dateField, (match) {
      final field = match[0]!;
      if (field.startsWith("'")) {
        if (field == "''") return "'";
        return field.substring(1, field.length - 1).replaceAll("''", "'");
      }
      final value = switch (field[0]) {
        'y' => field.length == 2 ? d.year % 100 : d.year,
        'M' => d.month,
        'd' => d.day,
        'H' => d.hour,
        'm' => d.minute,
        's' => d.second,
        _ => d.millisecond,
      };
      return value.toString().padLeft(field.length, '0');
    });
  }

  static Map<String, String> _coerceHeaderMap(dynamic raw) {
    if (raw is Map) {
      return {
        for (final e in raw.entries) e.key.toString(): e.value.toString(),
      };
    }
    if (raw is String) {
      return LegadoHttpClient.parseHeaderString(raw);
    }
    return const {};
  }

  static Uint8List _hexToBytes(String hex) {
    final clean = hex.length.isOdd ? '0$hex' : hex;
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static String _bytesToHex(Uint8List bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static String _runSymmetricCrypto({
    required String op,
    required String transformation,
    required String keyStr,
    required String ivStr,
    required String input,
  }) {
    final parts = transformation.toUpperCase().split('/');
    final mode = parts.length > 1 ? parts[1] : 'ECB';
    final keyBytes = Uint8List.fromList(utf8.encode(keyStr));
    final ivBytes = ivStr.isNotEmpty
        ? Uint8List.fromList(utf8.encode(ivStr))
        : Uint8List(16);

    final isEncrypt = op.startsWith('encrypt');
    final aes = pc.AESEngine();
    final pc.BlockCipher blockCipher = mode == 'CBC'
        ? pc.CBCBlockCipher(aes)
        : aes;
    final cipher = pc.PaddedBlockCipherImpl(pc.PKCS7Padding(), blockCipher);

    final pc.CipherParameters inner = mode == 'CBC'
        ? pc.ParametersWithIV<pc.KeyParameter>(
            pc.KeyParameter(keyBytes),
            ivBytes,
          )
        : pc.KeyParameter(keyBytes);
    cipher.init(
      isEncrypt,
      pc.PaddedBlockCipherParameters<pc.CipherParameters, pc.CipherParameters>(
        inner,
        null,
      ),
    );

    if (isEncrypt) {
      final out = cipher.process(Uint8List.fromList(utf8.encode(input)));
      return op == 'encryptHex' ? _bytesToHex(out) : base64Encode(out);
    } else {
      Uint8List cipherBytes;
      if (op == 'decryptHex') {
        cipherBytes = _hexToBytes(input);
      } else {
        cipherBytes = base64Decode(
          base64.normalize(input.replaceAll(RegExp(r'\s+'), '')),
        );
      }
      final plain = cipher.process(cipherBytes);
      return utf8.decode(plain, allowMalformed: true);
    }
  }

  static const String _legadoBootstrapJs = r'''
function _wrapResponse(r) {
  const hdrs = (r && r.headers) ? r.headers : {};
  return {
    __response: r,
    isSuccessful: () => !!r && r.code >= 200 && r.code < 300,
    body: () => (r && r.body != null ? String(r.body) : ''),
    url: () => (r && r.url != null ? String(r.url) : ''),
    code: () => (r && r.code != null ? Number(r.code) : 0),
    headers: () => hdrs,
    header: (name) => {
      const target = String(name || '').toLowerCase();
      for (const k in hdrs) {
        if (String(k).toLowerCase() === target) return String(hdrs[k]);
      }
      return '';
    },
    cookie: (name) => {
      const sc = hdrs['set-cookie'] || hdrs['Set-Cookie'] || '';
      const target = String(name || '');
      const m = String(sc).match(new RegExp('(?:^|[;,\\s])' + target + '=([^;\\s,]+)'));
      return m ? m[1] : '';
    },
    raw: () => {
      if (r && !r.request) {
        Object.defineProperty(r, 'request', {
          value: () => ({url: () => String(r.url || '')})
        });
      }
      return r;
    }
  };
}

function _wrapElement(html) {
  const s = String(html ?? '');
  return {
    __legadoElementHtml: s,
    toString: () => s,
    valueOf: () => s,
    html: () => sendMessage('legado_get_string', 'html', false, s),
    outerHtml: () => s,
    text: () => sendMessage('legado_get_string', 'text', false, s),
    attr: (name) => sendMessage('legado_element_attr', s, String(name)),
    select: (css) => _wrapElements(sendMessage('legado_get_elements', '@css:' + css, s))
  };
}

function _wrapElements(arr) {
  const wrapped = (arr || []).map(_wrapElement);
  wrapped.toArray = () => wrapped.slice();
  wrapped.size = () => wrapped.length;
  wrapped.first = () => wrapped[0] || null;
  wrapped.last = () => wrapped[wrapped.length - 1] || null;
  wrapped.get = (i) => wrapped[i];
  wrapped.text = () => wrapped.map(o => o.text()).join(' ');
  wrapped.html = () => wrapped.map(o => o.html()).join('\n');
  wrapped.outerHtml = () => wrapped.map(o => o.outerHtml()).join('\n');
  wrapped.attr = (name) => wrapped.length ? wrapped[0].attr(name) : '';
  wrapped.select = (css) => {
    let list = [];
    for (const node of wrapped) {
      list = list.concat(sendMessage('legado_get_elements', '@css:' + css, node.outerHtml()));
    }
    return _wrapElements(list);
  };
  return wrapped;
}

function _ruleQuery(channel, rule, content, isUrl) {
  if (typeof content === 'boolean' && isUrl === undefined) {
    return sendMessage(channel, String(rule), content, null);
  }
  const doc = content && typeof content.outerHtml === 'function' ? content.outerHtml() : content;
  return sendMessage(channel, String(rule), !!isUrl, doc == null ? null : doc);
}

var java = {
  ajax: async (url, timeout) => await sendMessageAsync('legado_ajax', String(Array.isArray(url) ? url[0] : url), timeout ?? null),
  ajaxAll: async (urls) => {
    const list = await sendMessageAsync('legado_ajax_all', Array.isArray(urls) ? urls : [urls]);
    return (list || []).map(_wrapResponse);
  },
  connect: async (url, header, timeout) => _wrapResponse(await sendMessageAsync('legado_connect', String(url), header || null, timeout ?? null)),
  __httpGet: async (url, header) => _wrapResponse(await sendMessageAsync('legado_connect', String(url), header || null)),
  post: async (url, body, header) => _wrapResponse(await sendMessageAsync('legado_post', String(url), body != null ? String(body) : '', header || null)),
  head: async (url, header) => _wrapResponse(await sendMessageAsync('legado_head', String(url), header || null)),
  webView: async (html, url, js) => await sendMessageAsync('legado_webview', html != null ? String(html) : '', url != null ? String(url) : '', js != null ? String(js) : ''),
  webViewGetSource: async (html, url, js, pattern, cacheFirst, delay) =>
    await sendMessageAsync('legado_webview_source', html, url, js, pattern ?? null, delay || 0),
  webViewGetOverrideUrl: async (html, url, js, pattern, cacheFirst, delay) =>
    pattern === undefined
      ? await sendMessageAsync('legado_webview_override', html, url, js)
      : await sendMessageAsync('legado_webview_override', html, url, js, pattern, delay || 0),
  startBrowser: async (url, title) => _wrapResponse(await sendMessageAsync('legado_start_browser', String(url || baseUrl), title != null ? String(title) : '')),
  startBrowserAwait: async (url, title) => _wrapResponse(await sendMessageAsync('legado_start_browser', String(url || baseUrl), title != null ? String(title) : '')),
  put: (k, v) => sendMessage('legado_put_var', String(k), v != null ? String(v) : ''),
  get: (k) => sendMessage('legado_get_var', String(k)),
  setContent: (c, u) => {
    const doc = c && typeof c.outerHtml === 'function' ? c.outerHtml() : c;
    if (u != null && String(u)) baseUrl = String(u);
    sendMessage('legado_set_content', doc ?? '', baseUrl);
    return java;
  },
  getString: (rule, content, isUrl) => _ruleQuery('legado_get_string', rule, content, isUrl),
  getStringList: (rule, content, isUrl) => _ruleQuery('legado_get_string_list', rule, content, isUrl),
  getElements: (rule) => _wrapElements(sendMessage('legado_get_elements', String(rule))),
  getElement: (rule) => _wrapElements(sendMessage('legado_get_elements', String(rule))),
  base64Encode: (s, flags) => sendMessage('legado_base64_encode', String(s ?? '')),
  base64Decode: (s, flags) => sendMessage('legado_base64_decode', String(s ?? '')),
  hexDecodeToString: (s) => sendMessage('legado_hex_decode', String(s ?? '')),
  hexEncodeToString: (s) => sendMessage('legado_hex_encode', String(s ?? '')),
  md5Encode: (s) => sendMessage('legado_md5', String(s ?? ''), false),
  md5Encode16: (s) => sendMessage('legado_md5', String(s ?? ''), true),
  digestHex: (data, alg) => sendMessage('legado_digest_hex', String(data ?? ''), String(alg || 'sha256')),
  hmacHex: (data, alg, key) => sendMessage('legado_hmac_hex', String(data ?? ''), String(alg || 'hmacsha256'), String(key ?? '')),
  createSymmetricCrypto: (transformation, key, iv) => ({
    encryptBase64: (data) => sendMessage('legado_symmetric_crypto', 'encryptBase64', String(transformation), String(key ?? ''), iv != null ? String(iv) : '', String(data ?? '')),
    encryptHex: (data) => sendMessage('legado_symmetric_crypto', 'encryptHex', String(transformation), String(key ?? ''), iv != null ? String(iv) : '', String(data ?? '')),
    decryptStr: (data) => sendMessage('legado_symmetric_crypto', 'decryptBase64', String(transformation), String(key ?? ''), iv != null ? String(iv) : '', String(data ?? '')),
    decryptHexStr: (data) => sendMessage('legado_symmetric_crypto', 'decryptHex', String(transformation), String(key ?? ''), iv != null ? String(iv) : '', String(data ?? ''))
  }),
  encodeURI: (s, enc) => sendMessage('legado_encode_uri', String(s ?? ''), enc != null ? String(enc) : ''),
  timeFormat: (ts) => sendMessage('legado_time_format', Number(ts || 0)),
  timeFormatUTC: (ts, fmt, sh) => sendMessage('legado_time_format', Number(ts || 0), String(fmt), Number(sh || 0)),
  toNumChapter: (text) => text == null ? null : sendMessage('legado_num_chapter', String(text)),
  htmlFormat: (s) => sendMessage('legado_html_format', String(s ?? '')),
  randomUUID: () => sendMessage('legado_random_uuid', ''),
  log: (m) => sendMessage('legado_log', typeof m === 'object' ? JSON.stringify(m) : String(m)),
  toast: (m) => sendMessage('legado_log', '[toast] ' + String(m)),
  longToast: (m) => sendMessage('legado_log', '[toast] ' + String(m)),
  t2s: (s) => String(s ?? ''),
  s2t: (s) => String(s ?? '')
};

var cookie = {
  getCookie: (url, key) => sendMessage('legado_cookie_get', String(url || ''), key != null ? String(key) : null),
  setCookie: (url, ck) => sendMessage('legado_cookie_set', String(url || ''), String(ck || '')),
  removeCookie: (url) => sendMessage('legado_cookie_remove', String(url || ''))
};

var cache = {
  get: (k) => sendMessage('legado_cache_get', String(k)),
  put: (k, v, ttl) => sendMessage('legado_cache_put', String(k), v != null ? String(v) : '', Number(ttl || 0)),
  delete: (k) => sendMessage('legado_cache_delete', String(k))
};

var source = {
  getKey: () => sendMessage('legado_source_op', 'getKey'),
  get bookSourceUrl() { return source.getKey(); },
  get bookSourceName() { return sendMessage('legado_source_op', 'getBookSourceName'); },
  get bookSourceGroup() { return sendMessage('legado_source_op', 'getBookSourceGroup'); },
  get bookSourceType() { return Number(sendMessage('legado_source_op', 'getBookSourceType')); },
  getBookSourceUrl: () => source.bookSourceUrl,
  getBookSourceName: () => source.bookSourceName,
  getBookSourceGroup: () => source.bookSourceGroup,
  getBookSourceType: () => source.bookSourceType,
  getVariable: () => sendMessage('legado_source_op', 'getVariable'),
  setVariable: (v) => sendMessage('legado_source_op', 'setVariable', v != null ? String(v) : ''),
  getLoginHeader: () => sendMessage('legado_source_op', 'getLoginHeader'),
  putLoginHeader: (h) => sendMessage('legado_source_op', 'putLoginHeader', h != null ? String(h) : ''),
  getLoginHeaderMap: () => sendMessage('legado_source_op', 'getLoginHeaderMap'),
  getLoginInfoMap: () => sendMessage('legado_source_op', 'getLoginInfoMap')
};

var book = {
  get origin() { return source.getKey(); },
  get name() { return sendMessage('legado_book_op', 'get', 'name'); },
  get author() { return sendMessage('legado_book_op', 'get', 'author'); },
  get bookUrl() { return sendMessage('legado_book_op', 'get', 'bookUrl'); },
  get tocUrl() { return sendMessage('legado_book_op', 'get', 'tocUrl'); },
  putVariable: (k, v) => sendMessage('legado_book_op', 'putVar', String(k), v != null ? String(v) : ''),
  getVariable: (k) => sendMessage('legado_book_op', 'getVar', String(k))
};

var chapter = {
  get title() { return sendMessage('legado_chapter_op', 'title'); },
  get url() { return sendMessage('legado_chapter_op', 'url'); },
  get index() { return Number(sendMessage('legado_chapter_op', 'index') || 0); },
  get isVolume() { return !!sendMessage('legado_chapter_op', 'isVolume'); },
  get isVip() { return !!sendMessage('legado_chapter_op', 'isVip'); },
  get isPay() { return !!sendMessage('legado_chapter_op', 'isPay'); },
  putVariable: (k, v) => sendMessage('legado_chapter_op', 'putVar', String(k), v != null ? String(v) : ''),
  getVariable: (k) => sendMessage('legado_chapter_op', 'getVar', String(k))
};
''';
}
