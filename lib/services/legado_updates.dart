import '../models/media_item.dart';
import 'app_log.dart';
import 'chapter_cache_store.dart';
import 'legado_book_service.dart';
import 'legado_candidates.dart';
import 'legado_reader_bridge.dart';
import 'legado_source_store.dart';
import 'legado_webview_client.dart';

/// Only user-triggered shelf refreshes may contact community sources.
/// Books on the same source share JS state and must be checked in order.
class LegadoUpdates {
  const LegadoUpdates({
    this.service,
    this.timeout = const Duration(seconds: 12),
  });

  final LegadoBookService? service;
  final Duration timeout;

  Future<void> check(
    Iterable<MediaItem> items, {
    required ChapterCache cache,
    required bool Function(MediaItem) isCurrent,
    required void Function(MediaItem, List<Chapter>) onUpdated,
  }) async {
    final groups = <String, List<MediaItem>>{};
    for (final item in items) {
      if (item.kind != 'book' || !LegadoReaderBridge.isLegadoItem(item)) {
        continue;
      }
      (groups[item.source] ??= []).add(item);
    }
    if (groups.isEmpty) return;
    final store = LegadoSourceStore.instance;
    await store.init();
    final pending = groups.values.iterator;

    Future<void> worker() async {
      while (pending.moveNext()) {
        final batch = pending.current;
        for (final item in batch) {
          if (!isCurrent(item)) continue;
          try {
            await _refresh(item, cache, isCurrent, onUpdated);
          } on LegadoWebViewUnavailableException {
            // A manual visit to the book can complete interactive verification.
          } catch (error, stack) {
            AppLog.w(
              'shelf',
              'Legado 书架查更失败（${item.id}），保留上次记录',
              error: error,
              stack: stack,
            );
          }
        }
      }
    }

    await Future.wait([worker(), worker()]);
  }

  Future<void> _refresh(
    MediaItem item,
    ChapterCache cache,
    bool Function(MediaItem) isCurrent,
    void Function(MediaItem, List<Chapter>) onUpdated,
  ) async {
    final book = await LegadoReaderBridge.loadRememberedBook(item.id);
    if (book == null || book.scopedBookId != item.id) return;
    final store = LegadoSourceStore.instance;
    final source = store.findByUrl(book.sourceUrl);
    if (source == null ||
        source.sourceKey != item.source ||
        !LegadoCandidates.readable(source)) {
      return;
    }
    bool current() =>
        isCurrent(item) && identical(store.findByUrl(book.sourceUrl), source);
    if (!current()) return;

    final fence = cache is ChapterCacheWriteFence
        ? cache as ChapterCacheWriteFence
        : null;
    final token = fence?.writeToken(item.id);
    final engine = service ?? LegadoBookService.instance;
    final probe = LegadoBackgroundProbe(current);
    final (detail, toc) = await probe.run(
      timeout,
      () => LegadoBookService.withSession(source, () async {
        probe.check();
        final needDetails =
            source.needsBookInitialization ||
            (book.tocUrl.isEmpty &&
                (source.ruleBookInfo?.tocUrl.trim().isNotEmpty ?? false));
        final detail = needDetails ? await engine.bookInfo(source, book) : book;
        probe.check();
        final toc = await engine.refreshToc(source, detail);
        probe.check();
        return (detail, toc);
      }),
    );

    if (!current()) return;
    final chapters = LegadoReaderBridge.readerChaptersOf(toc);
    if (chapters.isEmpty) return;
    final saved = CachedBook(
      id: item.id,
      title: item.title,
      cover: item.cover,
      chapters: chapters,
    );
    if (fence != null && token != null) {
      if (!await fence.saveBookIfCurrent(saved, token: token)) return;
    } else {
      await cache.saveBook(saved);
    }
    if (!current()) return;
    if (!identical(detail, book)) {
      await LegadoReaderBridge.rememberBook(source, detail);
    }
    if (current()) onUpdated(item, chapters);
  }
}
