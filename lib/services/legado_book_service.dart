import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/book_comment.dart';
import '../models/chapter_ideas.dart';
import '../models/comment_image.dart';
import '../models/comment_reply.dart';
import '../models/legado_book_source.dart';
import 'chapter_text_formatter.dart';
import 'legado_http_client.dart';
import 'legado_js_engine.dart';
import 'legado_rule_engine.dart';
import 'legado_source_store.dart';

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
  }) => LegadoBookItem(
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
  );
}

/// Chapter entry parsed from `ruleToc`.
class LegadoChapterItem {
  const LegadoChapterItem({
    required this.index,
    required this.title,
    required this.url,
    this.isVolume = false,
    this.isVip = false,
  });

  final int index;
  final String title;
  final String url;
  final bool isVolume;
  final bool isVip;

  String get chapterId =>
      sha256.convert(utf8.encode(url.trim())).toString().substring(0, 20);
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

  static const int maxPaginationPages = 20;

  // Catalogues of 7000+ chapters cost seconds of JS parsing per fetch; keep a
  // few recent directories in memory so re-opening a book from Shelf/History
  // is immediate. Keyed by lastChapter so a refreshed book bypasses the cache.
  static const _tocCacheTtl = Duration(minutes: 5);
  static const _tocCacheMaxEntries = 6;
  static const _tocDiskCacheTtl = Duration(hours: 2);
  static const _tocDiskCacheVersion = 1;
  static const _tocDiskCacheMaxFiles = 12;
  final Map<String, ({List<LegadoChapterItem> chapters, DateTime cachedAt})>
  _tocCache = {};
  Future<Directory?>? _tocCacheDirFuture;
  // Detail scripts share a source-level JS session. A directory remains useful
  // offline, but cannot by itself authorize reuse of another book's session.
  final _initializedBookUrls = <String, String>{};

  final Future<Directory?> Function()? tocCacheDirectoryProvider;
  final LegadoSourceStore _store;
  final LegadoHttpClient _http;
  late final LegadoJsEngine _js;
  late final LegadoRuleEngine _rules;

  LegadoRuleEngine get ruleEngine => _rules;
  LegadoJsEngine get jsEngine => _js;

  void close() {
    _tocCache.clear();
    _initializedBookUrls.clear();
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
    final inputs = [
      source.sourceKey,
      book.scopedBookId,
      book.name,
      book.author,
      book.tocUrl.isNotEmpty ? book.tocUrl : book.bookUrl,
      book.lastChapter,
      source.ruleToc?.toJson(),
      if (variable.isNotEmpty) variable,
      source.jsLib,
      source.header,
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
      final out = <LegadoChapterItem>[];
      for (final row in rows) {
        if (row is! List || row.length < 2) return null;
        final title = row[0];
        final url = row[1];
        if (title is! String || url is! String || url.isEmpty) return null;
        out.add(LegadoChapterItem(index: out.length, title: title, url: url));
      }
      return out.isEmpty ? null : out;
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
      final payload = jsonEncode({
        'v': _tocDiskCacheVersion,
        'key': cacheKey,
        'savedAt': DateTime.now().millisecondsSinceEpoch,
        'chapters': [
          for (final c in chapters) [c.title, c.url],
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

    if (raw.startsWith('@js:') || raw.startsWith('<js>')) {
      final ctx = LegadoJsContext(
        source: source,
        baseUrl: source.bookSourceUrl,
      );
      final jsCode = raw.startsWith('@js:')
          ? raw.substring(4)
          : raw.replaceAll(RegExp(r'^<js>|</js>$', caseSensitive: false), '');
      final evaluated = await _js.eval(jsCode, ctx);
      raw = evaluated?.toString().trim() ?? '';
    }
    if (raw.isEmpty) return const [];

    final out = <LegadoExploreChannel>[];
    if (raw.startsWith('[')) {
      try {
        final list = jsonDecode(raw);
        if (list is List) {
          for (final item in list) {
            if (item is Map) {
              final title = (item['title'] ?? '').toString().trim();
              final url = (item['url'] ?? '').toString().trim();
              if (title.isNotEmpty && url.isNotEmpty) {
                out.add(LegadoExploreChannel(title: title, url: url));
              }
            }
          }
          return out;
        }
      } catch (_) {}
    }

    for (final line in raw.split(RegExp(r'[\r\n&&]+'))) {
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
    String rawTemplate, {
    required LegadoBookSource source,
    required LegadoJsContext ctx,
    String key = '',
    int page = 1,
  }) async {
    var template = rawTemplate.trim();
    if (template.startsWith('@js:')) {
      final res = await _js.eval(template.substring(4), ctx);
      template = res?.toString().trim() ?? '';
    } else if (RegExp(
      r'<js>[\s\S]*?</js>',
      caseSensitive: false,
    ).hasMatch(template)) {
      // Support `<js>...</js>/search/?keyword={{key}}` prefix blocks
      // (used by community sources such as hetushu for startBrowserAwait).
      final matches = RegExp(
        r'<js>([\s\S]*?)</js>',
        caseSensitive: false,
      ).allMatches(template).toList();
      final sb = StringBuffer();
      var cursor = 0;
      for (final m in matches) {
        sb.write(template.substring(cursor, m.start));
        final jsBody = (m.group(1) ?? '').trim();
        if (jsBody.isNotEmpty) {
          final res = await _js.eval(jsBody, ctx);
          final trailing = template.substring(m.end).trim();
          if (res != null &&
              res.toString().trim().isNotEmpty &&
              trailing.isEmpty) {
            sb.write(res.toString().trim());
          }
        }
        cursor = m.end;
      }
      sb.write(template.substring(cursor));
      template = sb.toString().trim();
    } else if (template.contains('{{') && template.contains('}}')) {
      // Evaluate JS expressions inside `{{...}}` while preserving `{{key}}` /
      // `{{page}}` so URL charset encoding works properly.
      final matches = RegExp(
        r'\{\{([\s\S]*?)\}\}',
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
          sb.write(ctx.variables[k] ?? '');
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

    final srcHeaders = LegadoHttpClient.parseHeaderString(source.header);
    return LegadoHttpClient.buildRequestSpec(
      template,
      baseUrl: ctx.baseUrl,
      key: key,
      page: page,
      variables: ctx.variables,
      sourceHeaders: srcHeaders,
    );
  }

  /// Search books on a single Legado [source].
  Future<List<LegadoBookItem>> search(
    LegadoBookSource source,
    String keyword, {
    int page = 1,
  }) async {
    final rule = source.ruleSearch;
    if (!source.supportsSearch || rule == null) {
      throw StateError('书源「${source.bookSourceName}」未配置搜索规则');
    }
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: source.bookSourceUrl,
      key: keyword,
      page: page,
    );
    final spec = await _prepareRequestSpec(
      source.searchUrl,
      source: source,
      ctx: ctx,
      key: keyword,
      page: page,
    );
    final resp = await _http.send(spec, source: source);
    ctx.baseUrl = resp.url;
    ctx.content = resp.body;

    final elements = await _rules.evalElements(
      rule.bookList,
      content: resp.body,
      ctx: ctx,
    );
    final items = <LegadoBookItem>[];
    for (final el in elements) {
      final name = await _rules.evalString(rule.name, content: el, ctx: ctx);
      final bookUrl = await _rules.evalString(
        rule.bookUrl,
        content: el,
        ctx: ctx,
        isUrl: true,
      );
      if (name.isEmpty || bookUrl.isEmpty) continue;
      items.add(
        LegadoBookItem(
          sourceUrl: source.bookSourceUrl,
          sourceName: source.bookSourceName,
          bookUrl: bookUrl,
          name: name,
          author: await _rules.evalString(rule.author, content: el, ctx: ctx),
          intro: await _rules.evalString(rule.intro, content: el, ctx: ctx),
          kind: await _rules.evalString(rule.kind, content: el, ctx: ctx),
          lastChapter: await _rules.evalString(
            rule.lastChapter,
            content: el,
            ctx: ctx,
          ),
          coverUrl: await _rules.evalString(
            rule.coverUrl,
            content: el,
            ctx: ctx,
            isUrl: true,
          ),
          wordCount: await _rules.evalString(
            rule.wordCount,
            content: el,
            ctx: ctx,
          ),
        ),
      );
    }
    return items;
  }

  /// Fetch books from a single explore channel URL.
  Future<List<LegadoBookItem>> explore(
    LegadoBookSource source,
    String channelUrl, {
    int page = 1,
  }) async {
    final re = source.ruleExplore;
    final rs = source.ruleSearch;
    final bookListRule = (re?.bookList.isNotEmpty ?? false)
        ? re!.bookList
        : (rs?.bookList ?? '');
    if (bookListRule.isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置发现解析规则');
    }
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: source.bookSourceUrl,
      page: page,
    );
    final spec = await _prepareRequestSpec(
      channelUrl,
      source: source,
      ctx: ctx,
      page: page,
    );
    final resp = await _http.send(spec, source: source);
    ctx.baseUrl = resp.url;
    ctx.content = resp.body;

    String pick(String? a, String? b) =>
        (a != null && a.isNotEmpty) ? a : (b ?? '');

    final elements = await _rules.evalElements(
      bookListRule,
      content: resp.body,
      ctx: ctx,
    );
    final items = <LegadoBookItem>[];
    for (final el in elements) {
      final name = await _rules.evalString(
        pick(re?.name, rs?.name),
        content: el,
        ctx: ctx,
      );
      final bookUrl = await _rules.evalString(
        pick(re?.bookUrl, rs?.bookUrl),
        content: el,
        ctx: ctx,
        isUrl: true,
      );
      if (name.isEmpty || bookUrl.isEmpty) continue;
      items.add(
        LegadoBookItem(
          sourceUrl: source.bookSourceUrl,
          sourceName: source.bookSourceName,
          bookUrl: bookUrl,
          name: name,
          author: await _rules.evalString(
            pick(re?.author, rs?.author),
            content: el,
            ctx: ctx,
          ),
          intro: await _rules.evalString(
            pick(re?.intro, rs?.intro),
            content: el,
            ctx: ctx,
          ),
          kind: await _rules.evalString(
            pick(re?.kind, rs?.kind),
            content: el,
            ctx: ctx,
          ),
          lastChapter: await _rules.evalString(
            pick(re?.lastChapter, rs?.lastChapter),
            content: el,
            ctx: ctx,
          ),
          coverUrl: await _rules.evalString(
            pick(re?.coverUrl, rs?.coverUrl),
            content: el,
            ctx: ctx,
            isUrl: true,
          ),
          wordCount: await _rules.evalString(
            pick(re?.wordCount, rs?.wordCount),
            content: el,
            ctx: ctx,
          ),
        ),
      );
    }
    return items;
  }

  /// Fetch and enrich book details (`ruleBookInfo`), including optional `tocUrl`.
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final rule = source.ruleBookInfo;
    if (rule == null) return book;
    final requiresSetup = source.needsBookInitialization;
    if (requiresSetup) _initializedBookUrls.remove(source.sourceKey);

    final ctx = LegadoJsContext(
      source: source,
      baseUrl: book.bookUrl,
      book: {
        'name': book.name,
        'author': book.author,
        'bookUrl': book.bookUrl,
        'tocUrl': book.tocUrl,
      },
    );
    final spec = await _prepareRequestSpec(
      book.bookUrl,
      source: source,
      ctx: ctx,
    );
    final resp = await _http.send(spec, source: source);
    ctx.baseUrl = resp.url;
    ctx.content = resp.body;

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

    final info = book.copyWith(
      name: await safeEval(rule.name),
      author: await safeEval(rule.author),
      intro: await safeEval(rule.intro),
      kind: await safeEval(rule.kind),
      lastChapter: await safeEval(rule.lastChapter),
      coverUrl: await safeEval(rule.coverUrl, isUrl: true),
      wordCount: await safeEval(rule.wordCount),
      tocUrl: await safeEval(rule.tocUrl, isUrl: true),
    );
    if (requiresSetup) _initializedBookUrls[source.sourceKey] = book.bookUrl;
    return info;
  }

  /// Fetch full chapter directory (`ruleToc`), following `nextTocUrl`
  /// pagination with cycle and max-page protection.
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final cached = await cachedToc(source, book);
    if (cached != null) return cached;
    return refreshToc(source, book);
  }

  /// Explicit refresh always contacts the source and replaces both cache tiers
  /// only after a non-empty directory has been obtained.
  Future<List<LegadoChapterItem>> refreshToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final cacheKey = await _tocCacheKey(source, book);
    final chapters = await _fetchToc(source, book);
    if (chapters.isNotEmpty) {
      _rememberToc(cacheKey, chapters);
      await _writeDiskToc(cacheKey, chapters);
    }
    return chapters;
  }

  // Source validation must exercise today's endpoint even on a warm cache.
  Future<List<LegadoChapterItem>> _fetchToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final rule = source.ruleToc;
    if (rule == null || rule.chapterList.trim().isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置目录规则');
    }

    final startUrl = book.tocUrl.isNotEmpty ? book.tocUrl : book.bookUrl;
    final chapters = <LegadoChapterItem>[];
    final visited = <String>{};
    final queue = <String>[startUrl];

    while (queue.isNotEmpty && visited.length < maxPaginationPages) {
      final currentUrl = queue.removeAt(0);
      if (currentUrl.isEmpty || !visited.add(currentUrl)) continue;

      final ctx = LegadoJsContext(
        source: source,
        baseUrl: currentUrl,
        book: {
          'name': book.name,
          'author': book.author,
          'bookUrl': book.bookUrl,
          'tocUrl': startUrl,
        },
      );
      final spec = await _prepareRequestSpec(
        currentUrl,
        source: source,
        ctx: ctx,
      );
      final resp = await _http.send(spec, source: source);
      ctx.baseUrl = resp.url;
      ctx.content = resp.body;

      dynamic body = resp.body;
      if (rule.preUpdateJs.trim().isNotEmpty) {
        ctx.result = body;
        final updated = await _js.eval(rule.preUpdateJs, ctx);
        if (updated != null && updated.toString().isNotEmpty) {
          body = updated.toString();
        }
      }

      final elements = await _rules.evalElements(
        rule.chapterList,
        content: body,
        ctx: ctx,
      );
      for (final el in elements) {
        final title = await _rules.evalString(
          rule.chapterName,
          content: el,
          ctx: ctx,
        );
        final url = await _rules.evalString(
          rule.chapterUrl,
          content: el,
          ctx: ctx,
          isUrl: true,
        );
        if (title.isEmpty) continue;
        if (rule.chapterUrl.trim().isNotEmpty && url.isEmpty) {
          continue;
        }
        final resolvedUrl = url.isNotEmpty ? url : resp.url;
        chapters.add(
          LegadoChapterItem(
            index: chapters.length,
            title: title,
            url: resolvedUrl,
          ),
        );
      }

      if (rule.nextTocUrl.trim().isNotEmpty) {
        final nextUrls = await _rules.evalStringList(
          rule.nextTocUrl,
          content: body,
          ctx: ctx,
          isUrl: true,
        );
        for (final nu in nextUrls) {
          if (nu.isNotEmpty && !visited.contains(nu) && !queue.contains(nu)) {
            queue.add(nu);
          }
        }
      }
    }

    return chapters;
  }

  /// Fetch chapter text (`ruleContent`), following `nextContentUrl` pagination
  /// and applying `replaceRegex` cleanup into clean reader paragraphs.
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async {
    final rule = source.ruleContent;
    if (rule == null || rule.content.trim().isEmpty) {
      throw StateError('书源「${source.bookSourceName}」未配置正文规则');
    }

    // Offline text is served by the chapter cache before reaching here. For
    // an online miss, never execute a script with stale source state.
    final requiresSetup = source.needsBookInitialization;
    bool contextChanged() =>
        requiresSetup && _initializedBookUrls[source.sourceKey] != book.bookUrl;
    if (contextChanged()) await bookInfo(source, book);

    final visited = <String>{};
    final parts = <String>[];
    String? nextUrl = chapter.url;
    var resolvedTitle = chapter.title;

    while (nextUrl != null &&
        nextUrl.isNotEmpty &&
        visited.length < maxPaginationPages &&
        visited.add(nextUrl)) {
      final ctx = LegadoJsContext(
        source: source,
        baseUrl: nextUrl,
        book: {
          'name': book.name,
          'author': book.author,
          'bookUrl': book.bookUrl,
        },
        chapter: {
          'title': chapter.title,
          'url': chapter.url,
          'index': chapter.index,
        },
      );
      var spec = await _prepareRequestSpec(nextUrl, source: source, ctx: ctx);
      if (!spec.useWebView &&
          (rule.webJs.trim().isNotEmpty ||
              rule.sourceRegex.trim().isNotEmpty)) {
        spec = LegadoRequestSpec(
          url: spec.url,
          method: spec.method,
          body: spec.body,
          headers: spec.headers,
          charsetName: spec.charsetName,
          useWebView: true,
          webJs: rule.webJs.trim(),
          sourceRegex: rule.sourceRegex.trim(),
        );
      }
      final resp = await _http.send(spec, source: source);
      ctx.baseUrl = resp.url;
      ctx.content = resp.body;

      if (visited.length == 1 && rule.title.trim().isNotEmpty) {
        final t = await _rules.evalString(
          rule.title,
          content: resp.body,
          ctx: ctx,
        );
        if (t.isNotEmpty) resolvedTitle = t;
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

      if (rule.nextContentUrl.trim().isNotEmpty) {
        final nextList = await _rules.evalStringList(
          rule.nextContentUrl,
          content: resp.body,
          ctx: ctx,
          isUrl: true,
        );
        nextUrl = nextList.isNotEmpty ? nextList.first : null;
      } else {
        nextUrl = null;
      }
    }

    if (contextChanged()) throw StateError('书源已切换书籍，请重新加载章节');
    var fullText = parts.join('\n');
    if (rule.replaceRegex.trim().isNotEmpty) {
      fullText = _applyReplaceRegex(fullText, rule.replaceRegex);
    }

    final paragraphs = fullText
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);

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
        final kw = (source.ruleSearch?.checkKeyWord.trim().isNotEmpty ?? false)
            ? source.ruleSearch!.checkKeyWord.trim()
            : defaultKeyword;
        books = await search(source, kw);
      } else if (source.supportsExplore) {
        final channels = await parseExploreChannels(source);
        if (channels.isNotEmpty) {
          books = await explore(source, channels.first.url);
        }
      } else {
        return LegadoSourceCheckResult(
          sourceUrl: source.bookSourceUrl,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '规则校验',
          message: '未配置搜索或发现规则',
          checkedAtMs: now,
        );
      }

      if (books.isEmpty) {
        return LegadoSourceCheckResult(
          sourceUrl: source.bookSourceUrl,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '搜索/发现',
          message: '返回 0 条书籍结果',
          checkedAtMs: now,
        );
      }

      final detail = await bookInfo(source, books.first);
      final chapters = await _fetchToc(source, detail);
      if (chapters.isEmpty) {
        return LegadoSourceCheckResult(
          sourceUrl: source.bookSourceUrl,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '目录解析',
          message: '未解析到章节目录',
          checkedAtMs: now,
        );
      }

      final chContent = await content(source, detail, chapters.first);
      if (chContent.paragraphs.isEmpty) {
        return LegadoSourceCheckResult(
          sourceUrl: source.bookSourceUrl,
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          stage: '正文解析',
          message: '首章正文为空',
          checkedAtMs: now,
        );
      }

      sw.stop();
      return LegadoSourceCheckResult(
        sourceUrl: source.bookSourceUrl,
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
        sourceUrl: source.bookSourceUrl,
        ok: false,
        elapsedMs: sw.elapsedMilliseconds,
        stage: '链路异常',
        message: e.toString(),
        checkedAtMs: now,
      );
    }
  }

  static String _htmlToPlainText(String raw) {
    return raw
        .replaceAll(
          RegExp(r'<script[\s\S]*?</script>', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), '')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</div\s*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('\u3000', ' ');
  }

  static String _applyReplaceRegex(String text, String replaceRule) {
    var out = text;
    for (final line in replaceRule.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('##')) {
        final rest = trimmed.substring(2);
        final sep = rest.indexOf('##');
        final pat = sep < 0 ? rest : rest.substring(0, sep);
        final rep = sep < 0 ? '' : rest.substring(sep + 2);
        if (pat.isNotEmpty) {
          try {
            out = out.replaceAll(RegExp(pat, multiLine: true), rep);
          } catch (_) {}
        }
      }
    }
    return out;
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
