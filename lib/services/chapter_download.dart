import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/media_item.dart';
import 'chapter_cache_store.dart';
import 'chapter_illustration_download.dart';
import 'chapter_text_formatter.dart';
import 'wic_heif_decoder.dart';

typedef _ChapterPrefetch = ({ChapterContent? content, Object? error});

/// Progress of one chapter batch, in the shape both surfaces render: the
/// reader's cache panel and the detail page's download action.
@immutable
class ChapterDownloadState {
  const ChapterDownloadState({
    this.running = false,
    this.completed = 0,
    this.total = 0,
    this.incompleteImages = 0,
    this.missingIllustrationChapters = const [],
    this.message,
  });

  final bool running;
  final int completed;
  final int total;

  /// Saved without fresh illustrations: one online view still refreshes them.
  final int incompleteImages;

  /// Chapters whose explicitly downloaded illustrations are still incomplete.
  final List<Chapter> missingIllustrationChapters;

  /// Final report, or the stop notice. Null before the first batch and while
  /// one is still running.
  final String? message;

  double get fraction => total == 0 ? 0 : completed / total;
}

/// One batch of chapters written through [cache].
///
/// Extracted from the cache sheet so the detail page can download a whole book
/// without it; both now run this loop instead of keeping two copies. The rules
/// the sheet established stay: text already on disk is reused, chapters whose
/// illustrations expired are refreshed, and each chapter reaches
/// [onContentAvailable] before its own disk write (a failed save still leaves
/// the downloaded chapter available to an open reader).
///
/// Up to [_maxPrefetchedChapters] chapter bodies are fetched ahead. Publication,
/// progress and disk writes remain ordered: a later response never overtakes
/// the chapter before it.
///
/// Note: 详情页「下载」直接下全本，批次与面板共用同一实现 — 见
/// .agents/notes/implemented/feature/2026-09-20-offline-whole-book-download.md
class ChapterDownload extends ValueNotifier<ChapterDownloadState> {
  ChapterDownload({
    required this.cache,
    required this.book,
    required this.loader,
    this.onContentAvailable,
    this.readingOrder,
  }) : super(const ChapterDownloadState());

  final List<Chapter>? readingOrder;
  final ChapterCache cache;
  final CachedBook book;
  final Future<String> Function(Chapter chapter) loader;
  final void Function(Chapter chapter, String text)? onContentAvailable;

  static const _maxPrefetchedChapters = 3;

  int _job = 0;
  bool _disposed = false;
  http.Client? _imageClient;
  Future<void>? _running;

  /// Downloads up to [count] chapters starting at [startIndex]. Ignored while a
  /// batch runs, so a double tap cannot interleave two of them.
  ///
  /// [pin] marks the batch as the user's own download: those chapters are
  /// written outside the cache's automatic budget and are never evicted, so a
  /// whole-book batch is not truncated by [ChapterCache.chapterCapacity].
  Future<void> start({
    required int startIndex,
    required int count,
    bool pin = false,
    bool includeIllustrations = false,
  }) {
    final ordered = readingOrder ?? book.chapters;
    final chapters = ordered
        .skip(startIndex.clamp(0, ordered.length))
        .take(count <= 0 ? 0 : count)
        .toList(growable: false);
    final operation = _downloadChapters(
      chapters,
      pin: pin,
      includeIllustrations: includeIllustrations,
    );
    _running = operation;
    return operation.whenComplete(() {
      if (identical(_running, operation)) _running = null;
    });
  }

  Future<void> retryMissingIllustrations() => _downloadChapters(
    value.missingIllustrationChapters,
    pin: true,
    includeIllustrations: true,
    retryMissing: true,
  );

  Future<void> _downloadChapters(
    List<Chapter> chapters, {
    required bool pin,
    required bool includeIllustrations,
    bool retryMissing = false,
  }) async {
    if (_disposed || value.running || (retryMissing && chapters.isEmpty)) {
      return;
    }
    final job = ++_job;
    final writeFence = cache is ChapterCacheWriteFence
        ? cache as ChapterCacheWriteFence
        : null;
    final writeToken = writeFence?.writeToken(book.id);
    var completed = 0;
    var unrefreshedImages = 0;
    var heifUnsupported = false;
    final offline = includeIllustrations && cache is ChapterCacheStore
        ? cache as ChapterCacheStore
        : null;
    final missing = <String, Chapter>{
      if (retryMissing)
        for (final chapter in chapters) chapter.itemId: chapter,
    };
    int incompleteImages() =>
        offline == null ? unrefreshedImages : missing.length;
    ChapterDownloadState snapshot({bool running = false, String? message}) =>
        ChapterDownloadState(
          running: running,
          completed: completed,
          total: chapters.length,
          incompleteImages: incompleteImages(),
          missingIllustrationChapters: List.unmodifiable(missing.values),
          message: message,
        );

    http.Client? imageClient;
    value = snapshot(running: true);
    try {
      if (offline != null) _imageClient = imageClient = http.Client();
      if (!retryMissing) {
        if (writeFence != null && writeToken != null) {
          final saved = await writeFence.saveBookIfCurrent(
            book,
            token: writeToken,
          );
          if (!saved) {
            if (_alive(job)) value = snapshot(message: '缓存正在清理，下载未开始');
            return;
          }
        } else {
          await cache.saveBook(book);
        }
      }
      if (!_alive(job)) return;

      final prefetched = <Future<_ChapterPrefetch>>[];
      var nextPrefetch = 0;
      void fillWindow() {
        while (nextPrefetch < chapters.length &&
            prefetched.length < _maxPrefetchedChapters) {
          prefetched.add(
            _prefetch(
              job,
              chapters[nextPrefetch++],
              offline,
              cachedOnly: retryMissing,
            ),
          );
        }
      }

      fillWindow();
      for (var index = 0; index < chapters.length; index++) {
        if (!_alive(job)) return;
        final chapter = chapters[index];
        final ahead = await prefetched.removeAt(0);
        if (!_alive(job)) return;

        // Earlier writes may have evicted the cache observed by the prefetch.
        // Re-read at the ordered commit point before publishing anything.
        final cached = await cache.read(
          bookId: book.id,
          chapterId: chapter.itemId,
        );
        if (!_alive(job)) return;
        var previous = _readCachedChapter(cached, chapter.title);
        // A user may have cleared this chapter after the original download.
        if (retryMissing && previous == null) {
          missing.remove(chapter.itemId);
          completed++;
          value = snapshot(running: true);
          if (_alive(job)) fillWindow();
          continue;
        }
        final error = ahead.error;
        if (error != null && (offline == null || previous == null)) throw error;
        final refresh =
            ahead.content == null &&
            error == null &&
            await _needsRefresh(previous, chapter, offline);
        if (!_alive(job)) return;

        final ChapterContent content;
        final bool shouldWrite;
        if (ahead.content != null) {
          content = ahead.content!.preferCompleteCache(previous);
          shouldWrite = !identical(content, previous);
        } else if (refresh) {
          // A prefetched cache hit no longer covers this chapter. Fetch again
          // instead of restoring the stale snapshot that was evicted.
          final fetched = await _fetch(chapter);
          if (!_alive(job)) return;
          // A reader refresh may have completed while this fallback fetched.
          final latest = await cache.read(
            bookId: book.id,
            chapterId: chapter.itemId,
          );
          if (!_alive(job)) return;
          previous = _readCachedChapter(latest, chapter.title);
          content = fetched.preferCompleteCache(previous);
          shouldWrite = !identical(content, previous);
        } else {
          content = previous!;
          shouldWrite = false;
        }
        final cachedText = content.toCacheText();
        // Publish before queuing the disk write so older reader requests can
        // no longer queue a stale write behind it.
        if (shouldWrite || !retryMissing) {
          onContentAvailable?.call(chapter, cachedText);
        }
        if (!_alive(job)) return;
        if (shouldWrite || (!retryMissing && (pin || offline != null))) {
          if (writeFence != null && writeToken != null) {
            await writeFence.writeIfCurrent(
              token: writeToken,
              bookId: book.id,
              chapterId: chapter.itemId,
              title: chapter.title,
              text: cachedText,
              pinned: pin || offline != null,
            );
          } else {
            await cache.write(
              bookId: book.id,
              chapterId: chapter.itemId,
              title: chapter.title,
              text: cachedText,
              pinned: pin || offline != null,
            );
          }
        }
        if (!_alive(job)) return;
        if (offline != null &&
            (content.hasImages || !content.illustrationsChecked)) {
          missing[chapter.itemId] = chapter;
          value = snapshot(running: true);
          if (!_alive(job)) return;
        }
        final bool imagesReady;
        if (offline == null) {
          imagesReady = !content.needsImageRefresh();
        } else {
          final outcome = await _downloadIllustrations(
            job,
            chapter,
            content,
            offline,
            imageClient!,
            writeToken: writeToken,
          );
          imagesReady = outcome.complete;
          if (outcome.heifUnsupported) heifUnsupported = true;
        }
        if (!_alive(job)) return;
        completed++;
        if (offline == null) {
          if (!imagesReady) unrefreshedImages++;
        } else if (imagesReady) {
          missing.remove(chapter.itemId);
        } else {
          missing[chapter.itemId] = chapter;
        }
        value = snapshot(running: true);
        if (_alive(job)) fillWindow();
      }
      if (!_alive(job)) return;
      final remaining = incompleteImages();
      value = snapshot(
        message: retryMissing
            ? (remaining == 0 ? '缺图补下载完成' : '补下载结束，还有 $remaining 章缺图')
            : offline != null
            ? (remaining == 0
                  ? '正文和插图已下载，可离线阅读'
                  : heifUnsupported
                  ? '已保存 $completed 章正文，其中 $remaining 章含 HEIF 插图未下载，请在 Microsoft Store 安装 HEIF 与 HEVC 扩展后重试'
                  : '已保存 $completed 章正文，其中 $remaining 章的插图未下载完，可联网重试')
            : (remaining == 0
                  ? '缓存完成，可从书架的离线缓存入口继续阅读'
                  : '已保存 $completed/${chapters.length} 章，其中 $remaining 章插图未更新，联网后可重试'),
      );
    } catch (_) {
      if (!_alive(job)) return;
      // Fence already-started prefetches before reporting the ordered failure.
      // Their futures capture errors, so results no longer consumed are inert.
      ++_job;
      value = snapshot(
        message: retryMissing
            ? '补下载未完成，检查网络后可重试'
            : '缓存未完成，已保存 $completed/${chapters.length} 章。检查网络后可重试',
      );
    } finally {
      imageClient?.close();
      if (identical(_imageClient, imageClient)) _imageClient = null;
    }
  }

  /// Stops the running batch. Chapters already written stay on disk.
  void cancel() {
    ++_job;
    _imageClient?.close();
    _imageClient = null;
    final state = value;
    value = ChapterDownloadState(
      completed: state.completed,
      total: state.total,
      incompleteImages: state.incompleteImages,
      missingIllustrationChapters: state.missingIllustrationChapters,
      message: '已停止缓存，已保存的章节会保留',
    );
  }

  Future<void> cancelAndWait() async {
    final running = _running;
    if (value.running) cancel();
    await running;
  }

  @override
  void dispose() {
    _disposed = true;
    ++_job;
    _imageClient?.close();
    _imageClient = null;
    super.dispose();
  }

  Future<_ChapterPrefetch> _prefetch(
    int job,
    Chapter chapter,
    ChapterCacheStore? offline, {
    required bool cachedOnly,
  }) async {
    try {
      if (!_alive(job)) return (content: null, error: null);
      final cached = await cache.read(
        bookId: book.id,
        chapterId: chapter.itemId,
      );
      if (!_alive(job)) return (content: null, error: null);
      final content = _readCachedChapter(cached, chapter.title);
      if ((cachedOnly && content == null) ||
          !await _needsRefresh(content, chapter, offline)) {
        return (content: null, error: null);
      }
      if (!_alive(job)) return (content: null, error: null);
      final fetched = await _fetch(chapter);
      if (!_alive(job)) return (content: null, error: null);
      return (content: fetched, error: null);
    } catch (error) {
      if (!_alive(job)) return (content: null, error: null);
      return (content: null, error: error);
    }
  }

  Future<bool> _needsRefresh(
    ChapterContent? content,
    Chapter chapter,
    ChapterCacheStore? offline,
  ) async {
    if (content == null || !content.illustrationsChecked) return true;
    if (!content.needsImageRefresh()) return false;
    return offline == null ||
        !await offline.hasOfflineIllustrations(
          book.id,
          chapter.itemId,
          content.images.map((image) => image.url),
        );
  }

  Future<({bool complete, bool heifUnsupported})> _downloadIllustrations(
    int job,
    Chapter chapter,
    ChapterContent content,
    ChapterCacheStore offline,
    http.Client client, {
    required ChapterCacheWriteToken? writeToken,
  }) async {
    var complete = content.illustrationsChecked;
    var heifUnsupported = false;
    for (final url in content.images.map((image) => image.url).toSet()) {
      if (!_alive(job)) {
        return (complete: false, heifUnsupported: heifUnsupported);
      }
      try {
        if (await offline.hasOfflineIllustrations(book.id, chapter.itemId, [
          url,
        ])) {
          continue;
        }
        if (!_alive(job)) {
          return (complete: false, heifUnsupported: heifUnsupported);
        }
        final bytes = await downloadChapterIllustration(client, url);
        if (!_alive(job)) {
          return (complete: false, heifUnsupported: heifUnsupported);
        }
        await verifyChapterIllustration(bytes);
        if (!_alive(job)) {
          return (complete: false, heifUnsupported: heifUnsupported);
        }
        final saved = writeToken == null
            ? await offline.saveOfflineIllustration(
                book.id,
                chapter.itemId,
                url,
                bytes,
              )
            : await offline.saveOfflineIllustrationIfCurrent(
                book.id,
                chapter.itemId,
                url,
                bytes,
                token: writeToken,
              );
        if (!saved) {
          complete = false;
        }
      } on ReaderImageFailure catch (error) {
        if (!error.retryable) heifUnsupported = true;
        complete = false;
      } catch (_) {
        // One missing illustration should not discard text or stop the batch.
        complete = false;
      }
    }
    return (complete: complete, heifUnsupported: heifUnsupported);
  }

  Future<ChapterContent> _fetch(Chapter chapter) async {
    final text = await loader(chapter).timeout(const Duration(seconds: 30));
    final fetched = ChapterContent.isStructuredCache(text)
        ? ChapterContent.fromCacheText(text)
        : ChapterContent.fromPlainText(text, illustrationsChecked: false);
    if (fetched.withoutLeadingTitle(chapter.title).isEmpty) {
      throw StateError('章节正文为空');
    }
    return fetched;
  }

  bool _alive(int job) => !_disposed && job == _job;
}

/// The whole-book batch a detail page started.
///
/// The batch outlives the page that asked for it: leaving the detail page must
/// not silently kill a download the user started with one tap. A page that
/// comes back attaches to the same batch instead of starting a second one, so
/// at most one whole-book batch is ever in flight. A finished batch is kept
/// until a page reports it or the next batch replaces it. An incomplete image
/// result remains available until the missing images are handled or replaced.
class WholeBookDownload {
  WholeBookDownload._();

  static ChapterDownload? _active;

  /// The batch in flight, or the one that finished most recently.
  static ChapterDownload? get active => _active;

  static Future<void> cancelAndWaitForBook(String bookId) async {
    final active = _active;
    if (active?.book.id == bookId) await active!.cancelAndWait();
  }

  static ChapterDownload start({
    required ChapterCache cache,
    required CachedBook book,
    required Future<String> Function(Chapter chapter) loader,
    required int startIndex,
    required int count,
    List<Chapter>? readingOrder,
    bool includeIllustrations = false,
  }) {
    // Only one whole-book batch at a time. The previous one is cancelled, not
    // disposed: a page still listening to it (the stack keeps the book the user
    // just left) has to be told the batch ended, or it would sit on a progress
    // readout that no longer moves. Cancelling reports it through the usual
    // terminal state, and the chapters it already wrote stay on disk.
    _active?.cancel();
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: loader,
      readingOrder: readingOrder,
    );
    _active = download;
    // The batch is fire-and-forget: its page (or the next one) reads progress
    // from the notifier instead of awaiting the future.
    // Pinned: a whole-book download is the user's own copy of the book, so the
    // cache's LRU budget must not truncate it or evict it later.
    unawaited(
      download.start(
        startIndex: startIndex,
        count: count,
        pin: true,
        includeIllustrations: includeIllustrations,
      ),
    );
    return download;
  }

  /// Drops [download] after completion if no illustrations need another pass.
  ///
  /// The finished batch is released, never disposed: pages call this from the
  /// notifier's own listener, and disposing a notifier while it is dispatching
  /// is an error. Nothing is left listening to a finished batch anyway.
  static void release(ChapterDownload download) {
    if (identical(_active, download) &&
        !download.value.running &&
        download.value.missingIllustrationChapters.isEmpty) {
      _active = null;
    }
  }
}

ChapterContent? _readCachedChapter(String? text, String title) {
  if (text == null) return null;
  try {
    final content = ChapterContent.fromCacheText(text);
    return content.withoutLeadingTitle(title).isEmpty ? null : content;
  } on FormatException {
    return null;
  }
}
