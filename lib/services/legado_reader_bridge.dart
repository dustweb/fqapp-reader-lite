import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chapter_ideas.dart';
import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../pages/cached_book_reader.dart';
import '../pages/legado_book_pages.dart';
import '../pages/reader_page.dart';
import '../widgets/legado_cache_sheet.dart';
import '../widgets/legado_switch_sheet.dart';
import 'chapter_cache_store.dart';
import 'connectivity_status.dart';
import 'legado_book_service.dart';
import 'legado_reader_catalogue.dart';
import 'legado_source_store.dart';
import 'library_store.dart';
import 'reader_history.dart';
import 'shelf_cover_store.dart';
import 'shelf_store.dart';

/// Persists Legado book metadata and routes Legado books cleanly into the main
/// [ReaderPage], [ShelfStore], [LibraryStore] history, and `ChapterCacheStore`
/// without colliding with Fanqie, Shuqi, or WASM plugin books.
class LegadoReaderBridge {
  LegadoReaderBridge._();

  static const _savedBooksKey = 'fq_legado_saved_books_v1';

  @visibleForTesting
  static Future<SharedPreferences> Function()? preferencesProviderForTest;

  static Future<SharedPreferences> _getPrefs() =>
      (preferencesProviderForTest ?? SharedPreferences.getInstance)();

  /// Reader-facing chapter list for a Legado directory. Chapter IDs are
  /// content-addressed from chapter URLs, so they stay stable across cold
  /// restarts and let [ReaderHistory] resolve the saved reading position.
  static List<Chapter> readerChaptersOf(List<LegadoChapterItem> chapters) =>
      LegadoReaderCatalogue(chapters).chapters;

  /// Saved chapter index for [scopedBookId], or null when unread/unavailable.
  static Future<int?> savedChapterIndex(
    String scopedBookId,
    List<LegadoChapterItem> chapters,
  ) async {
    if (chapters.isEmpty) return null;
    try {
      final catalogue = LegadoReaderCatalogue(chapters);
      final saved = await ReaderHistory(
        LibraryStore.instance,
      ).bookResume(scopedBookId, catalogue.chapters);
      return saved == null
          ? null
          : catalogue.tocIndex(catalogue.chapters[saved.index]);
    } catch (_) {
      return null;
    }
  }

  static bool isLegadoBookId(String id) => id.startsWith('legado:');

  static bool isLegadoItem(MediaItem item) =>
      isLegadoBookId(item.id) || item.source.startsWith('legado_');

  static MediaItem toShelfMediaItem(
    LegadoBookSource source,
    LegadoBookItem book,
  ) {
    return MediaItem(
      id: book.scopedBookId,
      title: book.name,
      cover: book.coverUrl,
      author: book.author,
      badge: source.bookSourceName,
      ep: book.lastChapter,
      kind: 'book',
      source: source.sourceKey,
    );
  }

  /// Persist a Legado book's URL/source mapping so tapping it from Bookshelf or
  /// Reading History after a cold restart restores the full source & TOC.
  ///
  /// Best-effort: returns `false` instead of throwing so an optional cold-start
  /// mapping failure never blocks already-fetched details or opening the reader.
  static Future<bool> rememberBook(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    try {
      final prefs = await _getPrefs();
      final map = _decodeSavedMap(prefs.getString(_savedBooksKey));
      map[book.scopedBookId] = {
        'sourceUrl': source.sourceId,
        'sourceName': source.bookSourceName,
        'bookUrl': book.bookUrl,
        'name': book.name,
        'author': book.author,
        'intro': book.intro,
        'kind': book.kind,
        'lastChapter': book.lastChapter,
        'coverUrl': book.coverUrl,
        'wordCount': book.wordCount,
        'tocUrl': book.tocUrl,
      };
      return await prefs.setString(_savedBooksKey, jsonEncode(map));
    } catch (_) {
      return false;
    }
  }

  static Future<LegadoBookItem?> loadRememberedBook(String scopedBookId) async {
    final prefs = await _getPrefs();
    final map = _decodeSavedMap(prefs.getString(_savedBooksKey));
    return parseSavedBook(map[scopedBookId]);
  }

  static LegadoBookItem? parseSavedBook(Object? raw) {
    if (raw is! Map) return null;
    final j = raw.cast<String, dynamic>();
    final sourceUrl = (j['sourceUrl'] ?? '').toString();
    final bookUrl = (j['bookUrl'] ?? '').toString();
    final name = (j['name'] ?? '').toString();
    if (sourceUrl.isEmpty || bookUrl.isEmpty || name.isEmpty) return null;
    return LegadoBookItem(
      sourceUrl: sourceUrl,
      sourceName: (j['sourceName'] ?? '').toString(),
      bookUrl: bookUrl,
      name: name,
      author: (j['author'] ?? '').toString(),
      intro: (j['intro'] ?? '').toString(),
      kind: (j['kind'] ?? '').toString(),
      lastChapter: (j['lastChapter'] ?? '').toString(),
      coverUrl: (j['coverUrl'] ?? '').toString(),
      wordCount: (j['wordCount'] ?? '').toString(),
      tocUrl: (j['tocUrl'] ?? '').toString(),
    );
  }

  static Future<Map<String, dynamic>> savedBooksForBackup() async {
    final raw = (await _getPrefs()).getString(_savedBooksKey);
    if (raw == null || raw.isEmpty) return {};
    final map = jsonDecode(raw);
    if (map is! Map<String, dynamic>) {
      throw const FormatException('本地书源与书籍的关联记录无法读取');
    }
    return map;
  }

  static Future<void> restoreSavedBooks(
    Map<String, dynamic> books, {
    required bool replace,
  }) async {
    final next = replace ? books : {...books, ...await savedBooksForBackup()};
    if (!await (await _getPrefs()).setString(
      _savedBooksKey,
      jsonEncode(next),
    )) {
      throw StateError('书源与书籍的关联记录保存失败');
    }
  }

  static Map<String, dynamic> _decodeSavedMap(String? raw) {
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
    return <String, dynamic>{};
  }

  /// The offline library keeps the reader ID, which only includes a prefix
  /// of the source hash. Restore the original key for shelf and history writes.
  static Future<MediaItem?> cachedShelfItem(String bookId) async {
    try {
      final book = await loadRememberedBook(bookId);
      if (book == null || book.scopedBookId != bookId) return null;
      return toShelfMediaItem(
        LegadoBookSource(
          bookSourceUrl: book.sourceUrl,
          bookSourceName: book.sourceName,
        ),
        book,
      );
    } catch (_) {
      // The cached text is still readable if optional metadata is unavailable.
      return null;
    }
  }

  /// The persisted reader catalogue is independent of the short-lived web
  /// directory. It also works after the original source has been removed.
  static Future<bool> openOffline(BuildContext context, MediaItem item) async {
    final cache = ChapterCacheStore.instance;
    CachedBook? cached;
    try {
      cached = await cache.cachedBook(item.id);
    } catch (_) {
      return false;
    }
    if (cached == null ||
        !context.mounted ||
        ModalRoute.isCurrentOf(context) == false) {
      return false;
    }
    return openCachedBook(context, book: cached, cache: cache, shelfItem: item);
  }

  /// Open a Legado book directly in the app's main [ReaderPage], wired with
  /// [LegadoBookService] chapter loading, automatic `ChapterCacheStore` disk
  /// caching, `LibraryStore` reading progress, and `ShelfStore` integration.
  static Future<void> openInMainReader(
    BuildContext context, {
    required LegadoBookSource source,
    required LegadoBookItem book,
    required List<LegadoChapterItem> chapters,
    int startIndex = 0,
    bool resume = false,
    bool replace = false,
    LegadoBookService? service,
    Future<bool> Function()? onToggleShelf,
  }) async {
    await rememberBook(source, book);
    final catalogue = LegadoReaderCatalogue(chapters);
    final readerChapters = catalogue.chapters;
    if (readerChapters.isEmpty) {
      if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('目录中没有可读章节')));
      }
      return;
    }
    var readerIndex = catalogue.readerIndex(startIndex);
    if (resume) {
      try {
        final saved = await ReaderHistory(
          LibraryStore.instance,
        ).bookResume(book.scopedBookId, readerChapters);
        if (saved == null) return;
        readerIndex = saved.index;
      } catch (_) {
        // History can be unavailable. Leave the loaded directory usable.
        return;
      }
    }
    final shelfItem = toShelfMediaItem(source, book);
    final bookService = service ?? LegadoBookService.instance;
    final hasCommentRules =
        source.ruleComment != null &&
        (source.ruleComment!.hasIdeas ||
            source.ruleComment!.hasComments ||
            source.ruleComment!.hasReplies);
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return;
    final reader = ReaderPage(
      bookId: book.scopedBookId,
      title: book.name,
      cover: book.coverUrl,
      chapters: readerChapters,
      startIndex: readerIndex,
      localOnly: true,
      chapterCache: ChapterCacheStore.instance,
      canRefreshChapter: LegadoReaderCatalogue.isEnabled(source),
      shelfItem: shelfItem,
      onToggleShelf: onToggleShelf,
      ordinalParagraphIdeas: hasCommentRules,
      onSwitchBookSource: (ctx, chapter, anchor) => showLegadoSwitchSheet(
        ctx,
        source: source,
        book: book,
        currentChapter: chapter,
        currentToc: chapters,
        anchor: anchor,
        fromReader: true,
        service: bookService,
      ),
      onCacheBook: (ctx, chapter) => showLegadoCacheSheet(
        ctx,
        fromReader: true,
        source: source,
        book: book,
        chapters: chapters,
        currentIndex: catalogue.tocIndex(chapter),
        service: bookService,
      ),
      chapterLoader: (ch) => LegadoBookService.withSession(
        source,
        () => catalogue.load(source, book, ch, bookService),
      ),
      textIdeasLoader: hasCommentRules
          ? (itemId, content) async {
              final target = catalogue.chapterFor(itemId);
              if (target == null || !LegadoReaderCatalogue.isEnabled(source)) {
                return ChapterIdeas.empty;
              }
              // Match LegadoChapterContent.rawText using the paragraphs
              // accepted by the reader, including after a manual refresh.
              final raw = content.legacyText.replaceAll('\n', '\n\n');
              final ideas = await bookService.chapterIdeas(
                source,
                book,
                target,
                raw,
              );
              if (ideas.isEmpty) return ideas;
              return ReaderTextIdeas(
                ideas: ideas,
                textVersion: md5.convert(utf8.encode(raw)).toString(),
                comments: (_, paragraph, cursor) async {
                  LegadoReaderCatalogue.requireEnabled(source);
                  return bookService.paragraphComments(
                    source,
                    book,
                    target,
                    raw,
                    paragraph.paraIndex,
                    cursor,
                  );
                },
                replies: source.ruleComment!.hasReplies
                    ? (_, index, id, cursor) async {
                        LegadoReaderCatalogue.requireEnabled(source);
                        return bookService.paragraphReplies(
                          source,
                          book,
                          target,
                          raw,
                          index,
                          id,
                          cursor,
                        );
                      }
                    : null,
              );
            }
          : null,
    );
    // A replaced route stays mounted until the incoming animation finishes.
    // Let its reader release the shared character profile, volume keys and
    // screen settings before the new reader registers its own listeners.
    final leaving = replace ? ModalRoute.of(context)?.completed : null;
    final route = MaterialPageRoute<void>(
      builder: (_) => leaving == null
          ? reader
          : FutureBuilder<Object?>(
              future: leaving,
              builder: (_, status) =>
                  status.connectionState == ConnectionState.done
                  ? reader
                  : const Scaffold(
                      body: Center(child: CircularProgressIndicator()),
                    ),
            ),
    );
    if (resume || replace) {
      await Navigator.of(context).pushReplacement(route);
      return;
    }
    await Navigator.of(context).push(route);
  }

  /// Open a Legado book tapped from Bookshelf or Reading History.
  static Future<bool> openFromShelfOrHistory(
    BuildContext context,
    MediaItem item, {
    bool resume = false,
    LegadoBookService? service,
    Future<ConnectivityView> Function()? connectivity,
  }) async {
    if (!isLegadoItem(item)) return false;
    Future<void> offline(String reason) async {
      if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
      if (await openOffline(context, item)) return;
      if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$reason，暂无可离线阅读的章节')));
    }

    final LegadoBookItem? remembered;
    try {
      await LegadoSourceStore.instance.init();
      remembered = await loadRememberedBook(item.id);
    } catch (_) {
      await offline('暂时无法读取书源资料');
      return true;
    }
    if (!context.mounted || ModalRoute.isCurrentOf(context) == false) {
      return true;
    }
    final source = remembered == null
        ? null
        : LegadoSourceStore.instance.findByUrl(remembered.sourceUrl) ??
              LegadoSourceStore.instance.findByKey(item.source);

    if (remembered == null || source == null || !source.enabled) {
      await offline(
        remembered == null
            ? '未找到「${item.title}」的 Legado 书源元数据'
            : source == null
            ? '书源「${remembered.sourceName}」已删除，请重新导入'
            : '书源「${source.bookSourceName}」已禁用，请重新启用',
      );
      return true;
    }
    final connection = (connectivity ?? currentConnectivity)();
    List<LegadoChapterItem>? cached;
    int? resumeIndex;
    if (resume && !source.needsBookInitialization) {
      // A warm directory (memory or disk) lets Shelf/History skip the detail
      // page and its network round-trips entirely. Fall back to the detail
      // page on a miss or when there is no saved reading position.
      final bookService = service ?? LegadoBookService.instance;
      cached = await bookService.cachedToc(source, remembered);
      if (!context.mounted || ModalRoute.isCurrentOf(context) != true) {
        return true;
      }
      if (cached != null && cached.isNotEmpty) {
        resumeIndex = await savedChapterIndex(remembered.scopedBookId, cached);
      }
    }
    final online = (await connection).online;
    if (!context.mounted || ModalRoute.isCurrentOf(context) == false) {
      return true;
    }
    if (!online || !LegadoReaderCatalogue.isEnabled(source)) {
      await offline(online ? '原书源已禁用或删除' : '当前无网络');
      return true;
    }
    if (cached != null && resumeIndex != null) {
      await openInMainReader(
        context,
        source: source,
        book: remembered,
        chapters: cached,
        startIndex: resumeIndex,
        service: service,
      );
      return true;
    }
    final book = remembered;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LegadoBookDetailPage(
          source: source,
          book: book,
          autoOpenReader: resume,
          service: service,
        ),
      ),
    );
    return true;
  }

  static bool isInShelf(LegadoBookSource source, LegadoBookItem book) =>
      ShelfStore.instance.containsItem(toShelfMediaItem(source, book));

  static Future<bool> toggleShelf(
    LegadoBookSource source,
    LegadoBookItem book, {
    ShelfCoverDraft? draft,
    bool Function()? stillCurrent,
  }) async {
    final item = toShelfMediaItem(source, book);
    final store = ShelfStore.instance;
    final before = store.recordOf(item);
    // A pending cover belongs to an unshelved book. If a concurrent add is
    // already visible before the shelf notification arrives, never remove it.
    if (before != null && draft?.custom == true) {
      throw const FormatException('书架记录已变化，请重新操作');
    }
    await rememberBook(source, book);
    if (stillCurrent?.call() == false ||
        before?.addedAt != store.recordOf(item)?.addedAt) {
      throw const FormatException('书架记录已变化，请重新操作');
    }
    if (before == null && draft != null && draft.custom) {
      await saveShelfCover(
        item,
        draft,
        original: null,
        stillCurrent: stillCurrent,
      );
      return true;
    }
    return store.toggle(item);
  }

  /// Commit only the cover. Keep the original source metadata in the reader
  /// mapping so resetting an override can always return to the source image.
  static Future<void> saveShelfCover(
    MediaItem item,
    ShelfCoverDraft draft, {
    required ShelfRecord? original,
    bool Function()? stillCurrent,
    ShelfCoverStore? coverStore,
  }) async {
    final store = ShelfStore.instance;
    Future<void> commit(String cover) {
      final current = store.recordOf(item);
      if (stillCurrent?.call() == false ||
          current?.addedAt != original?.addedAt ||
          current?.item.cover != original?.item.cover ||
          current?.editedFields.contains('cover') !=
              original?.editedFields.contains('cover')) {
        throw const FormatException('书架记录已变化，请重新操作');
      }
      final record =
          original ?? ShelfRecord(item: item, addedAt: DateTime.now());
      final fields = {...record.editedFields}..remove('cover');
      if (draft.custom) fields.add('cover');
      return store.updateRecord(
        record.copyWith(
          item: record.item.copyWith(cover: cover),
          editedFields: fields,
        ),
        original: original,
      );
    }

    final image = draft.picked;
    if (image == null) {
      await commit(draft.custom ? draft.link : item.cover);
      await (coverStore ?? ShelfCoverStore.instance).releaseUnused(
        original?.item.cover,
      );
    } else {
      await (coverStore ?? ShelfCoverStore.instance).saveNormalizedCover(
        contentKey: ShelfStore.contentKeyOf(item),
        bytes: image.bytes,
        extension: image.extension,
        previousCover: original?.item.cover,
        commit: commit,
      );
    }
  }
}
