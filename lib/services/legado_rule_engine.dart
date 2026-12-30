import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:json_path/json_path.dart';
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import 'legado_http_client.dart';
import 'legado_js_engine.dart';

/// Complete Legado rule engine supporting CSS, Legado shorthand
/// (`class.`/`tag.`/`id.`/`!idx`), XPath (`//` / `@XPath:`), JSONPath
/// (`$.` / `@Json:`), Regex (`##pat##rep` / `:regex`), combinators
/// (`&&` / `||` / `%%`), variables (`@put:` / `@get:` / `{{...}}`), and
/// full-capability chained JS (`@js:` / `<js>...</js>`).
class LegadoRuleEngine {
  LegadoRuleEngine({required LegadoJsEngine jsEngine}) : _js = jsEngine {
    _js.attachRuleCallbacks(
      queryString: (rule, content, ctx, isUrl) => evalStringSync(
        rule,
        content: content,
        baseUrl: ctx.baseUrl,
        ctx: ctx,
        isUrl: isUrl,
      ),
      queryList: (rule, content, ctx, isUrl) => evalStringListSync(
        rule,
        content: content,
        baseUrl: ctx.baseUrl,
        ctx: ctx,
        isUrl: isUrl,
      ),
      queryElements: (rule, content, baseUrl) =>
          _evalElementsNoJs(rule, content, baseUrl)
              .map(
                (item) => item is List<String> ? item.first : item.toString(),
              )
              .toList(growable: false),
      elementAttribute: (content, name) =>
          _rootContentElements(
            _documentFor(content),
          ).firstOrNull?.attributes[name.toLowerCase()] ??
          '',
    );
  }

  final LegadoJsEngine _js;

  static final _templateBracePattern = RegExp(
    r'\{\{(\s*@get:\{[^}]*\}\s*|[\s\S]*?)\}\}',
  );
  static final _titleTemplate = RegExp(r'\{\{\s*(?:chapter\.)?title\s*\}\}');
  static final _replacementToken = RegExp(
    [r'\$(\d+)', _titleTemplate.pattern].join('|'),
  );
  static final _putRulePattern = RegExp(
    r'@put:\{((?:[^"}]|"(?:\\.|[^"\\])*")*)\}',
    caseSensitive: false,
  );
  static final _getRulePattern = RegExp(
    r'@get:\{([^{}]+)\}',
    caseSensitive: false,
  );

  static String _expandGets(String text, String Function(String) lookup) =>
      text.contains('@')
      ? text.replaceAllMapped(_getRulePattern, (m) => lookup(m[1]!.trim()))
      : text;

  static final _captureRef = RegExp(r'\$(\d{1,2})');
  static final _containsText = RegExp(
    r':contains\(([^()]*)\)$',
    caseSensitive: false,
  );
  static final _jsoupEq = RegExp(r':eq\(\s*(\d+)\s*\)$', caseSensitive: false);
  static final _nthChild = RegExp(
    r':nth-child\(\s*(?:(odd|even)|([+-]?\d*)n(?:\s*([+-])\s*(\d+))?|([+-]?\d+))\s*\)$',
    caseSensitive: false,
  );
  static final _attributeRegex = RegExp(
    r'''\[\s*([\w:-]+)\s*~=\s*(?![\s'"])((?:[^\[\]]|\[[^\]]*\])+)\]$''',
  );
  static final _htmlBreak = RegExp(
    r'<(/?)(br|hr|p|div|article|dd|dl|h[1-6])(?=[\s/>])[^>]*>',
    caseSensitive: false,
  );
  static final _documentPath = RegExp(r'^/(html|head|body)(?=/|\[|$)');
  static final _mode = RegExp(r'^@(css|json|xpath):', caseSensitive: false);
  static final _flags = RegExp(r'^\(\?([ims]+)\)');
  static final _jsPrefix = RegExp('@js:', caseSensitive: false);
  static final _jsReplacementLine = RegExp(r'^[ \t]*##', multiLine: true);
  static final _jsTagPattern = RegExp(
    r'<js>([\s\S]*?)</js>',
    caseSensitive: false,
  );
  static final _simpleJsonPathPattern = RegExp(
    r'^\$\.([A-Za-z0-9_$]+(?:\.[A-Za-z0-9_$]+)*)$',
  );
  static final _jsonKeyPattern = RegExp(
    r'^[a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+|\[(?:\*|\d+)\])*$',
  );
  static final _jsonPlaceholder = RegExp(
    r'\{(\$\.[a-zA-Z0-9_$]+(?:\.[a-zA-Z0-9_$]+|\[(?:\*|\d+)\])*)\}',
  );
  static final Map<String, JsonPath> _jsonPathCache = <String, JsonPath>{};

  static const _jsonCacheMaxLength = 8192;
  String? _lastJsonSource;
  Object? _lastJsonValue;

  // Several independent selectors usually read the same immutable response.
  // Limit retention to one small document. Selector chains never mutate it.
  String? _lastSource;
  dom.Document? _lastDocument;
  static final _tableFragment = RegExp(
    r'^\s*<(tr|td|th|thead|tbody|tfoot|caption|colgroup|col)(?:\s|>)',
    caseSensitive: false,
  );

  dom.Document _documentFor(String source) {
    if (source == _lastSource) return _lastDocument!;
    // Book/TOC rows are passed between rules as outer HTML. A document
    // parser outside a table silently drops tr/td tags and their attributes.
    final tag = _tableFragment.firstMatch(source)?[1]?.toLowerCase();
    final dom.Document document;
    if (tag == null) {
      document = html_parser.parse(source);
    } else {
      final container = switch (tag) {
        'td' || 'th' => 'tr',
        'tr' => 'tbody',
        'col' => 'colgroup',
        _ => 'table',
      };
      final fragment = html_parser.parseFragment(source, container: container);
      document = html_parser.parse('');
      document.body!.nodes.addAll(fragment.nodes.toList());
    }
    if (source.length <= 256 * 1024) {
      _lastSource = source;
      _lastDocument = document;
    }
    return document;
  }

  /// Regular-expression rows retain their numbered captures as a list.
  /// Other rows are HTML or JSON strings.
  Future<List<Object>> evalElements(
    String rawRule, {
    required dynamic content,
    required LegadoJsContext ctx,
  }) async {
    final trimmed = rawRule.trim();
    if (trimmed.isEmpty) return const [];

    final (ruleBody, putMap) = _extractPutRules(trimmed);
    if (putMap.isNotEmpty) {
      for (final e in putMap.entries) {
        final v = await evalString(e.value, content: content, ctx: ctx);
        ctx.variables[e.key] = v;
      }
    }
    if (ruleBody.isEmpty) return const [];

    // Handle leading/chained `<js>...</js>` or `@js:`
    final segments = _splitJsSegments(ruleBody);
    dynamic current = content;

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isJs) {
        ctx.result = current;
        current = await _evalRuleScript(seg.text, ctx, content);
      } else {
        final isLast = i == segments.length - 1;
        final items = _evalElementsNoJs(seg.text, current, ctx.baseUrl);
        current = isLast ? items : (items.length == 1 ? items.first : items);
      }
    }

    if (current is List) {
      return <Object>[
        for (final item in current)
          if (item is List<String>)
            item
          else if (item is Map || item is List)
            jsonEncode(item)
          else if (item != null && item.toString().isNotEmpty)
            item.toString(),
      ];
    }
    if (current == null) return const [];
    final s = current.toString();
    return s.isEmpty ? const [] : [s];
  }

  /// Evaluate a Legado rule returning a single resolved string (or URL if
  /// [isUrl] is true).
  Future<String> evalString(
    String rawRule, {
    required dynamic content,
    required LegadoJsContext ctx,
    Object? ruleContent,
    bool isUrl = false,
  }) async {
    final trimmed = rawRule.trim();
    if (trimmed.isEmpty) return '';

    if (_simpleJsonPathPattern.hasMatch(trimmed)) {
      final rawJson = content is String ? content : jsonEncode(content);
      final values = _evalJsonPath(rawJson, trimmed, asElements: true);
      var out = _scalar(values, isUrl).trim();
      if (isUrl && out.isNotEmpty) {
        out = LegadoHttpClient.resolveUrl(ctx.baseUrl, out);
      }
      return out;
    }

    final (ruleBody, putMap) = _extractPutRules(trimmed);
    if (putMap.isNotEmpty) {
      for (final e in putMap.entries) {
        final v = await evalString(e.value, content: content, ctx: ctx);
        ctx.variables[e.key] = v;
      }
    }
    if (ruleBody.isEmpty) return '';

    final segments = _splitJsSegments(ruleBody);
    dynamic current = content;

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isJs) {
        ctx.result = current;
        var jsCode = seg.text;
        if (jsCode.contains('{{@@') && jsCode.contains('}}')) {
          jsCode = jsCode.replaceAllMapped(RegExp(r'\{\{@@([^}]+)\}\}'), (m) {
            final rule = (m.group(1) ?? '').trim();
            final val = evalStringSync(
              rule,
              content: current?.toString() ?? '',
              baseUrl: ctx.baseUrl,
              ctx: ctx,
            );
            return val.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
          });
        }
        current = await _evalRuleScript(jsCode, ctx, ruleContent ?? content);
      } else if (seg.text.contains('{{') &&
          seg.text.contains('}}') &&
          !_hasTitleSuffix(seg.text)) {
        current = await _resolveTemplateBraces(
          seg.text,
          content: current,
          ctx: ctx,
          ruleContent: ruleContent ?? content,
        );
      } else {
        final nextIsJs = i + 1 < segments.length && segments[i + 1].isJs;
        final list = _evalStringListNoJs(
          seg.text,
          current,
          ctx.baseUrl,
          ctx.variables,
          variable: ctx.getVariable,
          chapterTitle: ctx.chapterTitle,
          flattenJson: !nextIsJs,
          isUrl: isUrl && i == segments.length - 1,
        );
        current = (nextIsJs && (list.length > 1 || seg.text.contains('&&')))
            ? list
            : _scalar(list, isUrl && i == segments.length - 1);
      }
    }

    final out = current == null ? '' : current.toString().trim();
    if (isUrl && out.isNotEmpty) {
      return LegadoHttpClient.resolveUrl(ctx.baseUrl, out);
    }
    return out;
  }

  // Legado uses getString0 for a single link. A list page often links the
  // cover and title separately. A newline between them is not a usable URL.
  static String _scalar(List<String> values, bool isUrl) =>
      isUrl ? values.firstOrNull ?? '' : values.join('\n');

  /// Evaluate a Legado rule returning a list of strings (used for
  /// `nextTocUrl`, `nextContentUrl`, `java.getStringList`, etc.).
  Future<List<String>> evalStringList(
    String rawRule, {
    required dynamic content,
    required LegadoJsContext ctx,
    bool isUrl = false,
  }) async {
    final trimmed = rawRule.trim();
    if (trimmed.isEmpty) return const [];

    final (ruleBody, putMap) = _extractPutRules(trimmed);
    if (putMap.isNotEmpty) {
      for (final e in putMap.entries) {
        final v = await evalString(e.value, content: content, ctx: ctx);
        ctx.variables[e.key] = v;
      }
    }
    if (ruleBody.isEmpty) return const [];

    final segments = _splitJsSegments(ruleBody);
    dynamic current = content;

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isJs) {
        ctx.result = current;
        current = await _evalRuleScript(seg.text, ctx, content);
      } else if (seg.text.contains('{{') &&
          seg.text.contains('}}') &&
          !_hasTitleSuffix(seg.text)) {
        current = await _resolveTemplateBraces(
          seg.text,
          content: current,
          ctx: ctx,
        );
      } else {
        final list = _evalStringListNoJs(
          seg.text,
          current,
          ctx.baseUrl,
          ctx.variables,
          variable: ctx.getVariable,
          chapterTitle: ctx.chapterTitle,
          isUrl: isUrl && i == segments.length - 1,
        );
        current = list;
      }
    }

    List<String> out;
    if (current is List) {
      out = current
          .where((e) => e != null)
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
    } else if (current == null) {
      out = const [];
    } else {
      out = current
          .toString()
          .split('\n')
          .map((e) => e.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }

    if (isUrl) {
      return out
          .map((u) => LegadoHttpClient.resolveUrl(ctx.baseUrl, u))
          .where((u) => u.isNotEmpty)
          .toSet()
          .toList(growable: false);
    }
    return out;
  }

  /// Synchronous rule evaluation used inside JS `java.getString(...)`.
  String evalStringSync(
    String rawRule, {
    required String content,
    required String baseUrl,
    Map<String, String> variables = const {},
    LegadoJsContext? ctx,
    bool isUrl = false,
  }) {
    final list = evalStringListSync(
      rawRule,
      content: content,
      baseUrl: baseUrl,
      variables: variables,
      ctx: ctx,
      isUrl: isUrl,
    );
    final joined = _scalar(list, isUrl).trim();
    return isUrl && joined.isNotEmpty
        ? LegadoHttpClient.resolveUrl(baseUrl, joined)
        : joined;
  }

  /// Synchronous list evaluation used inside JS `java.getStringList(...)`.
  List<String> evalStringListSync(
    String rawRule, {
    required String content,
    required String baseUrl,
    Map<String, String> variables = const {},
    LegadoJsContext? ctx,
    bool isUrl = false,
  }) {
    return _evalStringListNoJs(
      rawRule.trim(),
      content,
      baseUrl,
      variables,
      variable: ctx?.getVariable,
      chapterTitle: ctx?.chapterTitle,
      isUrl: isUrl,
    );
  }

  // ── Internal template / @put / JS splitting ───────────────────────────────

  Future<dynamic> _evalRuleScript(
    String code,
    LegadoJsContext ctx,
    Object? content,
  ) async {
    // Community rules use @js:##... or put the replacement on its own line.
    // Preserve inline ## inside JavaScript strings and nested selectors.
    final suffix = _jsReplacementLine.firstMatch(code);
    if (suffix == null) return _js.eval(code, ctx, ruleContent: content);
    final script = code.substring(0, suffix.start).trimRight();
    final result = script.isEmpty
        ? ctx.result
        : await _js.eval(script, ctx, ruleContent: content);
    final (_, op) = _splitRegexSuffix(
      code.substring(suffix.start),
      chapterTitle: ctx.chapterTitle,
    );
    if (op == null || result == null) return result;
    if (result is List) {
      return [
        for (final item in result)
          if (item != null) _applyRegexOp(item.toString(), op),
      ];
    }
    return _applyRegexOp(result.toString(), op);
  }

  Future<String> _resolveTemplateBraces(
    String template, {
    required dynamic content,
    required LegadoJsContext ctx,
    Object? ruleContent,
  }) async {
    // replaceRegex runs on the assembled chapter. A dynamic value in its
    // suffix must not turn the rule itself into the returned chapter text.
    if (template.startsWith('##')) {
      final (_, op) = _splitRegexSuffix(
        template,
        chapterTitle: ctx.chapterTitle,
      );
      final text = content?.toString() ?? '';
      if (op == null) return text;
      final pattern = await _interpolate(op.pattern, content, ctx, ruleContent);
      if (pattern.isEmpty) return text;
      return _applyRegexOp(
        text,
        _RegexOp(
          pattern: pattern,
          replacement: await _interpolate(
            op.replacement,
            content,
            ctx,
            ruleContent,
          ),
          firstOnly: op.firstOnly,
          chapterTitle: op.chapterTitle,
        ),
      );
    }
    return _interpolate(template, content, ctx, ruleContent);
  }

  Future<String> _interpolate(
    String template,
    dynamic content,
    LegadoJsContext ctx,
    Object? ruleContent,
  ) async {
    String variables(String text) => _expandGets(text, ctx.getVariable);
    final matches = _templateBracePattern
        .allMatches(template)
        .toList(growable: false);
    if (matches.isEmpty) return variables(template);
    final sb = StringBuffer();
    var last = 0;
    for (final m in matches) {
      sb.write(variables(template.substring(last, m.start)));
      final inner = (m.group(1) ?? '').trim();
      String replacement;
      if (inner.startsWith('@get:')) {
        final key = inner
            .substring(5)
            .trim()
            .replaceAll('{', '')
            .replaceAll('}', '');
        replacement = ctx.getVariable(key);
      } else if (inner.startsWith('@@')) {
        replacement = await evalString(
          inner.substring(2),
          content: content,
          ctx: ctx,
        );
      } else if (inner.startsWith(r'$.') ||
          inner.startsWith('@Json:') ||
          inner.startsWith('//') ||
          inner.startsWith('@XPath:') ||
          inner.startsWith('@css:')) {
        replacement = await evalString(inner, content: content, ctx: ctx);
      } else if (inner == 'key') {
        replacement = ctx.key;
      } else if (inner == 'page') {
        replacement = '${ctx.page}';
      } else if (inner == 'baseUrl') {
        replacement = ctx.baseUrl;
      } else if (ctx.variables.containsKey(inner)) {
        replacement = ctx.variables[inner]!;
      } else if (inner == 'title' || inner == 'chapter.title') {
        replacement = ctx.chapterTitle;
      } else {
        ctx.result = content;
        final val = await _js.eval(
          inner,
          ctx,
          ruleContent: ruleContent ?? content,
        );
        replacement = val?.toString() ?? '';
      }
      sb.write(replacement);
      last = m.end;
    }
    sb.write(variables(template.substring(last)));
    return sb.toString();
  }

  /// Extract `@put:{key1:rule1, key2:rule2}` prefix/inline directives.
  static (String remaining, Map<String, String> puts) _extractPutRules(
    String rule,
  ) {
    if (!rule.contains('@') || !rule.toLowerCase().contains('@put:')) {
      return (rule.trim(), const {});
    }
    final puts = <String, String>{};
    final out = rule.replaceAllMapped(_putRulePattern, (m) {
      final body = m.group(1) ?? '';
      // AnalyzeRule first decodes a JSON object. Commas, colons, quotes and
      // braces inside a selector or a JS expression are part of that value.
      if (body.trimLeft().startsWith('"')) {
        try {
          final json = jsonDecode('{$body}') as Map<String, dynamic>;
          for (final entry in json.entries) {
            if (entry.key.isNotEmpty && entry.value is String) {
              puts[entry.key] = entry.value as String;
            }
          }
          return '';
        } on FormatException {
          // Older unquoted key/value pairs use the loose grammar below.
        }
      }
      for (final part in body.split(',')) {
        final idx = part.indexOf(':');
        if (idx > 0) {
          final k = part.substring(0, idx).trim().replaceAll('"', '');
          final v = part.substring(idx + 1).trim().replaceAll('"', '');
          if (k.isNotEmpty) puts[k] = v;
        }
      }
      return '';
    });
    return (out.trim(), puts);
  }

  static List<({bool isJs, String text})> _splitJsSegments(String rule) {
    final segments = <({bool isJs, String text})>[];
    var rest = rule.trim();
    if (!_jsPrefix.hasMatch(rest) &&
        !(rest.contains('<') && rest.toLowerCase().contains('<js>'))) {
      return [(isJs: false, text: rest)];
    }

    // First split any `<js>...</js>` blocks in order.
    if (_jsTagPattern.hasMatch(rest)) {
      var cursor = 0;
      for (final m in _jsTagPattern.allMatches(rest)) {
        final before = rest.substring(cursor, m.start).trim();
        if (before.isNotEmpty) {
          segments.addAll(_splitAtJs(before));
        }
        final jsBody = (m.group(1) ?? '').trim();
        if (jsBody.isNotEmpty) {
          segments.add((isJs: true, text: jsBody));
        }
        cursor = m.end;
      }
      final tail = rest.substring(cursor).trim();
      if (tail.isNotEmpty) {
        segments.addAll(_splitAtJs(tail));
      }
      return segments;
    }

    return _splitAtJs(rest);
  }

  static List<({bool isJs, String text})> _splitAtJs(String rule) {
    final idx = rule.indexOf(_jsPrefix);
    if (idx < 0) return [(isJs: false, text: rule)];
    final out = <({bool isJs, String text})>[];
    final before = rule.substring(0, idx).trim();
    if (before.isNotEmpty) out.add((isJs: false, text: before));
    final jsCode = rule.substring(idx + 4).trim();
    if (jsCode.isNotEmpty) out.add((isJs: true, text: jsCode));
    return out;
  }

  // ── Non-JS core rule evaluation (combinators, XPath, JSONPath, CSS, Regex) ─

  static String _normalizeMode(String rule) {
    if (rule.startsWith('@@')) return rule.substring(2).trimLeft();
    if (!rule.startsWith('@')) return rule;
    return rule.replaceFirstMapped(
      _mode,
      (m) => switch (m[1]!.toLowerCase()) {
        'css' => '@css:',
        'json' => '@Json:',
        _ => '@XPath:',
      },
    );
  }

  static RegExp _compile(String pattern, {bool multiLine = false}) {
    final flags = _flags.firstMatch(pattern);
    final modes = flags?[1] ?? '';
    return RegExp(
      flags == null ? pattern : pattern.substring(flags.end),
      caseSensitive: !modes.contains('i'),
      multiLine: multiLine || modes.contains('m'),
      dotAll: modes.contains('s'),
    );
  }

  static List<List<String>> _regexRows(String pattern, dynamic content) {
    var input = content is String ? content : jsonEncode(content);
    // In an all-in-one regex, && narrows the input for the next expression.
    final stages = _splitTopLevel(
      pattern,
      '&&',
    ).where((s) => s.isNotEmpty).toList();
    for (var i = 0; i < stages.length; i++) {
      final matches = _compile(stages[i]).allMatches(input);
      if (i == stages.length - 1) {
        return [
          for (final match in matches)
            [
              for (var group = 0; group <= match.groupCount; group++)
                match[group] ?? '',
            ],
        ];
      }
      input = matches.map((match) => match[0]!).join();
      if (input.isEmpty) break;
    }
    return const [];
  }

  static List<T> _combine<T extends Object>(
    String expression,
    List<T> Function(String) evaluate,
  ) {
    // A replacement-only rule can itself contain a literal &&, || or %%.
    if (expression.startsWith('##')) return evaluate(expression);
    for (final op in const ['||', '&&', '%%']) {
      if (!expression.contains(op)) continue;
      final branches = _splitTopLevel(expression, op);
      if (branches.length < 2) continue;
      if (op == '||') {
        _InvalidElementIndex? invalid;
        for (final branch in branches) {
          try {
            final values = _combine(branch, evaluate);
            if (values.any((v) => v is! String || v.trim().isNotEmpty)) {
              return values;
            }
          } on _InvalidElementIndex catch (error) {
            invalid = error;
          }
        }
        if (invalid != null) throw invalid;
        return <T>[];
      }
      final groups = branches.map((b) => _combine(b, evaluate));
      if (op == '&&') return groups.expand((items) => items).toList();
      return _interleave(groups.toList());
    }
    return evaluate(expression);
  }

  List<Object> _evalElementsNoJs(String rule, dynamic content, String baseUrl) {
    final r = rule.trim();
    if (r.isEmpty) return const [];
    final reverse = r.startsWith('-') && !r.startsWith('--');
    final body = (reverse ? r.substring(1).trim() : r).replaceFirst(
      RegExp(r'^\+'),
      '',
    );
    final result = body.startsWith(':')
        ? _regexRows(body.substring(1), content)
        : _combine<Object>(
            body,
            (part) =>
                _evalElementsSingle(_normalizeMode(part), content, baseUrl),
          );
    return reverse ? result.reversed.toList(growable: false) : result;
  }

  List<String> _evalElementsSingle(
    String rule,
    dynamic content,
    String baseUrl,
  ) {
    final r = rule.trim();
    if (r.isEmpty) return const [];
    final rawStr = content is String ? content : jsonEncode(content);

    // 1. JSONPath (`$.` / `@Json:`)
    if (r.startsWith(r'$.') || r.startsWith(r'$[') || r.startsWith('@Json:')) {
      final expr = r.startsWith('@Json:') ? r.substring(6).trim() : r;
      final normalized = expr.startsWith(r'$') ? expr : '\$.$expr';
      return _evalJsonPath(rawStr, normalized, asElements: true);
    }

    // On JSON input, Legado also accepts unprefixed collection paths,
    // including nested arrays such as volumes[*].chapters[*].
    if (_looksLikeJsonKey(rawStr, r)) {
      return _evalJsonPath(rawStr, '\$.$r', asElements: true);
    }

    // 2. XPath (`//` / `@XPath:`)
    if (r.startsWith('/') || r.startsWith('@XPath:')) {
      final expr = r.startsWith('@XPath:') ? r.substring(7).trim() : r;
      return _evalXPath(rawStr, expr, asElements: true);
    }

    // 3. CSS (`@css:`) or Legado default shorthand
    final cssRule = r.startsWith('@css:') ? r.substring(5).trim() : r;
    final (selPart, regexOp) = _splitRegexSuffix(cssRule);
    final doc = _documentFor(rawStr);
    final nodes = _selectNodesByLegadoChain(doc, selPart);
    var out = nodes.map((n) => n.outerHtml).toList(growable: false);
    if (regexOp != null) {
      out = out
          .map((s) => _applyRegexOp(s, regexOp))
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }
    return out;
  }

  List<String> _evalStringListNoJs(
    String rule,
    dynamic content,
    String baseUrl,
    Map<String, String> variables, {
    String Function(String)? variable,
    String? chapterTitle,
    bool flattenJson = true,
    bool isUrl = false,
  }) {
    final r = rule.trim();
    if (r.isEmpty) return const [];

    String lookup(String key) => variable?.call(key) ?? variables[key] ?? '';
    return _combine<String>(r, (part) {
      return _evalStringListSingle(
        _normalizeMode(part),
        content,
        baseUrl,
        lookup: lookup,
        chapterTitle: chapterTitle,
        flattenJson: flattenJson,
        isUrl: isUrl,
      );
    });
  }

  List<String> _evalStringListSingle(
    String rule,
    dynamic content,
    String baseUrl, {
    required String Function(String) lookup,
    String? chapterTitle,
    required bool flattenJson,
    bool isUrl = false,
  }) {
    final r = rule.trim();
    if (r.isEmpty) return const [];

    final (mainRule, regexOp) = _splitRegexSuffix(
      r,
      chapterTitle: chapterTitle,
      lookup: lookup,
    );
    final groups = content is List<String> ? content : null;
    final rawStr =
        groups?.firstOrNull ??
        (content is String ? content : jsonEncode(content));

    List<String> rawValues;
    if (mainRule.isEmpty) {
      rawValues = [rawStr];
    } else if (mainRule.contains('@') && _getRulePattern.hasMatch(mainRule)) {
      // AnalyzeRule treats a selector containing @get:{...} as a literal
      // template. Split operators before inserting the stored values.
      final value = _expandGets(mainRule, lookup);
      rawValues = value.isEmpty ? const [] : [value];
    } else if (mainRule.startsWith('@get:')) {
      final value = lookup(mainRule.substring(5).trim());
      rawValues = value.isEmpty ? const [] : [value];
    } else if (groups != null && _captureRef.hasMatch(mainRule)) {
      // Only expand the selector here. Backreferences in a ## replacement
      // belong to that replacement's own match.
      rawValues = [
        mainRule.replaceAllMapped(_captureRef, (match) {
          final index = int.parse(match[1]!);
          return index < groups.length ? groups[index] : '';
        }),
      ];
    } else if (mainRule.contains(r'{$.') &&
        _jsonPlaceholder.hasMatch(mainRule) &&
        (rawStr.trimLeft().startsWith('{') ||
            rawStr.trimLeft().startsWith('['))) {
      // JSONPath interpolation is scoped to this row. Preserve surrounding
      // URL options and never interpret the substituted value as a selector.
      final template = mainRule.startsWith('@Json:')
          ? mainRule.substring(6).trim()
          : mainRule;
      rawValues = [
        template.replaceAllMapped(
          _jsonPlaceholder,
          (match) =>
              _evalJsonPath(rawStr, match[1]!, asElements: false).join('\n'),
        ),
      ];
    } else if (mainRule.startsWith(r'$.') ||
        mainRule.startsWith(r'$[') ||
        mainRule.startsWith('@Json:')) {
      final expr = mainRule.startsWith('@Json:')
          ? mainRule.substring(6).trim()
          : mainRule;
      final normalized = expr.startsWith(r'$') ? expr : '\$.$expr';
      // Pagination rules can point at the array itself (`$.pages`) as well
      // as its elements (`$.pages[*]`). Resolve every URL independently.
      rawValues = _evalJsonPath(rawStr, normalized, asElements: flattenJson);
    } else if (mainRule.startsWith('/') || mainRule.startsWith('@XPath:')) {
      final expr = mainRule.startsWith('@XPath:')
          ? mainRule.substring(7).trim()
          : mainRule;
      rawValues = _evalXPath(rawStr, expr, asElements: false);
    } else if (_looksLikeJsonKey(rawStr, mainRule)) {
      rawValues = _evalJsonPath(
        rawStr,
        '\$.$mainRule',
        asElements: flattenJson,
      );
    } else {
      final cssBody = mainRule.startsWith('@css:')
          ? mainRule.substring(5).trim()
          : mainRule;
      rawValues = _evalCssOrShorthandValue(rawStr, cssBody);
    }

    if (regexOp != null) {
      // Jsoup pretty-prints block boundaries before applying ##. Keep a
      // line-scoped replacement from consuming the rest of a minified page.
      if (mainRule.toLowerCase().endsWith('@html')) {
        rawValues = [
          for (final html in rawValues)
            html.replaceAllMapped(_htmlBreak, (m) {
              if (m[1] == '/') return '${m[0]}\n';
              final tag = m[2]!.toLowerCase();
              if (tag == 'br' || tag == 'hr') return '\n${m[0]}\n';
              return '\n${m[0]}';
            }).trim(),
        ];
      }
      rawValues = rawValues
          .map((s) => _applyRegexOp(s, regexOp))
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }

    if (isUrl) {
      return rawValues
          .map((u) => LegadoHttpClient.resolveUrl(baseUrl, u))
          .where((u) => u.isNotEmpty)
          .toList(growable: false);
    }
    return rawValues;
  }

  static bool _looksLikeJsonKey(String rawStr, String rule) {
    final t = rawStr.trimLeft();
    if (!t.startsWith('{') && !t.startsWith('[')) return false;
    return _jsonKeyPattern.hasMatch(rule) &&
        !rule.startsWith('class.') &&
        !rule.startsWith('tag.') &&
        !rule.startsWith('id.');
  }

  // ── JSONPath ─────────────────────────────────────────────────────────────

  dynamic _decodeJsonCached(String rawJson) {
    if (identical(rawJson, _lastJsonSource)) return _lastJsonValue;
    final decoded = jsonDecode(rawJson);
    if (rawJson.length <= _jsonCacheMaxLength) {
      _lastJsonSource = rawJson;
      _lastJsonValue = decoded;
    }
    return decoded;
  }

  List<String> _evalJsonPath(
    String rawJson,
    String expr, {
    required bool asElements,
  }) {
    dynamic decoded;
    try {
      decoded = _decodeJsonCached(rawJson);
    } catch (_) {
      return const [];
    }
    final simple = _simpleJsonPathPattern.firstMatch(expr);
    if (simple != null) {
      Object? value = decoded;
      for (final key in simple.group(1)!.split('.')) {
        if (value is! Map || !value.containsKey(key)) return const [];
        value = value[key];
      }
      return _jsonValuesToStrings(value, asElements: asElements);
    }
    try {
      var jp = _jsonPathCache[expr];
      if (jp == null) {
        jp = JsonPath(expr);
        if (_jsonPathCache.length >= 256) _jsonPathCache.clear();
        _jsonPathCache[expr] = jp;
      }
      final out = <String>[];
      for (final m in jp.read(decoded)) {
        final v = m.value;
        if (v == null) continue;
        if (asElements && v is List) {
          for (final item in v) {
            if (item == null) continue;
            out.add(item is Map || item is List ? jsonEncode(item) : '$item');
          }
        } else if (v is Map || v is List) {
          out.add(jsonEncode(v));
        } else {
          out.add(v.toString());
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static List<String> _jsonValuesToStrings(
    Object? value, {
    required bool asElements,
  }) {
    if (value == null) return const [];
    if (asElements && value is List) {
      final out = <String>[];
      for (final item in value) {
        if (item == null) continue;
        out.add(item is Map || item is List ? jsonEncode(item) : '$item');
      }
      return out;
    }
    if (value is Map || value is List) return [jsonEncode(value)];
    return [value.toString()];
  }

  // ── XPath ────────────────────────────────────────────────────────────────

  List<String> _evalXPath(
    String rawHtml,
    String expr, {
    required bool asElements,
  }) {
    try {
      final doc = _documentFor(rawHtml);
      dom.Node root = doc.documentElement!;
      if (expr.startsWith('/') && !expr.startsWith('//')) {
        // Legado runs /child on the selected list row. Re-parsing its outer
        // HTML adds html/body parents which are not part of that row.
        final start = _documentPath.firstMatch(expr)?[1];
        if (start == 'html') {
          root = doc;
        } else if (start == null && doc.body?.children.length == 1) {
          root = doc.body!.children.first;
        }
      }
      final xp = HtmlXPath.node(root);
      // The Dart XPath adapter exposes element children only. Select the
      // parent first so /text() can return individual direct text nodes.
      const htmlSuffix = '/html()';
      const textSuffix = '/text()';
      if (expr.endsWith(textSuffix) && !expr.endsWith('//text()')) {
        final path = expr.substring(0, expr.length - textSuffix.length);
        final parents = path.isEmpty
            ? [root]
            : xp.query(path).nodes.map((n) => n.node);
        return parents
            .expand((node) => node.nodes.whereType<dom.Text>())
            .map((node) => node.data.trim())
            .where((text) => text.isNotEmpty)
            .toList(growable: false);
      }
      final innerHtml = !asElements && expr.endsWith(htmlSuffix);
      final query = xp.query(
        innerHtml ? expr.substring(0, expr.length - htmlSuffix.length) : expr,
      );
      if (innerHtml) {
        return query.nodes
            .map((n) => n.node)
            .whereType<dom.Element>()
            .map((node) => node.innerHtml.trim())
            .where((html) => html.isNotEmpty)
            .toList(growable: false);
      }
      if (asElements) {
        return query.nodes
            .map(
              (n) => n.node is dom.Element
                  ? (n.node as dom.Element).outerHtml
                  : (n.text ?? ''),
            )
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      }
      final attrs = query.attrs
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (attrs.isNotEmpty) return attrs;
      return query.nodes
          .map((n) => (n.text ?? '').trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  // ── CSS & Legado Shorthand (`class.foo.0@tag.a.0@text`) ──────────────────

  static const _terminalExtractors = <String>{
    'text',
    'textnodes',
    'owntext',
    'html',
    'all',
    'href',
    'src',
    'data-src',
    'data-original',
    'content',
    'title',
    'alt',
    'value',
  };

  List<String> _evalCssOrShorthandValue(String rawHtml, String rule) {
    final doc = _documentFor(rawHtml);
    final parts = rule
        .split('@')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.isEmpty) return const [];

    String extractor = 'text';
    List<String> selectorSteps;
    // A bare data-* rule can read a custom attribute from the selected row.
    // If no such attribute exists, keep supporting custom element selectors.
    final first = parts.first.toLowerCase();
    if (parts.length == 1 &&
        (_terminalExtractors.contains(first) ||
            first.startsWith('data-') &&
                _rootContentElements(
                  doc,
                ).any((el) => el.attributes.containsKey(first)))) {
      extractor = parts[0];
      selectorSteps = const [];
    } else if (parts.length >= 2 &&
        (_terminalExtractors.contains(parts.last.toLowerCase()) ||
            !parts.last.contains('.') &&
                !parts.last.contains('#') &&
                !parts.last.contains(' ') &&
                !parts.last.contains('[') &&
                !parts.last.contains(':'))) {
      extractor = parts.last;
      selectorSteps = parts.sublist(0, parts.length - 1);
    } else {
      selectorSteps = parts;
    }

    final nodes = selectorSteps.isEmpty
        ? _rootContentElements(doc)
        : _selectNodesByLegadoSteps(doc, selectorSteps);

    return nodes
        .map((el) => _extractFromElement(el, extractor))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  List<dom.Element> _rootContentElements(dom.Document doc) {
    final body = doc.body;
    if (body == null) return const [];
    if (body.children.length == 1) return [body.children.first];
    return [body];
  }

  List<dom.Element> _selectNodesByLegadoChain(dom.Document doc, String chain) {
    final steps = chain
        .split('@')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (steps.isEmpty) return _rootContentElements(doc);
    return _selectNodesByLegadoSteps(doc, steps);
  }

  List<dom.Element> _selectNodesByLegadoSteps(
    dom.Document doc,
    List<String> steps,
  ) {
    List<dom.Element> current = _rootContentElements(doc);
    for (var i = 0; i < steps.length; i++) {
      final step = steps[i];
      if (i == 0 &&
          (step == 'body' || step == 'tag.body' || step == 'tag.body.0')) {
        current = doc.body != null ? [doc.body!] : const [];
        continue;
      }
      if (i == 0 &&
          (step == 'html' || step == 'tag.html' || step == 'tag.html.0')) {
        current = doc.documentElement != null
            ? [doc.documentElement!]
            : const [];
        continue;
      }
      final next = <dom.Element>[];
      for (final root in current) {
        next.addAll(_selectStepFromRoot(root, step));
      }
      current = next;
      if (current.isEmpty) break;
    }
    return current;
  }

  static final _bracketIndices = RegExp(r'\[\s*(!?)\s*([-\d,: ]+)\]$');
  static final _legacyIndices = RegExp(r'\.(-?\d+(?::-?\d+)*)$');
  static final _excludedIndices = RegExp(r'!(-?\d+(?:[:,]-?\d+)*)$');

  // AnalyzeByJSoup indexes each parent separately. Ranges include both
  // endpoints, run in either direction and preserve the first occurrence
  // when a list names the same element more than once.
  static List<dom.Element> _selectIndices(
    List<dom.Element> items,
    String expression, {
    required bool exclude,
  }) {
    final count = items.length;
    if (count == 0) return const [];
    int offset(int value) => value < 0 ? count + value : value;
    final selected = <int>{};
    for (final entry in expression.split(',')) {
      final fields = entry.trim().split(':');
      if (fields.length == 1) {
        final value = int.tryParse(fields.first);
        if (value == null) return const [];
        final index = offset(value);
        if (index >= 0 && index < count) selected.add(index);
        continue;
      }
      if (fields.length > 3) return const [];
      final start = offset(int.tryParse(fields.first) ?? 0);
      final end = offset(int.tryParse(fields[1]) ?? -1);
      if ((start < 0 && end < 0) || (start >= count && end >= count)) continue;
      final first = start.clamp(0, count - 1);
      final last = end.clamp(0, count - 1);
      var step = fields.length == 3 ? int.tryParse(fields[2]) ?? 1 : 1;
      if (step <= 0) step = step <= -count ? 1 : count + step;
      final direction = first <= last ? 1 : -1;
      for (var i = 0; i <= (last - first).abs(); i += step) {
        selected.add(first + direction * i);
      }
    }
    return exclude
        ? [
            for (var i = 0; i < count; i++)
              if (!selected.contains(i)) items[i],
          ]
        : [for (final i in selected) items[i]];
  }

  List<dom.Element> _selectStepFromRoot(dom.Element root, String rawStep) {
    var step = rawStep.trim();
    final bracket = _bracketIndices.firstMatch(step);
    if (bracket != null) step = step.substring(0, bracket.start).trim();
    // Strip the index before dispatch so .0 and children.0 both select
    // the first direct child, just like children[0].
    final suffix =
        _legacyIndices.firstMatch(step) ?? _excludedIndices.firstMatch(step);
    if (suffix != null) step = step.substring(0, suffix.start).trim();

    // Legado shorthand prefixes: `class.foo.0`, `tag.div.0`, `id.main`, `children`, `text.xxx`
    List<dom.Element> matched;
    if (step == 'children' || step.isEmpty) {
      matched = root.children.toList(growable: false);
    } else if (step.startsWith('class.')) {
      final clsSelector = step
          .substring(6)
          .trim()
          .split(RegExp(r'\s+'))
          .where((c) => c.isNotEmpty)
          .map((c) => '.$c')
          .join();
      matched = _queryAllIncludingSelf(root, clsSelector);
    } else if (step.startsWith('tag.')) {
      final tag = step.substring(4).trim();
      // Jsoup getElementsByTag counts the context element before any
      // matching descendants. Keep the original node for later steps.
      matched = root.localName == tag.toLowerCase()
          ? [root, ...root.querySelectorAll(root.localName!)]
          : _queryAllIncludingSelf(root, tag);
    } else if (step.startsWith('id.')) {
      matched = _queryAllIncludingSelf(root, '#${step.substring(3).trim()}');
    } else if (step.startsWith('text.')) {
      // Legado uses Jsoup getElementsContainingOwnText. The root itself
      // can be the only link in a fragment, and a child's text must not
      // make a wrapping link or container look like a match.
      final needle = step.substring(5).trim().toLowerCase();
      matched = [
        for (final element in [root, ...root.querySelectorAll('*')])
          if (_jsoupText(element, own: true).toLowerCase().contains(needle))
            element,
      ];
    } else {
      // An unescaped top-level ! is an index exclusion. The numeric form
      // was consumed above. Don't report a malformed rule as an empty page.
      if (step.contains('!') && _splitTopLevel(step, '!').length > 1) {
        throw const _InvalidElementIndex();
      }
      try {
        matched = _queryAllIncludingSelf(root, step);
      } catch (_) {
        matched = const [];
      }
    }

    if (suffix != null) {
      matched = _selectIndices(
        matched,
        suffix[1]!.replaceAll(':', ','),
        exclude: suffix[0]!.startsWith('!'),
      );
    }
    if (bracket != null) {
      matched = _selectIndices(
        matched,
        bracket[2]!,
        exclude: bracket[1] == '!',
      );
    }

    return matched;
  }

  List<dom.Element> _queryAllIncludingSelf(dom.Element root, String selector) {
    final s = selector.trim();
    if (s.isEmpty) return const [];
    // A trailing pseudo-class belongs only to its selector, not the entire
    // comma-separated group. Jsoup returns each node once in document order.
    if (s.contains(',') && s.contains(':')) {
      final branches = _splitTopLevel(s, ',');
      if (branches.length > 1) {
        final matches = <dom.Element>{
          for (final branch in branches)
            ..._queryAllIncludingSelf(root, branch),
        };
        return [
          if (matches.contains(root)) root,
          ...root.querySelectorAll('*').where(matches.contains),
        ];
      }
    }
    // Jsoup :eq(n) uses the zero-based element sibling index, unlike
    // Legado's .n, which indexes the filtered result list.
    final eq = _jsoupEq.firstMatch(s);
    if (eq != null) {
      final index = int.tryParse(eq[1]!);
      if (index == null) return const [];
      return _queryAllIncludingSelf(
        root,
        '${s.substring(0, eq.start)}:nth-child(${index + 1})',
      );
    }
    // package:html lacks An+B and indexes all nodes for numeric nth-child.
    // CSS counts element siblings from one, before filtering by tag or class.
    final nth = _nthChild.firstMatch(s);
    if (nth != null) {
      final parity = nth[1]?.toLowerCase();
      final step = switch (nth[2]) {
        null => parity == null ? 0 : 2,
        '' || '+' => 1,
        '-' => -1,
        final digits => int.tryParse(digits),
      };
      final offset = parity == 'odd'
          ? 1
          : int.tryParse(nth[5] ?? nth[4] ?? '0');
      if (step == null || offset == null) return const [];
      final start = nth[3] == '-' ? -offset : offset;
      final prefix = s.substring(0, nth.start);
      final css = prefix.isEmpty || RegExp(r'[\s>+~]$').hasMatch(prefix)
          ? '$prefix*'
          : prefix;
      final candidates = _queryAllIncludingSelf(root, css);
      if (step == 1 && start <= 1) return candidates;
      final positions = <dom.Element, int>{};
      return candidates
          .where((node) {
            final parent = node.parent;
            if (parent == null) return false;
            if (!positions.containsKey(node)) {
              var i = 0;
              for (final child in parent.children) {
                positions[child] = ++i;
              }
            }
            final delta = positions[node]! - start;
            if (step == 0) return delta == 0;
            return delta % step == 0 && delta ~/ step >= 0;
          })
          .toList(growable: false);
    }
    // :contains is a Jsoup extension. Its argument is text, so punctuation
    // such as a colon must not be parsed as another CSS pseudo-class.
    final contains = _containsText.firstMatch(s);
    if (contains != null) {
      final css = s.substring(0, contains.start);
      final needle = contains[1]!.toLowerCase();
      return _queryAllIncludingSelf(root, css.isEmpty ? '*' : css)
          .where((node) => node.text.toLowerCase().contains(needle))
          .toList(growable: false);
    }
    // Jsoup treats an unquoted [attr~=pattern] as a regex search.
    // Keep quoted CSS word matches in the standard selector engine.
    final attribute = _attributeRegex.firstMatch(s);
    if (attribute != null) {
      final name = attribute[1]!.toLowerCase();
      final pattern = _compile(attribute[2]!.trim());
      final css = s.substring(0, attribute.start);
      return _queryAllIncludingSelf(root, '$css[$name]')
          .where((node) {
            final value = node.attributes[name];
            return value != null && pattern.hasMatch(value);
          })
          .toList(growable: false);
    }
    final found = root.querySelectorAll(s);
    if (found.isNotEmpty) return found;
    // Also check if `root` itself matches (important when parsing an element
    // fragment like `<a href="/1">Ch1</a>` with `tag.a@href` or `a@href`).
    // Return the original node so its sibling index and identity survive.
    final copy = root.clone(true);
    final wrapper = dom.Element.tag('div')..append(copy);
    return wrapper.querySelector(s) == copy ? [root] : const [];
  }

  static final _textSpace = RegExp(r'[ \t\r\n\f\u00a0]+');
  static final _textBlock = RegExp(
    r'^(?:address|article|aside|blockquote|div|dl|dt|dd|fieldset|figcaption|'
    r'figure|footer|form|h[1-6]|header|hr|li|main|nav|ol|p|pre|section|table|'
    r'td|th|tr|ul)$',
  );

  // Jsoup joins text within each matched element. Separate block boundaries
  // without inserting spaces between adjacent inline runs. The caller still
  // joins separate matches with newlines.
  static String _jsoupText(dom.Element root, {bool own = false}) {
    final out = StringBuffer();
    var space = false;
    void visit(dom.Element element, bool preformatted) {
      for (final node in element.nodes) {
        if (node is dom.Text) {
          final text = preformatted
              ? node.data
              : node.data.replaceAll(_textSpace, ' ');
          if (text.isEmpty) continue;
          final leading = !preformatted && text.startsWith(' ');
          if (leading) space = true;
          if (!preformatted && text == ' ') continue;
          if (space && out.isNotEmpty) out.write(' ');
          space = !preformatted && text.endsWith(' ');
          out.write(
            text.substring(leading ? 1 : 0, text.length - (space ? 1 : 0)),
          );
        } else if (node is dom.Element) {
          final tag = node.localName ?? '';
          if (tag == 'br') space = true;
          if (own || tag == 'script' || tag == 'style') continue;
          final block = _textBlock.hasMatch(tag);
          if (block) space = true;
          visit(node, preformatted || tag == 'pre' || tag == 'textarea');
          if (block) space = true;
        }
      }
    }

    visit(root, root.localName == 'pre' || root.localName == 'textarea');
    return out.toString().trim();
  }

  static final _inlineTag = RegExp(
    r'^(?:a|abbr|b|bdi|bdo|cite|code|del|em|font|i|ins|label|mark|q|ruby|'
    r's|small|span|strong|sub|sup|time|u|var)$',
  );
  static final _indent = RegExp(r'^[ \t\r\n\f]+$');

  // Jsoup serializes indentation between inline siblings as one space.
  // Leaving a newline here would create a paragraph when stripping the tags.
  static void _collapseInlineIndent(dom.Element root) {
    if (root.localName == 'pre' || root.localName == 'textarea') return;
    bool inline(dom.Node n) =>
        n is dom.Element && _inlineTag.hasMatch(n.localName ?? '');
    final nodes = root.nodes;
    for (var i = 0; i < nodes.length; i++) {
      final node = nodes[i];
      if (node is dom.Element) {
        _collapseInlineIndent(node);
      } else if (node is dom.Text &&
          i > 0 &&
          i + 1 < nodes.length &&
          node.data.contains('\n') &&
          _indent.hasMatch(node.data) &&
          inline(nodes[i - 1]) &&
          inline(nodes[i + 1])) {
        node.data = ' ';
      }
    }
  }

  String _extractFromElement(dom.Element el, String extractor) {
    final lower = extractor.toLowerCase();
    switch (lower) {
      case 'text':
        return _jsoupText(el);
      case 'owntext':
        return _jsoupText(el, own: true);
      case 'textnodes':
        return el.nodes
            .whereType<dom.Text>()
            .map((n) => n.data.replaceAll(_textSpace, ' ').trim())
            .where((s) => s.isNotEmpty)
            .join('\n');
      case 'html':
        // The document is cached and subsequent rules may still need scripts.
        if (el.querySelector('script,style') == null) {
          final html = el.innerHtml.trim();
          if (!html.contains('\n')) return html;
        }
        final copy = el.clone(true);
        for (final node in copy.querySelectorAll('script,style')) {
          node.remove();
        }
        _collapseInlineIndent(copy);
        return copy.innerHtml.trim();
      case 'all':
        return el.outerHtml.trim();
      default:
        return (el.attributes[extractor] ?? el.attributes[lower] ?? '').trim();
    }
  }

  // ── Regex post-processing (`##pattern##replacement[###]`) ─────────────────

  // A selector followed by ##{{title}} still needs to select the body.
  // Split operators before inserting title text, which can itself contain ##.
  static bool _hasTitleSuffix(String rule) {
    final index = rule.indexOf('##');
    return index >= 0 && _titleTemplate.hasMatch(rule.substring(index + 2));
  }

  static (String mainRule, _RegexOp? op) _splitRegexSuffix(
    String rule, {
    String? chapterTitle,
    String Function(String)? lookup,
  }) {
    final idx = rule.indexOf('##');
    if (idx < 0) return (rule, null);
    final main = rule.substring(0, idx).trim();
    final rest = rule.substring(idx + 2);
    // Kotlin's split("##") selects first-match mode on a fourth field,
    // including an empty field. Both ##match##replacement## and the common
    // ##match##replacement### form therefore select one match.
    final separator = rest.indexOf('##');
    final end = separator < 0 ? -1 : rest.indexOf('##', separator + 2);
    final replaceFirst = end >= 0 || rest.endsWith('###');
    final body = end >= 0
        ? rest.substring(0, end)
        : replaceFirst
        ? rest.substring(0, rest.length - 3)
        : rest;
    final sep = body.indexOf('##');
    var pattern = sep < 0 ? body : body.substring(0, sep);
    var replacement = sep < 0 ? '' : body.substring(sep + 2);
    if (lookup != null) {
      pattern = _expandGets(pattern, lookup);
      replacement = _expandGets(replacement, lookup);
    }
    if (chapterTitle != null && _titleTemplate.hasMatch(pattern)) {
      // An absent title must not turn a rule such as ^.*{{title}} into ^.*.
      if (chapterTitle.trim().isEmpty) return (main, null);
      final extractor = main.split('@').last.toLowerCase();
      final literal = extractor == 'html' || extractor == 'all'
          ? const HtmlEscape(HtmlEscapeMode.element).convert(chapterTitle)
          : chapterTitle;
      pattern = pattern.replaceAll(_titleTemplate, RegExp.escape(literal));
    }
    return (
      main,
      _RegexOp(
        pattern: pattern,
        replacement: replacement,
        firstOnly: replaceFirst,
        chapterTitle: chapterTitle,
      ),
    );
  }

  static String _applyRegexOp(String input, _RegexOp op) {
    if (op.pattern.isEmpty) return input;
    try {
      final re = _compile(op.pattern, multiLine: true);
      if (op.firstOnly) {
        final m = re.firstMatch(input);
        if (m == null) return '';
        return _expandBackrefs(op, m);
      }
      return input.replaceAllMapped(re, (m) => _expandBackrefs(op, m));
    } catch (_) {
      return input;
    }
  }

  static String _expandBackrefs(_RegexOp op, Match m) {
    // Substitute once so that e.g. "$1" in the title remains literal.
    return op.replacement.replaceAllMapped(_replacementToken, (ref) {
      if (ref.group(1) == null) return op.chapterTitle ?? ref.group(0)!;
      final idx = int.tryParse(ref.group(1) ?? '') ?? 0;
      if (idx <= m.groupCount) {
        return m.group(idx) ?? '';
      }
      return '';
    });
  }

  // ── Top-level combinator splitting (ignores inside quotes/braces) ─────────

  static List<String> _splitTopLevel(String s, String op) {
    final out = <String>[];
    var depthBrace = 0;
    var depthBracket = 0;
    var depthParen = 0;
    var start = 0;
    String? quote;
    for (var i = 0; i <= s.length - op.length; i++) {
      final ch = s[i];
      if (ch == r'\') {
        i++;
        continue;
      }
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if ((depthBracket > 0 || depthBrace > 0 || depthParen > 0) &&
          (ch == '"' || ch == "'")) {
        quote = ch;
        continue;
      }
      if (ch == '{') depthBrace++;
      if (ch == '}' && depthBrace > 0) depthBrace--;
      if (ch == '[') depthBracket++;
      if (ch == ']' && depthBracket > 0) depthBracket--;
      if (ch == '(') depthParen++;
      if (ch == ')' && depthParen > 0) depthParen--;
      if (depthBrace == 0 &&
          depthBracket == 0 &&
          depthParen == 0 &&
          s.substring(i, i + op.length) == op) {
        out.add(s.substring(start, i).trim());
        start = i + op.length;
        i += op.length - 1;
      }
    }
    out.add(s.substring(start).trim());
    return out;
  }

  static List<T> _interleave<T>(List<List<T>> lists) {
    final maxLen = lists.fold<int>(0, (m, l) => l.length > m ? l.length : m);
    final out = <T>[];
    for (var i = 0; i < maxLen; i++) {
      for (final l in lists) {
        if (i < l.length) out.add(l[i]);
      }
    }
    return out;
  }
}

class _InvalidElementIndex extends FormatException {
  const _InvalidElementIndex() : super('选择器的 ! 后应为排除的数字索引，例如 !0:2');
}

class _RegexOp {
  const _RegexOp({
    required this.pattern,
    required this.replacement,
    required this.firstOnly,
    this.chapterTitle,
  });

  final String pattern;
  final String replacement;
  final bool firstOnly;
  final String? chapterTitle;
}
