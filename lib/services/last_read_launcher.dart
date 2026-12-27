import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../models/shuqi_book.dart';
import '../pages/audio_page.dart';
import '../pages/cached_book_reader.dart';
import '../pages/detail_page.dart';
import '../pages/pdf_reader_page.dart';
import '../pages/reader_page.dart';
import '../pages/shuqi_detail_page.dart';
import 'ai_reading/ai_book_proofread.dart';
import 'ai_reading/ai_controller.dart';
import 'book_open_preferences.dart';
import 'chapter_cache_store.dart';
import 'connectivity_status.dart';
import 'imported_book_store.dart';
import 'library_store.dart';
import 'media_history_store.dart';
import 'plugin_manager.dart';
import 'reader_chapter_order.dart';
import 'reader_history.dart';
import 'shelf_store.dart';

/// Shared by the shelf, cold start and the reader opened from proofreading.
class LocalBookUpdateActions {
  LocalBookUpdateActions(BuildContext context)
    : _context = context,
      _navigator = Navigator.of(context, rootNavigator: true);

  final BuildContext _context;
  final NavigatorState _navigator;

  Future<ImportedBook?> bookForReading(ImportedBookStore store, String id) =>
      store.bookForReading(
        id,
        beforeMigrate: beforeMigrate,
        confirmEditConflicts: confirmEditConflicts,
        onUpdated: onLocalBookUpdated,
      );

  Future<void> beforeMigrate(String id) async {
    // The initiating page can close while the provider reads the file. The
    // app's audio scope outlives that page and saves a final reading position
    // on close. Drain that write before remapping positions to the new text.
    if (_navigator.mounted) {
      await AudioPlaybackScope.stopSystemTtsForBook(_navigator.context, id);
    }
  }

  Future<bool> confirmEditConflicts(int count) async {
    if (!_context.mounted || ModalRoute.isCurrentOf(_context) == false) {
      return false;
    }
    return await showDialog<bool>(
          context: _context,
          builder: (context) => AlertDialog(
            title: const Text('正文修改冲突'),
            scrollable: true,
            content: Text('原文件与本机修改有冲突，涉及 $count 章。使用原文件会丢弃这几章中无法合并的本机修改。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('使用原文件'),
              ),
              FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context, false),
                child: const Text('保留当前副本'),
              ),
            ],
          ),
        ) ??
        false;
  }
}

/// The book and chapter IDs can survive a source update, but cached
/// proofreading results describe the old text.
Future<void> onLocalBookUpdated(ImportedBook book) async {
  try {
    final cleared = AiReadingController.instance.clearBookChapterStatuses(
      book.id,
      notify: false,
    );
    AiBookProofread.resetForBook(book.id);
    await cleared;
  } catch (error) {
    debugPrint('无法清除旧校对记录 (${error.runtimeType})');
  }
  try {
    final shelf = ShelfStore.instance;
    final item = book.toMediaItem();
    final record = shelf.recordOf(item);
    if (record != null && item.ep != record.item.ep) {
      await shelf.updateRecord(
        record.copyWith(item: record.item.copyWith(ep: item.ep)),
      );
    }
  } catch (error) {
    debugPrint('无法更新书架章节数 (${error.runtimeType})');
  }
}

/// Opens a local imported TXT/EPUB book directly in [ReaderPage] at its saved
/// position. Returns `false` for unavailable files or if the user navigated
/// away while the provider was reading the original file.
Future<bool> openLocalBook(
  BuildContext context,
  MediaItem item, {
  ReaderStore? readerStore,
  ImportedBookStore? bookStore,
}) async {
  final store = bookStore ?? ImportedBookStore.instance;
  final route = ModalRoute.of(context);
  final book = await LocalBookUpdateActions(
    context,
  ).bookForReading(store, item.id);
  if (!context.mounted || route?.isCurrent == false) return false;
  if (book == null || book.chapters.isEmpty) return false;
  final resolvedStore = readerStore ?? LibraryStore.instance;
  Map<String, dynamic>? saved;
  try {
    saved = await ReaderHistory(resolvedStore).load(book.id);
  } catch (_) {}
  if (!context.mounted || route?.isCurrent == false) return false;
  final chapterId = (saved?['chapterId'] ?? saved?['episodeId'])?.toString();
  var startIndex = book.chapters.indexWhere(
    (chapter) => chapter.itemId == chapterId,
  );
  if (startIndex < 0) {
    await ReaderChapterOrder.instance.load();
    if (!context.mounted || route?.isCurrent == false) return false;
    final episode = num.tryParse(saved?['episode']?.toString() ?? '');
    // When a chapter was removed, its old slot may belong to another chapter.
    if ((chapterId == null || chapterId.isEmpty) &&
        episode != null &&
        episode.isFinite) {
      final clamped = episode.toInt().clamp(0, book.chapters.length - 1);
      startIndex =
          ReaderChapterOrder.instance.sourceIndexForOrderedIndex(
            book.id,
            book.chapters,
            clamped,
          ) ??
          clamped;
    } else {
      startIndex = ReaderChapterOrder.instance.defaultStartIndex(
        book.id,
        book.chapters,
      );
    }
  }
  if (book.format == 'pdf') {
    final pdfFile = await store.pdfSourceFile(book.id);
    if (!context.mounted || route?.isCurrent == false || pdfFile == null) {
      return false;
    }
    final savedPage = num.tryParse(
      saved?['episode']?.toString() ?? '',
    )?.toInt();
    final pageCount = book.chapters.isEmpty ? 1 : book.chapters.length;
    final startPage = (savedPage ?? 0).clamp(0, pageCount - 1);
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PdfReaderPage(
          bookId: book.id,
          title: item.title.trim().isNotEmpty ? item.title : book.title,
          filePath: pdfFile.path,
          initialPageCount: pageCount,
          startPage: startPage,
          readerStore: resolvedStore,
        ),
      ),
    );
    return true;
  }
  await Navigator.push<void>(
    context,
    MaterialPageRoute<void>(
      builder: (_) => ReaderPage(
        bookId: book.id,
        title: item.title.trim().isNotEmpty ? item.title : book.title,
        chapters: book.chapters,
        startIndex: startIndex,
        localOnly: true,
        readerStore: resolvedStore,
        chapterLoader: (chapter) => store.chapterText(book.id, chapter.itemId),
      ),
    ),
  );
  return true;
}

/// Finds the newest valid reading entry (`book` or `manga`, excluding audio
/// and short drama) from [LibraryStore]. Skips deleted local books so cold-start
/// auto-resume never opens a broken route.
Future<MediaItem?> findLastReadBook({
  LibraryStore? libraryStore,
  ImportedBookStore? bookStore,
}) async {
  final store = libraryStore ?? LibraryStore.instance;
  if (!store.isInitialized) return null;
  final imported = bookStore ?? ImportedBookStore.instance;
  for (final entry in store.historySnapshot()) {
    final kind = entry['kind']?.toString() ?? 'book';
    if (kind != 'book' && kind != 'manga') continue;
    final id = historyContentId(entry).trim();
    if (id.isEmpty) continue;
    if (ImportedBookStore.isLocalBookId(id)) {
      try {
        final local = await imported.book(id);
        if (local == null || local.chapters.isEmpty) continue;
      } catch (_) {
        continue;
      }
    }
    return MediaItem(
      id: id,
      title: entry['title']?.toString() ?? '未知作品',
      cover: entry['cover']?.toString() ?? '',
      author: entry['author']?.toString() ?? '',
      badge: '',
      ep: entry['ep']?.toString() ?? '',
      kind: kind,
      source: historySource(entry),
      seriesId: entry['seriesId']?.toString(),
      episodeId: entry['episodeId']?.toString(),
    );
  }
  return null;
}

/// Launches the most recently read book into its reader. Returns `true` if a
/// reading route was pushed, or `false` if there is nothing valid to resume.
Future<bool> openLastReadBook(
  BuildContext context, {
  MediaItem? item,
  LibraryStore? libraryStore,
  ImportedBookStore? bookStore,
  ChapterCacheStore? cacheStore,
}) async {
  final target =
      item ??
      await findLastReadBook(libraryStore: libraryStore, bookStore: bookStore);
  if (target == null || !context.mounted) return false;
  if (ImportedBookStore.isLocalBookId(target.id)) {
    return openLocalBook(
      context,
      target,
      readerStore: libraryStore,
      bookStore: bookStore,
    );
  }
  final resolvedCache = cacheStore ?? ChapterCacheStore.instance;
  final resolvedStore = libraryStore ?? LibraryStore.instance;
  final offlineOnly =
      target.kind == 'manga' && !(await currentConnectivity()).online;
  if (!context.mounted) return false;
  if (await openRecentBook(
    context,
    target,
    cache: resolvedCache,
    readerStore: resolvedStore,
    offlineOnly: offlineOnly,
  )) {
    return true;
  }
  if (!context.mounted) return false;
  if (target.kind == 'book') {
    final offlineBook = await cachedBookForOfflineOpen(
      target,
      cache: resolvedCache,
      connectivity: await currentConnectivity(),
    );
    if (!context.mounted) return false;
    if (offlineBook != null) {
      await openCachedBook(
        context,
        book: offlineBook,
        shelfItem: target,
        cache: resolvedCache,
        readerStore: resolvedStore,
      );
      return true;
    }
  }
  if (!context.mounted) return false;
  if (isShuqiItem(target)) {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ShuqiDetailPage(
          bookId: target.id,
          initialTitle: target.title,
          initialCover: target.cover,
          readerStore: resolvedStore,
          autoOpenReader: true,
        ),
      ),
    );
    return true;
  }
  if (!PluginManager.instance.usesCore(target.source)) {
    await openBookDetail(context, target, entry: BookOpenEntry.shelf);
    return true;
  }
  await Navigator.push<void>(
    context,
    MaterialPageRoute<void>(
      builder: (_) => DetailPage(item: target, autoOpenReader: true),
    ),
  );
  return true;
}
