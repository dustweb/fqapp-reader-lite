import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:html/parser.dart' show parseFragment;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/book_comment.dart';
import '../models/chapter_ideas.dart';
import '../models/comment_image.dart';
import '../models/comment_reply.dart';
import '../models/legado_book_source.dart';
import 'app_log.dart';
import 'backend_transport.dart' show BackendRequestAborted;
import 'chapter_text_formatter.dart';
import 'legado_check_error.dart';
import 'legado_http_client.dart';
import 'legado_js_engine.dart';
import 'legado_rule_engine.dart';
import 'legado_source_store.dart';
import 'legado_text_cleanup.dart';
import 'legado_webview_client.dart' show LegadoBackgroundProbe;
import 'request_gate.dart';

/// Explore channel parsed from `LegadoBookSource.exploreUrl`.
class LegadoExploreChannel {
  const LegadoExploreChannel({required this.title, required this.url});

  final String title;
  final String url;
}

/// Book metadata parsed from Legado search / explore / bookInfo rules.
class LegadoBookItem {
  const LegadoBookItem({
    required this.sourceUrl,
    required this.sourceName,
    required this.bookUrl,
    required this.name,
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.coverUrl = '',
    this.wordCount = '',
    this.tocUrl = '',
    this.ruleVariables = const {},
  });

  final String sourceUrl;
  final String sourceName;
  final String bookUrl;
  final String name;
  final String author;
  final String intro;
  final String kind;
  final String lastChapter;
  final String coverUrl;
  final String wordCount;
  final String tocUrl;

  /// In-memory variables set by list and detail rules, never shelf metadata.
  final Map<String, String> ruleVariables;

  /// Deterministic scoped book ID (`legado:<sourceHash12>:<bookUrlHash16>`)
  /// used to wire Legado books into `ShelfStore`, `LibraryStore`,
  /// `ChapterCacheStore`, and `ReaderPage` without colliding with Fanqie/Shuqi
  /// or WASM plugin books.
  String get scopedBookId {
    final sHash = sha256
        .convert(utf8.encode(sourceUrl.trim()))
        .toString()
        .substring(0, 12);
    final bHash = sha256
        .convert(utf8.encode(bookUrl.trim()))
        .toString()
        .substring(0, 16);
    return 'legado:$sHash:$bHash';
  }

  LegadoBookItem copyWith({
    String? name,
    String? author,
    String? intro,
    String? kind,
    String? lastChapter,
    String? coverUrl,
    String? wordCount,
    String? tocUrl,
    Map<String, String>? ruleVariables,
  }) {
    final copy = LegadoBookItem(
      sourceUrl: sourceUrl,
      sourceName: sourceName,
      bookUrl: bookUrl,
      name: (name != null && name.isNotEmpty) ? name : this.name,
      author: (author != null && author.isNotEmpty) ? author : this.author,
      intro: (intro != null && intro.isNotEmpty) ? intro : this.intro,
      kind: (kind != null && kind.isNotEmpty) ? kind : this.kind,
      lastChapter: (lastChapter != null && lastChapter.isNotEmpty)
          ? lastChapter
          : this.lastChapter,
      coverUrl: (coverUrl != null && coverUrl.isNotEmpty)
          ? coverUrl
          : this.coverUrl,
      wordCount: (wordCount != null && wordCount.isNotEmpty)
          ? wordCount
          : this.wordCount,
      tocUrl: (tocUrl != null && tocUrl.isNotEmpty) ? tocUrl : this.tocUrl,
      ruleVariables: ruleVariables ?? this.ruleVariables,
    );
    // Copies share consumption state; retaining an older copy cannot replay it.
    _directPages[copy] = _directPages[this];
    return copy;
  }
}

/// Merge repeated listings without combining separate source variants.
/// A later row can fill missing metadata but cannot rename the first result.
List<LegadoBookItem> mergeLegadoSearchBooks(Iterable<LegadoBookItem> books) {
  final merged = <(String, String), LegadoBookItem>{};
  for (final book in books) {
    final key = (book.sourceUrl.trim(), book.bookUrl.trim());
    final first = merged[key];
    if (first == null) {
      merged[key] = book;
      continue;
    }
    merged[key] = first.copyWith(
      name: first.name.trim().isEmpty ? book.name : null,
      author: first.author.trim().isEmpty ? book.author : null,
      intro: first.intro.trim().isEmpty ? book.intro : null,
      kind: first.kind.trim().isEmpty ? book.kind : null,
      lastChapter: first.lastChapter.trim().isEmpty ? book.lastChapter : null,
      coverUrl: first.coverUrl.trim().isEmpty ? book.coverUrl : null,
      wordCount: first.wordCount.trim().isEmpty ? book.wordCount : null,
      tocUrl: first.tocUrl.trim().isEmpty ? book.tocUrl : null,
    );
  }
  return merged.values.toList(growable: false);
}

/// Chapter entry parsed from `ruleToc`.
class LegadoChapterItem {
  const LegadoChapterItem({
    required this.index,
    required this.title,
    required this.url,
    this.isVolume = false,
    this.isVip = false,
    this.isPay = false,
    this.nextChapterUrl = '',
    this.wraparoundUrl = '',
    this.sharedUrlOccurrence = 0,
    this.bookVariables = const {},
    this.ruleVariables = const {},
  });

  final int index;
  final String title;
  final String url;
  final bool isVolume;
  final bool isVip;
  final bool isPay;

  /// Keep page defaults separate from the variables of this particular row.
  final Map<String, String> bookVariables;
  final Map<String, String> ruleVariables;

  /// Boundary for rules whose "next page" link points at the next chapter
  /// after the last page. Empty on the final chapter and standalone entries.
  final String nextChapterUrl;

  /// Some sites link the last chapter back to the first readable chapter.
  /// Keep this pagination boundary separate from the actual next chapter.
  final String wraparoundUrl;

  /// Non-zero only when several chapters share the same request URL. Keep
  /// ordinary URL-derived IDs byte-for-byte compatible with existing history.
  final int sharedUrlOccurrence;

  String get chapterId {
    final key = sharedUrlOccurrence == 0
        ? url.trim()
        : jsonEncode([url.trim(), title, sharedUrlOccurrence]);
    return sha256.convert(utf8.encode(key)).toString().substring(0, 20);
  }
}

typedef _TocRow = ({
  String title,
  String url,
  bool isVolume,
  bool isVip,
  bool isPay,
  Map<String, String> variables,
});

Map<String, String> _snapshot(Map<String, String> vars) =>
    vars.isEmpty ? const {} : Map.unmodifiable(vars);

/// A broad chapter selector can also match links in the page's action bar.
/// Fragments are valid chapter identities, so require evidence from the
/// selected HTML link and its destination on this particular page.
class _TocControls {
  _TocControls(String pageUrl, this.body) : _page = pageUrl.split('#').first;

  final String _page;
  final String body;
  late final _isHtml = body.trimLeft().startsWith('<');
  late final _landmarks = parseFragment(body)
      .querySelectorAll(
        'header[id], footer[id], nav[id], [role="navigation"][id], '
        '[role="banner"][id], [role="contentinfo"][id], div#header, div#footer',
      )
      .map((node) => '#${node.id}')
      .toSet();

  static final _noOp = RegExp(
    r'^javascript:\s*(?:void\(0\))?;?\s*$',
    caseSensitive: false,
  );

  bool matches(Object element, String url) {
    if (!_isHtml || element is! String || !element.trimLeft().startsWith('<')) {
      return false;
    }
    final samePage = url.startsWith('$_page#');
    if (!samePage && !_noOp.hasMatch(url)) return false;
    final target = samePage ? url.substring(_page.length) : url;
    final button = !samePage || target == '#';
    if (!button && !_landmarks.contains(target)) return false;
    return parseFragment(element).querySelectorAll('a[href]').any((link) {
      final href = link.attributes['href']!.trim();
      return (href == target || href == url) &&
          (!button || link.attributes.containsKey('onclick'));
    });
  }
}

/// Preserve rule order for both page-by-page links and lists of page links.
/// Do not return a partial directory or chapter as a successful result.
class _PageQueue {
  _PageQueue(String initial, this.label, {this.boundary = ''}) {
    _pending.add(initial);
    _seen.add(initial);
  }

  final String label;
  final String boundary;
  final _pending = <String>[];
  final _seen = <String>{};
  final _accepted = <String>{};
  int _position = 0;

  bool get hasNext => _position < _pending.length;
  bool get firstPage => _position == 1;
  String get stage => '$label第 $_position 页';
  int get page => _position;
  // A first page that enumerates all remaining pages is a flat list. Its
  // children often contain unrelated navigation links.
  bool _explicitPages = false;
  bool get discoverNext => !_explicitPages;

  String take() => _pending[_position++];

  void addAll(Iterable<String> urls) {
    // Only the initial response can enumerate the whole set. In a linked
    // sequence Legado follows the first next URL on every subsequent page.
    for (final url in firstPage ? urls : urls.take(1)) {
      if (url.isEmpty || url == boundary || !_seen.add(url)) continue;
      if (_pending.length >= LegadoBookService.maxPaginationPages) {
        throw StateError(
          '$label超过 ${LegadoBookService.maxPaginationPages} 页，'
          '未能完整加载，请检查书源分页规则',
        );
      }
      _pending.add(url);
    }
    if (firstPage && _pending.length > 2) _explicitPages = true;
  }

  bool accept(LegadoHttpResponse response) {
    // Preserve the original request options for sources with multiple POSTs
    // to one endpoint. A redirect alias must not duplicate an earlier page.
    if (!response.redirected) return _accepted.add(_pending[_position - 1]);
    _seen.add(response.url);
    // An explicit list may contain both a short link and its final target.
    // Remove only the exact remaining target. Another POST to the same path
    // with different options still represents a distinct page.
    final duplicate = _pending.indexOf(response.url, _position);
    if (duplicate >= 0) _pending.removeAt(duplicate);
    return response.url != boundary && _accepted.add(response.url);
  }
}

/// Decoded chapter content returned by `ruleContent` (including pagination).
class LegadoChapterContent {
  const LegadoChapterContent({
    required this.title,
    required this.paragraphs,
    required this.rawText,
  });

  final String title;
  final List<String> paragraphs;
  final String rawText;
}

final _directPages = Expando<_DirectPage>();

// A short-lived handoff, not a URL cache. It follows the book across services
// and copyWith, and releases the document on first use or invalidation.
class _DirectPage {
  _DirectPage({
    required LegadoBookSource source,
    required this.store,
    required this.sessionVersion,
    required this.response,
    required this.tocOnly,
  }) : sourceJson = jsonEncode(source.toJson()) {
    _expiry = Timer(const Duration(minutes: 1), discard);
  }

  final LegadoSourceStore store;
  final int sessionVersion;
  final String sourceJson;
  final bool tocOnly;
  final DateTime createdAt = DateTime.now();
  LegadoHttpResponse? response;
  Timer? _expiry;

  void discard() {
    _expiry?.cancel();
    _expiry = null;
    response = null;
  }

  LegadoHttpResponse? take(
    LegadoBookSource source,
    LegadoSourceStore currentStore, {
    required bool forToc,
    required String expectedUrl,
    required String bookUrl,
  }) {
    final saved = response;
    discard();
    if (!identical(store, currentStore) ||
        sessionVersion != currentStore.sessionVersion(source.sourceKey) ||
        sourceJson != jsonEncode(source.toJson()) ||
        DateTime.now().difference(createdAt) >= const Duration(minutes: 1) ||
        (tocOnly && !forToc) ||
        (forToc && expectedUrl != bookUrl && expectedUrl != saved?.url)) {
      return null;
    }
    return saved;
  }
}

/// Full-chain Legado book source execution service:
/// explore, search, book info, paginated TOC, paginated chapter content,
/// and real end-to-end invalid-source validation.
class LegadoBookService {
  LegadoBookService({
    http.Client? client,
    LegadoSourceStore? store,
    this.tocCacheDirectoryProvider,
  }) : _store = store ?? LegadoSourceStore.instance,
       _http = LegadoHttpClient(client: client, store: store) {
    _js = LegadoJsEngine(httpClient: _http, store: store);
    _rules = LegadoRuleEngine(jsEngine: _js);
  }

  static final LegadoBookService instance = LegadoBookService();

  // Detail scripts can install variables shared by all books on this source.
  // Stateless sources keep the downloader's normal per-book parallelism.
  static final _sessions = Expando<RequestGate>();

  static RequestGate? sessionGate(LegadoBookSource source) {
    if (!source.needsBookInitialization) return null;
    final live =
        LegadoSourceStore.instance.findByUrl(source.sourceId) ?? source;
    return _sessions[live] ??= RequestGate(maxConcurrent: 1);
  }

  /// Hold the source through the entire dependent operation, including the
  /// directory request that consumes variables set on the details page.
  static Future<T> withSession<T>(
    LegadoBookSource source,
    Future<T> Function() action,
  ) async {
    final request = LegadoHttpCancellation.current;
    final gate = sessionGate(source);
    if (gate == null) {
      request?.check();
      return action();
    }
    try {
      return await gate.run(
        source.sourceId,
        share: false,
        request: request,
        send: () {
          // A grant and cancellation can arrive in the same event-loop turn.
          request?.check();
          return action();
        },
      );
    } on BackendRequestAborted {
      request?.check();
      rethrow;
    }
  }

  static const int maxPaginationPages = 100;

  // Catalogues of 7000+ chapters cost seconds of JS parsing per fetch; keep a
  // few recent directories in memory so re-opening a book from Shelf/History
  // is immediate. Keyed by lastChapter so a refreshed book bypasses the cache.
  static const _tocCacheTtl = Duration(minutes: 5);
  static const _tocCacheMaxEntries = 6;
  static const _tocDiskCacheTtl = Duration(hours: 2);
  static const _tocDiskCacheVersion = 3;
  static const _tocDiskCacheMaxFiles = 12;
  final Map<String, ({List<LegadoChapterItem> chapters, DateTime cachedAt})>
  _tocCache = {};
  Future<Directory?>? _tocCacheDirFuture;
  // Detail scripts share a source-level JS session. A directory remains useful
  // offline, but cannot by itself authorize reuse of another book's session.
  final _initializedBooks =
      <String, ({String url, Map<String, String> variables})>{};

  Map<String, String> _bookVariables(
    LegadoBookSource source,
    LegadoBookItem book,
  ) {
    final state = _initializedBooks[source.sourceKey];
    return state?.url == book.bookUrl ? state!.variables : book.ruleVariables;
  }

  // Persist only the search inputs. Resolve the current source's request
  // (including any dynamic headers and form fields) again on a cold start.
  static const _directPost = 'legado-search://post?';
  _DirectPage _directPage(
    LegadoBookSource source,
    LegadoHttpResponse response, {
    required int sessionVersion,
    bool tocOnly = false,
  }) => _DirectPage(
    source: source,
    store: _store,
    sessionVersion: sessionVersion,
    response: response,
    tocOnly: tocOnly,
  );

  LegadoHttpResponse? _takeDirectPage(
    LegadoBookSource source,
    LegadoBookItem book, {
    bool forToc = false,
  }) => _directPages[book]?.take(
    source,
    _store,
    forToc: forToc,
    expectedUrl: book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl,
    bookUrl: book.bookUrl,
  );

  final Future<Directory?> Function()? tocCacheDirectoryProvider;
  final LegadoSourceStore _store;
  final LegadoHttpClient _http;
  late final LegadoJsEngine _js;
  late final LegadoRuleEngine _rules;

  LegadoRuleEngine get ruleEngine => _rules;
  LegadoJsEngine get jsEngine => _js;

  void close() {
    _tocCache.clear();
    _initializedBooks.clear();
    _tocCacheDirFuture = null;
    _http.close();
  }

  Future<String> _tocCacheKey(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    // TOC rules can read book metadata even when several books use one URL.
    // Include all extraction/pagination rules as well as the shared JS context.
    final variable = await _store.getSourceVariable(source.sourceKey);
    final bookVariables = _bookVariables(source, book);
    final inputs = [
      source.sourceKey,
      book.scopedBookId,
      book.name,
      book.author,
      book.tocUrl.isNotEmpty ? book.tocUrl : book.bookUrl,
      book.lastChapter,
      source.ruleToc?.toJson(),
      if (variable.isNotEmpty) variable,
      if (bookVariables.isNotEmpty) bookVariables,
      source.jsLib,
      source.header,
      if (source.loginCheckJs.isNotEmpty) source.loginCheckJs,
    ];
    return sha256.convert(utf8.encode(jsonEncode(inputs))).toString();
  }

  void _rememberToc(String cacheKey, List<LegadoChapterItem> chapters) {
    _tocCache.remove(cacheKey);
    _tocCache[cacheKey] = (
      chapters: List<LegadoChapterItem>.unmodifiable(chapters),
      cachedAt: DateTime.now(),
    );
    while (_tocCache.length > _tocCacheMaxEntries) {
      _tocCache.remove(_tocCache.keys.first);
    }
  }

  /// Memory/disk hit without any network request. Used by Shelf/History to
  /// open a cached directory straight into the reader.
  Future<List<LegadoChapterItem>?> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    if (source.ruleToc?.chapterList.trim().isNotEmpty != true) return null;
    return _readCachedToc(await _tocCacheKey(source, book));
  }

  Future<List<LegadoChapterItem>?> _readCachedToc(String cacheKey) async {
    final cached = _tocCache[cacheKey];
    if (cached != null &&
        DateTime.now().difference(cached.cachedAt) < _tocCacheTtl) {
      return cached.chapters;
    }
    final disk = await _readDiskToc(cacheKey);
    if (disk != null) {
      _rememberToc(cacheKey, disk);
      return List<LegadoChapterItem>.unmodifiable(disk);
    }
    return null;
  }

  Future<Directory?> _resolveTocCacheDirectory() {
    return _tocCacheDirFuture ??= () async {
      try {
        final base =
            await (tocCacheDirectoryProvider?.call() ??
                getApplicationSupportDirectory());
        if (base == null) return null;
        final dir = Directory(p.join(base.path, 'legado_toc_cache'));
        if (!await dir.exists()) await dir.create(recursive: true);
        return dir;
      } catch (_) {
        return null;
      }
    }();
  }

  Future<List<LegadoChapterItem>?> _readDiskToc(String cacheKey) async {
    try {
      final dir = await _resolveTocCacheDirectory();
      if (dir == null) return null;
      final file = File(p.join(dir.path, '$cacheKey.json'));
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      if (decoded['v'] != _tocDiskCacheVersion || decoded['key'] != cacheKey) {
        return null;
      }
      final savedAt = decoded['savedAt'];
      if (savedAt is! int ||
          DateTime.now().millisecondsSinceEpoch - savedAt >
              _tocDiskCacheTtl.inMilliseconds) {
        return null;
      }
      final rows = decoded['chapters'];
      if (rows is! List || rows.isEmpty) return null;
      final out = <_TocRow>[];
      for (final row in rows) {
        if (row is! List || row.length < 5) return null;
        final title = row[0];
        final url = row[1];
        if (title is! String || url is! String || url.isEmpty) return null;
        out.add((
          title: title,
          url: url,
          isVolume: row[2] == true,
          isVip: row[3] == true,
          isPay: row[4] == true,
          variables: const <String, String>{},
        ));
      }
      return out.isEmpty ? null : _orderedChapters(out);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeDiskToc(
    String cacheKey,
    List<LegadoChapterItem> chapters,
  ) async {
    if (chapters.isEmpty) return;
    try {
      final dir = await _resolveTocCacheDirectory();
      if (dir == null) return;
      final file = File(p.join(dir.path, '$cacheKey.json'));
      // A disk hit must never return chapter URLs without their runtime
      // variables. Re-evaluate these catalogues after a cold start instead.
      if (chapters.any(
        (c) => c.ruleVariables.isNotEmpty || c.bookVariables.isNotEmpty,
      )) {
        if (await file.exists()) await file.delete();
        return;
      }
      final payload = jsonEncode({
        'v': _tocDiskCacheVersion,
        'key': cacheKey,
        'savedAt': DateTime.now().millisecondsSinceEpoch,
        'chapters': [
          for (final c in chapters)
            [c.title, c.url, c.isVolume, c.isVip, c.isPay],
        ],
      });
      final tmp = File(
        p.join(
          dir.path,
          '$cacheKey.${DateTime.now().microsecondsSinceEpoch}.tmp',
        ),
      );
      await tmp.writeAsString(payload, flush: false);
      await tmp.rename(file.path);
      await _pruneDiskTocCache(dir);
    } catch (_) {
      // Disk cache is an optimization; never fail a directory load for it.
    }
  }

  Future<void> _pruneDiskTocCache(Directory dir) async {
    try {
      final entries = <({File file, DateTime modified})>[];
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith('.json')) {
          entries.add((file: entity, modified: await entity.lastModified()));
        }
      }
      if (entries.length <= _tocDiskCacheMaxFiles) return;
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      for (final old in entries.take(entries.length - _tocDiskCacheMaxFiles)) {
        await old.file.delete();
      }
    } catch (_) {}
  }

  /// Parse `source.exploreUrl` supporting plain `Name::URL` lines, JSON array
  /// `[{"title":"...","url":"..."}]`, and dynamic `@js:` / `<js>` scripts.
  Future<List<LegadoExploreChannel>> parseExploreChannels(
    LegadoBookSource source,
  ) async {
    var raw = source.exploreUrl.trim();
    if (raw.isEmpty) return const [];

    final prefix = raw.length >= 4 ? raw.substring(0, 4).toLowerCase() : '';
    if (prefix == '@js:' || prefix == '<js>') {
      final ctx = LegadoJsContext(
        source: source,
        baseUrl: source.bookSourceUrl,
      );
      final jsCode = prefix == '@js:'
          ? raw.substring(4)
          : raw.replaceAll(RegExp(r'^<js>|</js>$', caseSensitive: false), '');
      final evaluated = await _js.eval(jsCode, ctx);
      raw = evaluated is Map || evaluated is List
          ? jsonEncode(evaluated)
          : evaluated?.toString().trim() ?? '';
    }
    if (raw.isEmpty) return const [];

    final out = <LegadoExploreChannel>[];
    if (raw.startsWith('[') && raw.endsWith(']')) {
      Object? list;
      try {
        list = jsonDecode(raw);
      } on FormatException {
        // Legacy lists may end with a comma. Skip quoted spans entirely so
        // URL options, templates and titles retain their original punctuation.
        final normalized = raw.replaceAllMapped(
          RegExp(r'"(?:[^"\\]|\\.)*"|,\s*(?=[}\]])'),
          (m) => m[0]!.startsWith(',') ? '' : m[0]!,
        );
        try {
          list = jsonDecode(normalized);
        } on FormatException {
          throw const FormatException('发现频道列表 JSON 格式错误');
        }
      }
      if (list is! List) return const [];
      for (final item in list.whereType<Map>()) {
        final title = (item['title'] ?? '').toString().trim();
        final url = (item['url'] ?? '').toString().trim();
        if (title.isNotEmpty && url.isNotEmpty) {
          out.add(LegadoExploreChannel(title: title, url: url));
        }
      }
      return out;
    }

    for (final line in raw.split(RegExp(r'[\r\n]+|&&'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final sep = trimmed.indexOf('::');
      if (sep <= 0) continue;
      final title = trimmed.substring(0, sep).trim();
      final url = trimmed.substring(sep + 2).trim();
      if (title.isNotEmpty && url.isNotEmpty) {
        out.add(LegadoExploreChannel(title: title, url: url));
      }
    }
    return out;
  }

  Future<LegadoRequestSpec> _prepareRequestSpec(
    String rawTemplate,
    LegadoJsContext ctx,
  ) async {
    if (rawTemplate.startsWith(_directPost)) {
      final params = Uri.parse(rawTemplate).queryParameters;
      if (!params.containsKey('key') || ctx.source.searchUrl.trim().isEmpty) {
        throw StateError('无法恢复书籍搜索请求，请重新搜索');
      }
      ctx.baseUrl = ctx.source.bookSourceUrl;
      ctx.key = params['key']!;
      ctx.page = int.tryParse(params['page'] ?? '') ?? 1;
      rawTemplate = ctx.source.searchUrl;
    }
    final srcHeaders = await _js.resolveSourceHeaders(ctx);
    var template = rawTemplate.trim();
    // Keep quoted URL options (including webJs/bodyJs) outside the template
    // interpreter. Script segments can reference the previous segment via
    // result, and a following literal can substitute it with @result.
    final (path, _) = LegadoHttpClient.splitUrlAndOptions(
      template,
      page: ctx.page,
    );
    final scripts = RegExp(
      r'<js>([\s\S]*?)</js>|@js:([\s\S]*)',
      caseSensitive: false,
    ).allMatches(path);
    if (scripts.isNotEmpty) {
      var current = path;
      var cursor = 0;
      void literal(String text) {
        if (text.trim().isNotEmpty) {
          current = text.trim().replaceAll('@result', current);
        }
      }

      for (final m in scripts) {
        literal(path.substring(cursor, m.start));
        ctx.result = current;
        final value = await _js.eval(m[1] ?? m[2] ?? '', ctx);
        current = value?.toString().trim() ?? '';
        cursor = m.end;
      }
      literal(path.substring(cursor));
      template = current + template.substring(path.length);
    }
    if (template.contains('{{') && template.contains('}}')) {
      // Keep key and page placeholders for the request builder. It knows
      // the target charset and whether a JSON page value is numeric.
      final matches = RegExp(
        r'\{\{(@get:\{[^}]*\}|[\s\S]*?)\}\}',
      ).allMatches(template).toList();
      final sb = StringBuffer();
      var last = 0;
      for (final m in matches) {
        sb.write(template.substring(last, m.start));
        final inner = (m.group(1) ?? '').trim();
        if (inner == 'key' || inner == 'page' || inner == 'baseUrl') {
          sb.write(m.group(0));
        } else if (inner.startsWith('@get:')) {
          final k = inner
              .substring(5)
              .trim()
              .replaceAll('{', '')
              .replaceAll('}', '');
          sb.write(ctx.getVariable(k));
        } else if (inner.startsWith('@@')) {
          final v = await _rules.evalString(
            inner.substring(2),
            content: ctx.content,
            ctx: ctx,
          );
          sb.write(v);
        } else {
          final v = await _js.eval(inner, ctx);
          sb.write(v?.toString() ?? '');
        }
        last = m.end;
      }
      sb.write(template.substring(last));
      template = sb.toString();
    }

    final spec = LegadoHttpClient.buildRequestSpec(
      template,
      baseUrl: ctx.baseUrl,
      key: ctx.key,
      page: ctx.page,
      variables: ctx.variables,
      sourceHeaders: srcHeaders,
    );
    return _js.applyUrlScript(spec, ctx);
  }

  void _checkSession(LegadoBookSource source, int version) {
    LegadoHttpCancellation.current?.check();
    LegadoBackgroundProbe.current?.check();
    if (version != _store.sessionVersion(source.sourceKey)) {
      throw StateError('书源「${source.bookSourceName}」登录状态已清除，请重新请求');
    }
  }

  Future<LegadoHttpResponse> _fetchPage(
    LegadoRequestSpec spec,
    LegadoJsContext ctx,
    String stage,
  ) async {
    final checkLogin = ctx.source.loginCheckJs.trim().isNotEmpty;
    final version = _store.sessionVersion(ctx.source.sourceKey);
    final raw = await _http.send(
      spec,
      source: ctx.source,
      bookStage: stage,
      deferStatusCheck: checkLogin,
    );
    // Body and login scripts start a new execution context. Do not hand a
    // response from before a session clear to a new script.
    _checkSession(ctx.source, version);
    ctx.baseUrl = raw.url;
    ctx.content = raw.body;
    final LegadoHttpResponse checked;
    try {
      final transformed = await _js.applyBodyScript(spec, raw, ctx);
      ctx.content = transformed.body;
      checked = await _js.checkLogin(transformed, ctx, stage);
    } catch (error) {
      // A login script can recover an HTTP failure. A script that cannot
      // parse that error page is not evidence of a broken extraction rule.
      LegadoHttpCancellation.current?.check();
      LegadoBackgroundProbe.current?.check();
      if (checkLogin &&
          classifyLegadoCheckError(error) == LegadoCheckIssue.rule) {
        LegadoHttpClient.checkStatus(raw, stage, webView: spec.useWebView);
      }
      rethrow;
    }
    if (checkLogin) {
      LegadoHttpClient.checkStatus(checked, stage, webView: spec.useWebView);
    }
    LegadoBackgroundProbe.current?.check();
    ctx.baseUrl = checked.url;
    ctx.content = checked.body;
    return checked;
  }

  /// Search books on a single Legado [source].
  Future<List<LegadoBookItem>> search(
    LegadoBookSource source,
    String keyword, {
    int page = 1,
  }) async {
    final rule = source.ruleSearch;
    if (!source.supportsSearch) {
      throw StateError('书源「${source.bookSourceName}」未配置搜索规则');
    }
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: source.bookSourceUrl,
      key: keyword,
      page: page,
    );
    final spec = await _prepareRequestSpec(source.searchUrl, ctx);
    final sessionVersion = _store.sessionVersion(source.sourceKey);
    final resp = await _fetchPage(spec, ctx, '搜索');
    final directUrl = spec.method == 'POST' && !resp.redirected
        ? '$_directPost${Uri(queryParameters: {'key': keyword, 'page': '$page'}).query}'
        : resp.url;

    Future<List<LegadoBookItem>> detailBooks({bool fallback = false}) {
      return _searchDetail(
        source,
        resp,
        directUrl,
        ctx.variables,
        sessionVersion,
        fallbackKeyword: fallback ? keyword : null,
      );
    }

    final pattern = source.bookUrlPattern.trim();
    var matchesDetail = false;
    var hasDetailPattern = false;
    if (pattern.isNotEmpty) {
      try {
        // Kotlin String.matches checks the entire address. A matching prefix
        // of a search URL (before ?searchid=...) is not a detail page.
        final matcher = RegExp('^(?:$pattern)\$');
        hasDetailPattern = true;
        // Keep existing path-only patterns, including query and fragment.
        final relative = pattern.startsWith('/') || pattern.startsWith('^/');
        final target = relative
            ? resp.url.replaceFirst(RegExp(r'^https?://[^/?#]+'), '')
            : resp.url;
        matchesDetail = matcher.hasMatch(target);
      } on FormatException {
        // An invalid optional pattern must not break normal list searches.
      }
    }
    if (rule == null || rule.bookList.trim().isEmpty) {
      return detailBooks();
    }
    if (matchesDetail) {
      final detail = await detailBooks();
      if (detail.isNotEmpty) return detail;
    }
    return _bookRows(
      rule,
      ctx,
      resp,
      sessionVersion,
      directUrl: directUrl,
      onEmpty: hasDetailPattern
          ? null
          : () => detailBooks(fallback: !resp.redirected),
    );
  }

  Future<List<LegadoBookItem>> _bookRows(
    LegadoSearchRule rule,
    LegadoJsContext page,
    LegadoHttpResponse response,
    int sessionVersion, {
    String? directUrl,
    Future<List<LegadoBookItem>> Function()? onEmpty,
  }) async {
    // BookList deduplicates before reversing, so the first matching edition
    // stays authoritative even on channels presented in reverse order.
    final list = rule.bookList.trim();
    final reverse = list.startsWith('-') && !list.startsWith('--');
    final selector = reverse ? list.substring(1).trim() : list;
    final elements = await _rules.evalElements(
      selector.replaceFirst(RegExp(r'^\+'), '').trimLeft(),
      content: page.content,
      ctx: page,
    );
    // Legado's BookList falls back on an empty selector, even without a
    // redirect. Rows with missing names still belong to a list page.
    if (elements.isEmpty && onEmpty != null) return onEmpty();
    final items = <LegadoBookItem>[];
    _DirectPage? directPage;
    for (final el in elements) {
      final row = page.row();
      Future<String> field(String rule, {bool isUrl = false}) =>
          _rules.evalString(rule, content: el, ctx: row, isUrl: isUrl);
      final name = await field(rule.name);
      if (name.isEmpty) continue;
      row.book['name'] = name;
      final author = await field(rule.author);
      row.book['author'] = author;
      // The URL may depend on variables stored by the other metadata rules.
      final kind = await _readKind(rule.kind, el, row);
      final words = await field(rule.wordCount);
      final latest = await field(rule.lastChapter);
      final intro = cleanLegadoIntro(await field(rule.intro));
      final cover = await field(rule.coverUrl, isUrl: true);
      final url = await field(rule.bookUrl, isUrl: true);
      final samePage = url.isEmpty || url == response.url;
      final book = LegadoBookItem(
        sourceUrl: page.source.sourceId,
        sourceName: page.source.bookSourceName,
        bookUrl: samePage ? (directUrl ?? response.url) : url,
        name: name,
        author: author,
        intro: intro,
        kind: kind,
        lastChapter: latest,
        coverUrl: cover,
        wordCount: words,
        ruleVariables: _snapshot(row.variables),
      );
      if (samePage) {
        _directPages[book] = directPage ??= _directPage(
          page.source,
          response,
          sessionVersion: sessionVersion,
        );
      }
      items.add(book);
    }
    final books = mergeLegadoSearchBooks(items);
    return reverse ? books.reversed.toList(growable: false) : books;
  }

  // BookList and BookInfo both ask for the list of tags, even when the
  // selector points directly to a JSON array or returns an array from JS.
  Future<String> _readKind(
    String rule,
    Object content,
    LegadoJsContext ctx,
  ) async {
    if (rule.trim().isEmpty) return '';
    try {
      final tags = await _rules.evalStringList(
        rule,
        content: content,
        ctx: ctx,
      );
      return tags.join(',');
    } on Exception catch (error) {
      ctx.logs.add('[kind] $error');
      return '';
    }
  }

  /// A search may have already delivered the detail document. Reuse it, so a
  /// second network request cannot change the result or repeat a POST.
  Future<List<LegadoBookItem>> _searchDetail(
    LegadoBookSource source,
    LegadoHttpResponse response,
    String bookUrl,
    Map<String, String> variables,
    int sessionVersion, {
    String? fallbackKeyword,
  }) => withSession(source, () async {
    // The response may predate a session clear while waiting for this slot.
    _checkSession(source, sessionVersion);
    final rule = source.ruleBookInfo;
    if (rule == null || rule.name.trim().isEmpty) {
      return const <LegadoBookItem>[];
    }
    final book = LegadoBookItem(
      sourceUrl: source.sourceId,
      sourceName: source.bookSourceName,
      bookUrl: bookUrl,
      name: '',
      ruleVariables: _snapshot(variables),
    );
    final speculative = fallbackKeyword != null;
    final ctx = _detailContext(source, book, speculative: speculative);
    final LegadoBookItem item;
    try {
      item = await _parseBookInfo(source, book, rule, ctx, response);
    } catch (error) {
      _checkSession(source, sessionVersion);
      // An ordinary empty search page need not satisfy the detail schema.
      // Explicit detail routes, network failures and challenges stay visible.
      if (speculative &&
          classifyLegadoCheckError(error) == LegadoCheckIssue.rule) {
        return const [];
      }
      rethrow;
    }
    LegadoHttpCancellation.current?.check();
    LegadoBackgroundProbe.current?.check();
    if (item.name.isEmpty) return const <LegadoBookItem>[];
    // Broad selectors such as h1 also match search headings and error pages.
    // A speculative result needs a title match or independent book metadata.
    if (fallbackKeyword != null &&
        item.name != fallbackKeyword.trim() &&
        item.author.isEmpty &&
        item.lastChapter.isEmpty &&
        item.wordCount.isEmpty &&
        (item.tocUrl.isEmpty || item.tocUrl == bookUrl)) {
      return const <LegadoBookItem>[];
    }
    if (ctx.pendingSourceVariable case final variable?) {
      _checkSession(source, sessionVersion);
      await _store.setSourceVariable(source.sourceKey, variable);
    }
    _rememberInitialization(source, item);
    _directPages[item] = _directPage(
      source,
      response,
      sessionVersion: sessionVersion,
    );
    return [item];
  });

  /// Fetch books from a single explore channel URL.
  Future<List<LegadoBookItem>> explore(
    LegadoBookSource source,
    String channelUrl, {
    int page = 1,
  }) async {
    // Both rule types use the same fields. Empty explore fields inherit
    // the search defaults, including a missing list selector.
    final rule = LegadoSearchRule.fromJson({
      ...?source.ruleSearch?.toJson(),
      ...?source.ruleExplore?.toJson(),
    });
    if (rule.bookList.trim().isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置发现解析规则');
    }
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: source.bookSourceUrl,
      page: page,
    );
    final spec = await _prepareRequestSpec(channelUrl, ctx);
    final sessionVersion = _store.sessionVersion(source.sourceKey);
    final resp = await _fetchPage(spec, ctx, '发现');
    return _bookRows(rule, ctx, resp, sessionVersion);
  }

  /// Fetch and enrich book details (`ruleBookInfo`), including optional `tocUrl`.
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) => bookInfoWithOptions(source, book);

  /// A caller restoring existing metadata can suppress source-driven renames.
  Future<LegadoBookItem> bookInfoWithOptions(
    LegadoBookSource source,
    LegadoBookItem book, {
    bool canReName = true,
  }) async {
    final rule = source.ruleBookInfo;
    if (rule == null) return book;
    final ctx = _detailContext(source, book);
    final direct =
        _directPages[book] != null || book.bookUrl.startsWith(_directPost);
    var resp = _takeDirectPage(source, book);
    final sessionVersion = _store.sessionVersion(source.sourceKey);
    if (resp == null) {
      final spec = await _prepareRequestSpec(book.bookUrl, ctx);
      resp = await _fetchPage(spec, ctx, '详情');
    }
    final info = await _parseBookInfo(
      source,
      book,
      rule,
      ctx,
      resp,
      canReName: canReName,
    );
    _rememberInitialization(source, info);
    final tocUrl = info.tocUrl.isEmpty ? info.bookUrl : info.tocUrl;
    if (direct && (tocUrl == info.bookUrl || tocUrl == resp.url)) {
      _directPages[info] = _directPage(
        source,
        resp,
        sessionVersion: sessionVersion,
        tocOnly: true,
      );
    }
    return info;
  }

  LegadoJsContext _detailContext(
    LegadoBookSource source,
    LegadoBookItem book, {
    bool speculative = false,
  }) {
    if (!speculative && source.needsBookInitialization) {
      _initializedBooks.remove(source.sourceKey);
    }
    return LegadoJsContext(
      source: source,
      baseUrl: book.bookUrl,
      deferSourceVariable: speculative,
      variables: Map.of(book.ruleVariables),
      book: {
        'name': book.name,
        'author': book.author,
        'bookUrl': book.bookUrl,
        'tocUrl': book.tocUrl,
      },
    );
  }

  Future<LegadoBookItem> _parseBookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoBookInfoRule rule,
    LegadoJsContext ctx,
    LegadoHttpResponse resp, {
    bool canReName = true,
  }) async {
    ctx.baseUrl = resp.url;
    ctx.content = resp.body;
    final directPost = book.bookUrl.startsWith(_directPost);
    if (directPost) ctx.book['bookUrl'] = resp.url;

    dynamic body = resp.body;
    if (rule.init.trim().isNotEmpty) {
      final inited = await _rules.evalString(
        rule.init,
        content: body,
        ctx: ctx,
      );
      if (inited.isNotEmpty) body = inited;
    }

    Future<String> safeEval(String r, {bool isUrl = false}) async {
      if (r.trim().isEmpty) return '';
      try {
        return await _rules.evalString(
          r,
          content: body,
          ctx: ctx,
          isUrl: isUrl,
        );
      } catch (_) {
        return '';
      }
    }

    Future<String> resolveToc() async {
      final url = await safeEval(rule.tocUrl, isUrl: true);
      if (directPost && (url.isEmpty || url == resp.url)) return book.bookUrl;
      return url;
    }

    final rename = canReName && rule.canReName.trim().isNotEmpty;
    final name = await safeEval(rule.name);
    if (name.isNotEmpty && (rename || book.name.isEmpty)) {
      ctx.book['name'] = name;
    }
    final author = await safeEval(rule.author);
    if (author.isNotEmpty && (rename || book.author.isEmpty)) {
      ctx.book['author'] = author;
    }
    return book.copyWith(
      name: rename || book.name.isEmpty ? name : book.name,
      author: rename || book.author.isEmpty ? author : book.author,
      intro: cleanLegadoIntro(await safeEval(rule.intro)),
      kind: await _readKind(rule.kind, body, ctx),
      lastChapter: await safeEval(rule.lastChapter),
      coverUrl: await safeEval(rule.coverUrl, isUrl: true),
      wordCount: await safeEval(rule.wordCount),
      tocUrl: await resolveToc(),
      ruleVariables: _snapshot(ctx.variables),
    );
  }

  void _rememberInitialization(LegadoBookSource source, LegadoBookItem info) {
    if (!source.needsBookInitialization) return;
    _initializedBooks[source.sourceKey] = (
      url: info.bookUrl,
      variables: info.ruleVariables,
    );
  }

  /// Fetch full chapter directory (`ruleToc`), following `nextTocUrl`
  /// pagination with cycle and max-page protection.
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final cached = await cachedToc(source, book);
    if (cached != null) {
      _directPages[book]?.discard();
      return cached;
    }
    return _loadAndCacheToc(source, book);
  }

  /// Explicit refresh always contacts the source and replaces both cache tiers
  /// only after a non-empty directory has been obtained.
  Future<List<LegadoChapterItem>> refreshToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    _directPages[book]?.discard();
    return _loadAndCacheToc(source, book);
  }

  Future<List<LegadoChapterItem>> _loadAndCacheToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final cacheKey = await _tocCacheKey(source, book);
    final chapters = await probeToc(source, book);
    LegadoBackgroundProbe.current?.check();
    if (chapters.any((chapter) => !chapter.isVolume)) {
      _rememberToc(cacheKey, chapters);
      await _writeDiskToc(cacheKey, chapters);
    }
    return chapters;
  }

  // Assign indices and deterministic IDs only after merging all pages.
  // Use the same pass on disk restore to retain next-chapter boundaries.
  static List<LegadoChapterItem> _orderedChapters(
    List<_TocRow> ordered, {
    Map<String, String> bookVariables = const {},
  }) {
    final seen = <String>{};
    final shared = <String>{};
    for (final row in ordered) {
      if (!row.isVolume && !seen.add(row.url)) shared.add(row.url);
    }
    final occurrences = <(String, String), int>{};
    final first = ordered.indexWhere((row) => !row.isVolume);
    var next = 0;
    return List.generate(ordered.length, (index) {
      final row = ordered[index];
      if (next <= index) next = index + 1;
      while (next < ordered.length && ordered[next].isVolume) {
        next++;
      }
      return LegadoChapterItem(
        index: index,
        title: row.title,
        url: row.url,
        isVolume: row.isVolume,
        isVip: row.isVip,
        isPay: row.isPay,
        bookVariables: bookVariables,
        ruleVariables: row.variables,
        nextChapterUrl: next < ordered.length ? ordered[next].url : '',
        wraparoundUrl:
            next == ordered.length &&
                first >= 0 &&
                index > first &&
                !row.isVolume
            ? ordered[first].url
            : '',
        sharedUrlOccurrence: shared.contains(row.url)
            ? occurrences.update(
                (row.url, row.title),
                (n) => n + 1,
                ifAbsent: () => 1,
              )
            : 0,
      );
    }, growable: false);
  }

  static bool _enabledFlag(String value) {
    final text = value.trim().toLowerCase();
    return !const {'', 'false', 'no', 'not', '0', '0.0', 'null'}.contains(text);
  }

  bool _enabledInStore(LegadoBookSource source) =>
      _store.findByUrl(source.sourceId)?.enabled == true;

  void _checkStillEnabled(LegadoBookSource source, bool wasEnabled) {
    // Validation also runs on disabled and not-yet-installed sources.
    if (wasEnabled && !_enabledInStore(source)) {
      throw StateError('书源「${source.bookSourceName}」已禁用或移除');
    }
  }

  /// Validate or debug a live directory without reading or replacing the
  /// user's cached catalogue.
  Future<List<LegadoChapterItem>> probeToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final rule = source.ruleToc;
    if (rule == null || rule.chapterList.trim().isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置目录规则');
    }

    final startUrl = book.tocUrl.isNotEmpty ? book.tocUrl : book.bookUrl;
    final rawList = rule.chapterList.trim();
    final reverse = rawList.startsWith('-') && !rawList.startsWith('--');
    final listRule = (reverse ? rawList.substring(1).trim() : rawList)
        .replaceFirst(RegExp(r'^\+'), '');
    final rows = <_TocRow>[];
    final hasChapterUrl = rule.chapterUrl.trim().isNotEmpty;
    final pages = _PageQueue(startUrl, '目录');
    final wasEnabled = _enabledInStore(source);
    final defaults = _bookVariables(source, book);
    final variables = Map.of(defaults);
    final preUpdate = rule.preUpdateJs.trim();
    // Older app rules used result to transform each fetched page. A regular
    // preUpdateJs prepares variables before the first directory request.
    final transformResponse = RegExp(r'\bresult\b').hasMatch(preUpdate);

    while (pages.hasNext) {
      final currentUrl = pages.take();

      final ctx = LegadoJsContext(
        source: source,
        baseUrl: currentUrl,
        page: pages.page,
        variables: variables,
        book: {
          'name': book.name,
          'author': book.author,
          'bookUrl': book.bookUrl,
          'tocUrl': startUrl,
        },
      );
      if (pages.firstPage && preUpdate.isNotEmpty && !transformResponse) {
        await _js.eval(preUpdate, ctx);
      }
      final directPost = currentUrl.startsWith(_directPost);
      final saved = pages.firstPage
          ? _takeDirectPage(source, book, forToc: true)
          : null;
      final LegadoHttpResponse resp;
      if (saved == null) {
        final spec = await _prepareRequestSpec(currentUrl, ctx);
        _checkStillEnabled(source, wasEnabled);
        resp = await _fetchPage(spec, ctx, pages.stage);
      } else {
        resp = saved;
        ctx.baseUrl = resp.url;
        ctx.content = resp.body;
      }
      if (directPost) {
        ctx.page = pages.page;
        ctx.book['bookUrl'] = resp.url;
        ctx.book['tocUrl'] = resp.url;
      }
      if (!pages.accept(resp)) continue;

      dynamic body = resp.body;
      if (transformResponse) {
        ctx.result = body;
        final updated = await _js.eval(preUpdate, ctx);
        if (updated != null && updated.toString().isNotEmpty) {
          body = updated is List || updated is Map
              ? jsonEncode(updated)
              : updated.toString();
        }
      }

      final fallbackUrl = directPost ? currentUrl : resp.url;
      final elements = await _rules.evalElements(
        listRule,
        content: body,
        ctx: ctx,
      );
      if (pages.discoverNext && rule.nextTocUrl.trim().isNotEmpty) {
        final nextUrls = await _rules.evalStringList(
          rule.nextTocUrl,
          content: body,
          ctx: ctx,
          isUrl: true,
        );
        // BookChapterList removes the current page before choosing the first
        // continuation. A pager may include the selected page as a link.
        pages.addAll(nextUrls.where((url) => url != resp.url));
      }
      final controls = _TocControls(resp.url, body);
      for (final el in elements) {
        final row = ctx.row(isChapter: true);
        final title = await _rules.evalString(
          rule.chapterName,
          content: el,
          ctx: row,
        );
        if (title.isEmpty) continue;
        row.chapter['title'] = title;
        final url = await _rules.evalString(
          rule.chapterUrl,
          content: el,
          ctx: row,
          isUrl: true,
        );
        row.chapter['url'] = url;
        final volume =
            rule.isVolume.isNotEmpty &&
            _enabledFlag(
              await _rules.evalString(rule.isVolume, content: el, ctx: row),
            );
        row.chapter['isVolume'] = volume;
        if (!volume &&
            hasChapterUrl &&
            (url.isEmpty || controls.matches(el, url))) {
          continue;
        }
        final vip =
            rule.isVip.isNotEmpty &&
            _enabledFlag(
              await _rules.evalString(rule.isVip, content: el, ctx: row),
            );
        row.chapter['isVip'] = vip;
        final paid =
            rule.isPay.isNotEmpty &&
            _enabledFlag(
              await _rules.evalString(rule.isPay, content: el, ctx: row),
            );
        rows.add((
          title: title,
          url: volume
              ? 'volume://${rows.length}'
              : (url.isEmpty ? fallbackUrl : url),
          isVolume: volume,
          isVip: vip,
          isPay: paid,
          variables: _snapshot(row.variables),
        ));
      }
    }

    // Legado keeps the last occurrence in reading order. A list of recent
    // updates often precedes the complete catalogue, even across pages.
    // A volume or an index-based chapter has no unique chapter URL.
    final seen = <String>{};
    final unique = [
      for (final row in reverse ? rows : rows.reversed)
        if (row.isVolume || !hasChapterUrl || seen.add(row.url)) row,
    ];
    final ordered = unique.reversed.toList(growable: false);
    final tocVariables = _snapshot({
      for (final entry in variables.entries)
        if (defaults[entry.key] != entry.value) entry.key: entry.value,
    });
    if (rule.formatJs.trim().isEmpty || ordered.isEmpty) {
      return _orderedChapters(ordered, bookVariables: tocVariables);
    }
    final titles = await _js.formatChapterTitles(rule.formatJs, [
      for (var i = 0; i < ordered.length; i++)
        {
          'index': i,
          'title': ordered[i].title,
          'url': ordered[i].url,
          'isVolume': ordered[i].isVolume,
          'isVip': ordered[i].isVip,
          'isPay': ordered[i].isPay,
        },
    ]);
    return _orderedChapters([
      for (var i = 0; i < ordered.length; i++)
        (
          title: titles[i],
          url: ordered[i].url,
          isVolume: ordered[i].isVolume,
          isVip: ordered[i].isVip,
          isPay: ordered[i].isPay,
          variables: ordered[i].variables,
        ),
    ], bookVariables: tocVariables);
  }

  /// Fetch chapter text (`ruleContent`), following `nextContentUrl` pagination
  /// and applying `replaceRegex` cleanup into clean reader paragraphs.
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async {
    if (chapter.isVolume) {
      return LegadoChapterContent(
        title: chapter.title,
        paragraphs: [chapter.title],
        rawText: chapter.title,
      );
    }
    final rule = source.ruleContent;
    if (rule == null || rule.content.trim().isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置正文规则');
    }

    // Offline text is served by the chapter cache before reaching here. For
    // an online miss, never execute a script with stale source state.
    final wasEnabled = _enabledInStore(source);
    final requiresSetup = source.needsBookInitialization;
    bool contextChanged() =>
        requiresSetup &&
        _initializedBooks[source.sourceKey]?.url != book.bookUrl;
    if (contextChanged()) await bookInfo(source, book);

    final nextChapter = chapter.nextChapterUrl.isEmpty
        ? chapter.wraparoundUrl
        : chapter.nextChapterUrl;
    final pages = _PageQueue(
      chapter.url,
      '正文',
      boundary: LegadoHttpClient.resolveUrl(chapter.url, nextChapter),
    );
    final parts = <String>[];
    var resolvedTitle = chapter.title;
    final variables = Map.of(chapter.ruleVariables);
    final bookVariables = {
      ..._bookVariables(source, book),
      ...chapter.bookVariables,
    };
    LegadoJsContext? firstContext;

    while (pages.hasNext) {
      final nextUrl = pages.take();
      final ctx = LegadoJsContext(
        source: source,
        baseUrl: nextUrl,
        page: pages.page,
        variables: variables,
        bookVariables: bookVariables,
        book: {
          'name': book.name,
          'author': book.author,
          'bookUrl': book.bookUrl,
          'tocUrl': book.tocUrl,
        },
        chapter: {
          'title': chapter.title,
          'url': chapter.url,
          'index': chapter.index,
          'isVolume': chapter.isVolume,
          'isVip': chapter.isVip,
          'isPay': chapter.isPay,
          'nextChapterUrl': nextChapter,
        },
      );
      var spec = await _prepareRequestSpec(nextUrl, ctx);
      if (spec.useWebView ||
          rule.webJs.trim().isNotEmpty ||
          rule.sourceRegex.trim().isNotEmpty) {
        // Explicit URL options take precedence over content-rule defaults.
        spec = spec.copyWith(
          useWebView: true,
          webJs: spec.webJs.isEmpty ? rule.webJs.trim() : spec.webJs,
          sourceRegex: spec.sourceRegex.isEmpty
              ? rule.sourceRegex.trim()
              : spec.sourceRegex,
        );
      }
      _checkStillEnabled(source, wasEnabled);
      final resp = await _fetchPage(spec, ctx, pages.stage);
      if (!pages.accept(resp)) continue;
      if (pages.firstPage) {
        // BookContent uses a separate AnalyzeRule on the original first page
        // for subContent, replaceRegex and title. Page-local setContent must
        // not replace its document, but chapter and book variables are shared.
        firstContext = LegadoJsContext(
          source: source,
          baseUrl: resp.url,
          content: resp.body,
          variables: variables,
          bookVariables: bookVariables,
          book: ctx.book,
          chapter: ctx.chapter,
        )..sourceHeaders = ctx.sourceHeaders;
      }

      var chunk = await _rules.evalString(
        rule.content,
        content: resp.body,
        ctx: ctx,
      );
      chunk = chunk.length < 64 * 1024
          ? _htmlToPlainText(chunk)
          : await compute(_htmlToPlainText, chunk);
      if (chunk.isNotEmpty) parts.add(chunk);

      if (pages.discoverNext && rule.nextContentUrl.trim().isNotEmpty) {
        final nextList = await _rules.evalStringList(
          rule.nextContentUrl,
          content: resp.body,
          ctx: ctx,
          isUrl: true,
        );
        pages.addAll(nextList);
      }
    }

    if (contextChanged()) throw StateError('书源已切换书籍，请重新加载章节');
    if (firstContext == null) throw StateError('正文地址已跳转到下一章，未找到当前章节');
    if (source.bookSourceType == 0 && rule.subContent.trim().isNotEmpty) {
      // Online text sources append this field verbatim, including URL-like
      // text. It is not a second network request or a pagination link.
      final extra = await _rules.evalString(
        rule.subContent,
        content: firstContext.content,
        ctx: firstContext,
      );
      if (extra.isNotEmpty) parts.add(extra);
    }
    var fullText = parts.join('\n');
    final replacement = rule.replaceRegex.trim();
    if (replacement.isNotEmpty && fullText.isNotEmpty) {
      fullText = fullText.split('\n').map((line) => line.trim()).join('\n');
      // Preserve legacy sources with one replacement per line. A multiline
      // script or expression must be passed to the interpreter intact.
      final lines = const LineSplitter()
          .convert(replacement)
          .where((line) => line.trim().isNotEmpty);
      final rules = lines.every((line) => line.trimLeft().startsWith('##'))
          ? lines
          : [replacement];
      for (final replace in rules) {
        fullText = await _rules.evalString(
          replace,
          content: fullText,
          ctx: firstContext,
          ruleContent: firstContext.content,
        );
      }
    }
    if (rule.title.trim().isNotEmpty) {
      final version = _store.sessionVersion(source.sourceKey);
      try {
        final title = await _rules.evalString(
          rule.title,
          content: firstContext.content,
          ctx: firstContext,
        );
        if (title.isNotEmpty) resolvedTitle = title;
      } catch (error) {
        // BookContent treats a title override as optional. A bad title rule
        // must not discard chapter text that was already read successfully.
        _checkSession(source, version);
        if (classifyLegadoCheckError(error) != LegadoCheckIssue.rule) rethrow;
        AppLog.w('legado', '正文标题规则出错，保留目录标题（${error.runtimeType}）');
      }
    }
    if (contextChanged()) throw StateError('书源已切换书籍，请重新加载章节');

    final paragraphs = cleanLegadoParagraphs(fullText);

    return LegadoChapterContent(
      title: resolvedTitle,
      paragraphs: paragraphs,
      rawText: paragraphs.join('\n\n'),
    );
  }

  /// Evaluate a `ruleComment` script with the reader's usual Legado globals.
  Future<String> _evalCommentRule(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem? chapter,
    String rule, {
    String content = '',
    String key = '',
    int page = 1,
    String commentId = '',
  }) async {
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: chapter?.url ?? book.bookUrl,
      book: {'name': book.name, 'author': book.author, 'bookUrl': book.bookUrl},
      chapter: chapter == null
          ? null
          : {
              'title': chapter.title,
              'url': chapter.url,
              'index': chapter.index,
            },
      key: key,
      page: page,
      commentId: commentId,
    );
    return _rules.evalString(rule, content: content, ctx: ctx);
  }

  /// Paragraph comment counts for a text chapter (bubble badges).
  ///
  /// The source returns bubbles keyed by the first 8 hex chars of the
  /// paragraph's MD5 (the 七猫 convention) or by paragraph ordinal. Buckets are
  /// matched against the same paragraph split the reader uses, so the text
  /// hash is computed here and [ParagraphIdeas.paraIndex] is the body ordinal
  /// the layout looks up.
  Future<ChapterIdeas> chapterIdeas(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
    String rawText,
  ) async {
    final rule = source.ruleComment;
    if (rule == null) return ChapterIdeas.empty;
    // A chapter discussion can be opened without a badge-count rule.
    const chapterOnly = ChapterIdeas(
      hasUncountedChapterComments: true,
      chapterEndParaIndex: legadoChapterEndParaIndex,
      paragraphs: [ParagraphIdeas(paraIndex: legadoChapterEndParaIndex)],
    );
    final fallback = rule.chapterComments.trim().isNotEmpty
        ? chapterOnly
        : ChapterIdeas.empty;
    if (!rule.hasIdeas) return fallback;
    dynamic decoded;
    try {
      final raw = await _evalCommentRule(
        source,
        book,
        chapter,
        rule.ideas,
        content: rawText,
      );
      if (raw.trim().isEmpty) return fallback;
      decoded = jsonDecode(raw);
    } catch (_) {
      return fallback;
    }
    if (decoded is! Map) return fallback;

    final counts = <String, int>{};
    final bubbles = decoded['bubbles'] ?? decoded['paragraphs'];
    if (bubbles is List) {
      for (final item in bubbles) {
        if (item is! Map) continue;
        final key = (item['key'] ?? item['p'] ?? item['id'] ?? '')
            .toString()
            .toLowerCase();
        final count = _legadoInt(item['count'] ?? item['c'] ?? item['n']);
        if (key.isNotEmpty && count > 0) counts[key] = count;
      }
    } else if (bubbles is Map) {
      for (final entry in bubbles.entries) {
        final key = entry.key.toString().toLowerCase();
        final value = entry.value;
        final count = value is Map
            ? _legadoInt(value['count'] ?? value['c'] ?? value['n'])
            : _legadoInt(value);
        if (key.isNotEmpty && count > 0) counts[key] = count;
      }
    }

    final texts = _legadoParagraphTexts(rawText, chapter.title);
    final paragraphs = <ParagraphIdeas>[];
    for (var i = 0; i < texts.length; i++) {
      final count = counts[_legadoParagraphKey(texts[i])];
      if (count != null && count > 0) {
        paragraphs.add(ParagraphIdeas(paraIndex: i, count: count));
      }
    }
    final rawChapterCount = decoded['chapterCount'] ?? decoded['chapter_count'];
    final chapterCount = _legadoInt(rawChapterCount);
    if (chapterCount > 0) {
      paragraphs.add(
        ParagraphIdeas(
          paraIndex: legadoChapterEndParaIndex,
          count: chapterCount,
        ),
      );
    }
    if (paragraphs.isEmpty && fallback.isEmpty) return ChapterIdeas.empty;
    return ChapterIdeas(
      itemVersion: (decoded['version'] ?? '').toString(),
      hasUncountedChapterComments:
          rawChapterCount == null && fallback.isNotEmpty,
      paragraphs: paragraphs.isEmpty
          ? fallback.paragraphs
          : List.unmodifiable(paragraphs),
      chapterEndParaIndex: legadoChapterEndParaIndex,
    );
  }

  /// One paragraph's comments (or the chapter-end bucket when [paraIndex] is
  /// [legadoChapterEndParaIndex]).
  Future<BookCommentPage> paragraphComments(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
    String rawText,
    int paraIndex,
    String? cursor,
  ) async {
    final rule = source.ruleComment;
    if (rule == null) return const BookCommentPage();
    final isChapter = paraIndex == legadoChapterEndParaIndex;
    final script = isChapter ? rule.chapterComments : rule.comments;
    if (script.trim().isEmpty) return const BookCommentPage();
    var key = '';
    if (!isChapter) {
      final texts = _legadoParagraphTexts(rawText, chapter.title);
      if (paraIndex < 0 || paraIndex >= texts.length) {
        return const BookCommentPage();
      }
      key = _legadoParagraphKey(texts[paraIndex]);
    }
    final page = _legadoCommentPageNumber(cursor);
    final raw = await _evalCommentRule(
      source,
      book,
      chapter,
      script,
      content: rawText,
      key: key,
      page: page,
    );
    return _parseLegadoCommentPage(raw, page);
  }

  /// One comment's replies for a paragraph, from an optional
  /// `ruleComment.replies` script. [cursor] is the opaque next-page cursor
  /// returned by the client's previous page (a decimal page number here).
  Future<CommentReplyPage> paragraphReplies(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
    String rawText,
    int paraIndex,
    String commentId,
    String? cursor,
  ) async {
    final rule = source.ruleComment;
    if (rule == null || !rule.hasReplies || commentId.isEmpty) {
      return CommentReplyPage.empty;
    }
    // Chapter-end comments (paraIndex == legadoChapterEndParaIndex) have no
    // body paragraph key; pass an empty key so the source can route replies to
    // its chapter-comment endpoint.
    var key = '';
    if (paraIndex != legadoChapterEndParaIndex) {
      final texts = _legadoParagraphTexts(rawText, chapter.title);
      if (paraIndex < 0 || paraIndex >= texts.length) {
        return CommentReplyPage.empty;
      }
      key = _legadoParagraphKey(texts[paraIndex]);
    }
    final page = _legadoCommentPageNumber(cursor);
    final raw = await _evalCommentRule(
      source,
      book,
      chapter,
      rule.replies,
      content: rawText,
      key: key,
      page: page,
      commentId: commentId,
    );
    return _parseLegadoReplyPage(raw, page);
  }

  /// Book reviews from an optional `ruleComment.reviews` script.
  Future<BookCommentPage> bookReviews(
    LegadoBookSource source,
    LegadoBookItem book, {
    String? cursor,
  }) async {
    final rule = source.ruleComment;
    if (rule == null || !rule.hasReviews) return const BookCommentPage();
    final page = _legadoCommentPageNumber(cursor);
    final raw = await _evalCommentRule(
      source,
      book,
      null,
      rule.reviews,
      page: page,
    );
    return _parseLegadoCommentPage(raw, page);
  }

  /// Real end-to-end source validation: Search/Explore → Detail → TOC → Content.
  Future<LegadoSourceCheckResult> validateSource(
    LegadoBookSource source, {
    String defaultKeyword = '我的',
  }) async {
    final sw = Stopwatch()..start();
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      List<LegadoBookItem> books = const [];
      if (source.supportsSearch) {
        books = await search(source, source.checkKeyword(defaultKeyword));
      } else if (source.supportsExplore) {
        final channels = await parseExploreChannels(source);
        if (channels.isNotEmpty) {
          books = await explore(source, channels.first.url);
        }
      } else {
        return LegadoSourceCheckResult(
          sourceUrl: source.sourceId,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '规则校验',
          message: '未配置搜索或发现规则',
          checkedAtMs: now,
        );
      }

      if (books.isEmpty) {
        return LegadoSourceCheckResult(
          sourceUrl: source.sourceId,
          ok: false,
          searchHitCount: source.supportsSearch ? 0 : null,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '搜索/发现',
          message: '返回 0 条书籍结果',
          checkedAtMs: now,
        );
      }

      final detail = await bookInfo(source, books.first);
      final chapters = await probeToc(source, detail);
      final firstReadable = chapters.where((c) => !c.isVolume).firstOrNull;
      if (firstReadable == null) {
        return LegadoSourceCheckResult(
          sourceUrl: source.sourceId,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '目录解析',
          message: '未解析到章节目录',
          checkedAtMs: now,
        );
      }

      final chContent = await content(source, detail, firstReadable);
      if (chContent.paragraphs.isEmpty) {
        return LegadoSourceCheckResult(
          sourceUrl: source.sourceId,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '正文解析',
          message: '首章正文为空',
          checkedAtMs: now,
        );
      }

      sw.stop();
      return LegadoSourceCheckResult(
        sourceUrl: source.sourceId,
        ok: true,
        elapsedMs: sw.elapsedMilliseconds,
        stage: '全链通过',
        message:
            '搜索 ${books.length} 本 · 目录 ${chapters.length} 章 · 正文 ${chContent.paragraphs.length} 段',
        checkedAtMs: now,
      );
    } catch (e) {
      sw.stop();
      return LegadoSourceCheckResult(
        sourceUrl: source.sourceId,
        ok: false,
        elapsedMs: sw.elapsedMilliseconds,
        stage: '链路异常',
        issue: classifyLegadoCheckError(e),
        message: legadoCheckErrorMessage(e),
        checkedAtMs: now,
      );
    }
  }

  static String _htmlToPlainText(String raw) {
    final text = raw
        .replaceAll(
          RegExp(
            r'<(script|style)\b[^>]*>[\s\S]*?</\1\s*>',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .replaceAll(
          RegExp(
            r'</?(?:div|p|br|hr|h[1-6]|article|dd|dl)(?=[\s/>])[^>]*>',
            caseSensitive: false,
          ),
          '\n',
        )
        .replaceAll(RegExp(r'</?[a-zA-Z][\w:-]*(?=[\s/>])[^<>]*>'), '');
    // Decode entities once after stripping markup. Keep literal comparison
    // signs in source text from being interpreted as tags during decoding.
    final decoded = text.contains('&')
        ? parseFragment(text.replaceAll('<', '&lt;')).text ?? ''
        : text;
    // Adjacent end/start tags and pretty-printed markup still mark a single
    // paragraph boundary for whole-chapter replacement rules.
    return decoded
        .replaceAll('\u00a0', ' ')
        .replaceAll('\u3000', ' ')
        .replaceAll(RegExp(r'\n[ \t\r\n]*'), '\n')
        .trim();
  }
}

/// Pseudo paragraph index used for chapter-end comments in text-indexed ideas.
///
/// Larger than any real paragraph ordinal so it never collides with an inline
/// bubble, and it stays last in ascending order for the "本章评论" entry.
const int legadoChapterEndParaIndex = 1000000;

String _legadoParagraphKey(String text) =>
    md5.convert(utf8.encode(text)).toString().substring(0, 8);

List<String> _legadoParagraphTexts(String rawText, String chapterTitle) {
  final content = ChapterContent.fromPlainText(
    rawText,
  ).withoutLeadingTitle(chapterTitle);
  return [
    for (final block in content.blocks)
      if (block is ChapterParagraph) block.text,
  ];
}

int _legadoInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}

int _legadoCommentPageNumber(String? cursor) {
  final page = int.tryParse((cursor ?? '').trim()) ?? 1;
  return page > 0 ? page : 1;
}

// Legado page numbers start at one. Never repeat a page when a rule only
// specifies hasMore without providing a next page number.
int _legadoNextPage(Map decoded, int page) {
  if (decoded['hasMore'] != true) return 0;
  final next = _legadoInt(decoded['next'] ?? decoded['nextOffset']);
  if (next == 0) return page + 1;
  if (next <= page) throw const FormatException('评论页码未递增');
  return next;
}

BookCommentPage _parseLegadoCommentPage(String raw, int page) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map) throw const FormatException('评论页格式错误');
  final list = decoded['comments'] ?? decoded['list'] ?? decoded['data'];
  final comments = <BookComment>[];
  if (list is! List) throw const FormatException('评论列表格式错误');
  for (final item in list) {
    if (item is! Map) continue;
    final text = (item['text'] ?? item['content'] ?? '').toString().trim();
    if (text.isEmpty) continue;
    comments.add(
      BookComment(
        id: (item['id'] ?? item['comment_id'] ?? '').toString(),
        text: text,
        userName: (item['user'] ?? item['userName'] ?? item['nickname'] ?? '书友')
            .toString(),
        userAvatar: parseCommentAvatarUrl(
          item['avatar'] ?? item['userAvatar'] ?? item['user_avatar'],
        ),
        userId: (item['userId'] ?? item['user_id'] ?? '').toString(),
        diggCount: _legadoInt(
          item['likes'] ?? item['diggCount'] ?? item['like_count'],
        ),
        replyCount: _legadoInt(
          item['replies'] ?? item['replyCount'] ?? item['reply_count'],
        ),
        dateSuffixText:
            (item['time'] ?? item['date'] ?? item['comment_time'] ?? '')
                .toString(),
        score: _legadoInt(item['score'] ?? item['eval_rating']),
      ),
    );
  }
  final total = _legadoInt(
    decoded['total'] ?? decoded['totalCount'] ?? decoded['count'],
  );
  final next = _legadoNextPage(decoded, page);
  return BookCommentPage(
    comments: List.unmodifiable(comments),
    // A page length is not the total. Let the consumer retain a known count.
    totalCount: total,
    hasMore: decoded['hasMore'] == true,
    nextOffset: next,
  );
}

CommentReplyPage _parseLegadoReplyPage(String raw, int page) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map) throw const FormatException('评论页格式错误');
  final list =
      decoded['replies'] ??
      decoded['comments'] ??
      decoded['list'] ??
      decoded['data'];
  final replies = <CommentReply>[];
  if (list is! List) throw const FormatException('评论列表格式错误');
  for (final item in list) {
    if (item is! Map) continue;
    final text = (item['text'] ?? item['content'] ?? '').toString().trim();
    if (text.isEmpty) continue;
    final timeRaw = (item['time'] ?? item['createdAt'] ?? '').toString().trim();
    final replyTo = (item['replyTo'] ?? item['replyToUserName'] ?? '')
        .toString()
        .trim();
    final replyToId = (item['replyToId'] ?? item['replyToReplyId'] ?? '')
        .toString()
        .trim();
    replies.add(
      CommentReply(
        id: (item['id'] ?? item['comment_id'] ?? '').toString(),
        text: text,
        userName: (item['user'] ?? item['userName'] ?? item['nickname'] ?? '书友')
            .toString(),
        userId: (item['userId'] ?? item['user_id'] ?? '').toString(),
        userAvatar: parseCommentAvatarUrl(
          item['avatar'] ?? item['userAvatar'] ?? item['user_avatar'],
        ),
        diggCount: _legadoInt(
          item['likes'] ?? item['like_count'] ?? item['diggCount'],
        ),
        createdAt: timeRaw.isEmpty ? null : DateTime.tryParse(timeRaw),
        replyToUserName: replyTo,
        replyToReplyId: replyToId,
        replyToUserId: (item['replyToUserId'] ?? '').toString(),
        hasReplyTarget: replyTo.isNotEmpty || replyToId.isNotEmpty,
      ),
    );
  }
  final total = _legadoInt(
    decoded['total'] ?? decoded['totalCount'] ?? decoded['count'],
  );
  final next = _legadoNextPage(decoded, page);
  final hasMore = decoded['hasMore'] == true;
  return CommentReplyPage(
    replies: List.unmodifiable(replies),
    totalCount: total > 0 ? total : replies.length,
    hasMore: hasMore,
    cursor: hasMore && next > 0 ? '$next' : '',
  );
}
