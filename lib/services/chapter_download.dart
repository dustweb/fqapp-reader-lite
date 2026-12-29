import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/media_item.dart';
import 'api_client.dart' show EmptyChapterException;
import 'app_log.dart';
import 'backend_transport.dart';
import 'chapter_cache_store.dart';
import 'chapter_illustration_download.dart';
import 'chapter_text_formatter.dart';
import 'request_gate.dart';
import 'wic_heif_decoder.dart';

typedef _ChapterPrefetch = ({ChapterContent? content, Object? error});

/// Only network loads can yield this result. A disk or catalogue failure must
/// always stop the download rather than turning into a list of missing bodies.
class _ChapterFetchFailure implements Exception {
  const _ChapterFetchFailure(this.reason);

  final String reason;
}

/// The real failure, in one short line fit for the download report.
///
/// The old batch reported every failure as a network problem. Keep the actual
/// cause instead: transport timeouts, the API's own message,
/// or at least the thrown type. URLs are stripped so an error that embeds a
/// request cannot leak query parameters into a snackbar or the log.
String _downloadFailureReason(Object error) {
  if (error is TimeoutException) return '请求超时';
  if (error is http.ClientException) return '网络请求失败';
  if (error is StateError) {
    final text = _oneLineFailure(error.message);
    return text.isEmpty ? '下载失败（StateError）' : text;
  }
  if (error is FormatException) return '返回数据解析失败';
  final text = _oneLineFailure(error.toString());
  if (text.isEmpty || text.startsWith('Instance of ')) {
    return '下载失败（${error.runtimeType}）';
  }
  return text;
}

String _oneLineFailure(String raw, {int limit = 160}) {
  var text = raw
      .replaceAll(RegExp(r'https?://\S+'), '<url>')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.length > limit) text = '${text.substring(0, limit)}…';
  return text;
}

/// Lifecycle state of a [ChapterDownload] batch.
enum ChapterDownloadStatus {
  idle,
  downloading,
  paused,
  completed,
  incomplete,
  failed,
  cancelled,
}

/// Progress of one chapter batch, in the shape both surfaces render: the
/// reader's cache panel and the detail page's download action.
@immutable
class ChapterDownloadState {
  const ChapterDownloadState({
    this.running = false,
    ChapterDownloadStatus? status,
    this.completed = 0,
    this.total = 0,
    this.incompleteImages = 0,
    this.missingTextChapters = const [],
    this.textFetchErrors = const {},
    this.missingIllustrationChapters = const [],
    this.message,
    this.errorReason,
  }) : status =
           status ??
           (running
               ? ChapterDownloadStatus.downloading
               : ChapterDownloadStatus.idle);

  final bool running;
  final ChapterDownloadStatus status;
  final int completed;
  final int total;

  /// Saved without fresh illustrations: one online view still refreshes them.
  final int incompleteImages;

  /// Missing bodies, in reading order. Unattempted chapters are excluded.
  final List<Chapter> missingTextChapters;

  /// A missing body without an entry here was successfully fetched but empty.
  final Map<String, String> textFetchErrors;

  String get missingTextSummary {
    final failures = textFetchErrors.length;
    final empty = missingTextChapters.length - failures;
    return [
      if (failures > 0) '$failures 章请求失败',
      if (empty > 0) '$empty 章正文为空',
    ].join('，');
  }

  /// Chapters whose explicitly downloaded illustrations are still incomplete.
  final List<Chapter> missingIllustrationChapters;

  /// Final report, pause notice, or stop notice. Null before the first batch
  /// and while one is still running.
  final String? message;

  /// Short failure cause when [status] is [ChapterDownloadStatus.failed].
  final String? errorReason;

  bool get paused => status == ChapterDownloadStatus.paused;
  bool get failed => status == ChapterDownloadStatus.failed;
  bool get incomplete => status == ChapterDownloadStatus.incomplete;
  bool get isCompleted => status == ChapterDownloadStatus.completed;
  bool get cancelled => status == ChapterDownloadStatus.cancelled;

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
/// Up to [_maxPrefetchedChapters] fetches run concurrently. Pinned text downloads
/// can buffer completed responses, but publication, progress and disk writes
/// remain ordered: a later response never overtakes the chapter before it.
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
    this.fetchGate,
    this.sourceGate,
    this.canSkipFetchError,
  }) : super(const ChapterDownloadState());

  final List<Chapter>? readingOrder;
  final ChapterCache cache;
  final CachedBook book;
  final Future<String> Function(Chapter chapter) loader;
  final RequestGate? fetchGate;
  final RequestGate? sourceGate;

  /// Opt in to keeping isolated request failures as retryable gaps. Other
  /// downloads still stop at the first non-empty-body error.
  final bool Function(Object error)? canSkipFetchError;
  BackendRequest? _queuedFetches;
  final void Function(Chapter chapter, String text)? onContentAvailable;

  static const _maxPrefetchedChapters = 3;
  // A slow chapter must not idle the other two requests. Bound completed
  // results too, so a stalled first response cannot buffer an entire book.
  static const _downloadWindow = _maxPrefetchedChapters * 4;

  int _job = 0;
  bool _disposed = false;
  http.Client? _imageClient;
  Future<void>? _running;
  List<Chapter> _batchChapters = const [];
  bool _batchPin = false;
  bool _batchIncludeIllustrations = false;
  bool _imagesOnly = false;
  int _batchJob = 0;
  // A skipped chapter advances the cursor but never counts as a saved chapter.
  int _batchCursor = 0;
  bool _recheckOnResume = false;

  bool get includeIllustrations => _batchIncludeIllustrations;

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
    return _launch(
      chapters,
      pin: pin,
      includeIllustrations: includeIllustrations,
    );
  }

  /// Keep the original totals and the other gaps when retrying just one.
  Future<void> retryMissingText([Chapter? chapter]) {
    if (!value.incomplete) return Future<void>.value();
    final gaps = value.missingTextChapters;
    return _launch(
      chapter == null
          ? gaps
          : gaps.where((c) => c.itemId == chapter.itemId).toList(),
      pin: _batchPin,
      includeIllustrations: _batchIncludeIllustrations,
      startOffset: 0,
    );
  }

  Future<void> retryMissingIllustrations() {
    if (!value.isCompleted && !value.incomplete) return Future<void>.value();
    return _launch(
      value.missingIllustrationChapters,
      pin: true,
      includeIllustrations: true,
      imagesOnly: true,
      startOffset: 0,
    );
  }

  /// Pauses a running batch without discarding saved chapters or batch context.
  void pause() {
    if (_disposed || !value.running) return;
    ++_job;
    _queuedFetches?.cancel();
    _imageClient?.close();
    _imageClient = null;
    final state = value;
    value = ChapterDownloadState(
      status: ChapterDownloadStatus.paused,
      completed: state.completed,
      total: state.total,
      incompleteImages: state.incompleteImages,
      missingTextChapters: state.missingTextChapters,
      textFetchErrors: state.textFetchErrors,
      missingIllustrationChapters: state.missingIllustrationChapters,
      message: '已暂停下载，已保存 ${state.completed}/${state.total} 章',
    );
  }

  Future<void> _continueBatch() => _launch(
    _batchChapters,
    pin: _batchPin,
    includeIllustrations: _batchIncludeIllustrations,
    imagesOnly: _imagesOnly,
    startOffset: _batchCursor,
  );

  Future<void> resume() {
    if (!value.paused) return Future<void>.value();
    if (_recheckOnResume) {
      // The persisted count is for display. Validate the actual contents and
      // pin cache hits before deciding what to fetch, including gaps in front
      // of the last successfully written chapter.
      _recheckOnResume = false;
      return _launch(_batchChapters, pin: true, includeIllustrations: false);
    }
    return _continueBatch();
  }

  Future<void> retry() {
    if (value.failed) return _continueBatch();
    if (value.incomplete) return retryMissingText();
    return retryMissingIllustrations();
  }

  Future<void> _launch(
    List<Chapter> chapters, {
    required bool pin,
    required bool includeIllustrations,
    bool imagesOnly = false,
    int? startOffset,
  }) {
    if (_disposed ||
        value.running ||
        (startOffset != null && chapters.isEmpty)) {
      return Future<void>.value();
    }
    final operation = _downloadChapters(
      chapters,
      pin: pin,
      includeIllustrations: includeIllustrations,
      imagesOnly: imagesOnly,
      startOffset: startOffset,
    );
    _running = operation;
    return operation.whenComplete(() {
      if (identical(_running, operation)) {
        _running = null;
        _queuedFetches?.cancel();
        _queuedFetches = null;
      }
    });
  }

  Future<void> _downloadChapters(
    List<Chapter> chapters, {
    required bool pin,
    required bool includeIllustrations,
    required bool imagesOnly,
    required int? startOffset,
  }) async {
    final job = ++_job;
    if (fetchGate != null || sourceGate != null) {
      _queuedFetches = BackendRequest();
    }
    _batchJob = job;
    final prior = startOffset == null ? null : value;
    final offset = startOffset ?? 0;
    _batchCursor = offset;
    _batchChapters = chapters;
    _batchPin = pin;
    _batchIncludeIllustrations = includeIllustrations;
    _imagesOnly = imagesOnly;
    final writeFence = cache is ChapterCacheWriteFence
        ? cache as ChapterCacheWriteFence
        : null;
    final writeToken = writeFence?.writeToken(book.id);
    final total = prior?.total ?? chapters.length;
    var completed = prior?.completed ?? 0;
    var unrefreshedImages = prior?.incompleteImages ?? 0;
    var heifUnsupported = false;
    final offline = includeIllustrations && cache is ChapterCacheStore
        ? cache as ChapterCacheStore
        : null;
    final missingText = <String, Chapter>{
      if (prior != null)
        for (final chapter in prior.missingTextChapters)
          chapter.itemId: chapter,
    };
    var textErrors = prior?.textFetchErrors ?? const <String, String>{};
    var consecutiveFailures = 0;
    void clearFetchError(Chapter chapter) {
      consecutiveFailures = 0;
      if (textErrors.containsKey(chapter.itemId)) {
        textErrors = Map.unmodifiable(
          Map.of(textErrors)..remove(chapter.itemId),
        );
      }
    }

    final missing = <String, Chapter>{
      if (prior != null)
        for (final chapter in prior.missingIllustrationChapters)
          chapter.itemId: chapter,
    };
    int incompleteImages() =>
        offline == null ? unrefreshedImages : missing.length;
    ChapterDownloadState snapshot({
      required ChapterDownloadStatus status,
      String? message,
      String? errorReason,
    }) => ChapterDownloadState(
      running: status == ChapterDownloadStatus.downloading,
      status: status,
      completed: completed,
      total: total,
      missingTextChapters: List.unmodifiable(missingText.values),
      textFetchErrors: textErrors,
      incompleteImages: incompleteImages(),
      missingIllustrationChapters: List.unmodifiable(missing.values),
      message: message,
      errorReason: errorReason,
    );

    http.Client? imageClient;
    Chapter? activeChapter;
    value = snapshot(status: ChapterDownloadStatus.downloading);
    try {
      if (offline != null) _imageClient = imageClient = http.Client();
      if (!imagesOnly) {
        if (writeFence != null && writeToken != null) {
          final saved = await writeFence.saveBookIfCurrent(
            book,
            token: writeToken,
          );
          if (!saved) {
            if (_alive(job)) {
              value = snapshot(
                status: ChapterDownloadStatus.failed,
                message: '缓存正在清理，下载未开始',
                errorReason: '缓存正在清理，下载未开始',
              );
            }
            return;
          }
        } else {
          await cache.saveBook(book);
        }
      }
      if (!_alive(job)) return;

      final store = cache;
      // Reader callbacks and offline images need per-chapter publication.
      final batchText =
          pin && !includeIllustrations && onContentAvailable == null;
      final batchStore = batchText && store is ChapterCacheStore ? store : null;
      final window = batchStore != null
          ? _downloadWindow
          : _maxPrefetchedChapters;
      final ready = <int, ChapterContent>{};
      final prefetched = <Future<_ChapterPrefetch>>[];
      var nextPrefetch = offset;
      var fetching = 0;
      var pendingErrors = 0;
      Completer<void>? pendingRefresh;
      void fillWindow() {
        while (pendingErrors == 0 &&
            _alive(job) &&
            nextPrefetch < chapters.length &&
            fetching < _maxPrefetchedChapters &&
            prefetched.length < window) {
          final slot = nextPrefetch++;
          fetching++;
          final request = _prefetch(
            job,
            chapters[slot],
            offline,
            cachedOnly: imagesOnly,
          );
          prefetched.add(
            request.then((result) {
              fetching--;
              final waiter = pendingRefresh;
              if (waiter != null) {
                // Transfer the released slot to the ordered cache refresh
                // before refilling the speculative window.
                pendingRefresh = null;
                fetching++;
                waiter.complete();
              }
              if (batchStore != null && _alive(job)) {
                if (result.error != null) pendingErrors++;
                if (result.content case final content?) ready[slot] = content;
                fillWindow();
              }
              return result;
            }),
          );
        }
      }

      fillWindow();
      for (var index = offset; index < chapters.length; index++) {
        if (!_alive(job)) return;
        final chapter = chapters[index];
        activeChapter = chapter;
        final ahead = await prefetched.first;
        if (!_alive(job)) return;
        // Only group consecutive new downloads already available. Never wait
        // for a slower neighbour or skip a cache hit, refresh or failure.
        if (batchStore != null &&
            writeToken != null &&
            ready.containsKey(index + 1)) {
          final entries = <({Chapter chapter, String text})>[];
          for (var i = index; i < chapters.length; i++) {
            final content = ready[i];
            if (content == null || content.needsImageRefresh()) break;
            entries.add((chapter: chapters[i], text: content.toCacheText()));
          }
          if (entries.length > 1) {
            final saved = await batchStore.tryWriteNewDownloads(
              token: writeToken,
              entries: entries,
              isActive: () => _alive(job),
            );
            void recordBatch() {
              for (final entry in entries) {
                clearFetchError(entry.chapter);
                missingText.remove(entry.chapter.itemId);
              }
              completed += entries.length;
              _batchCursor = index + entries.length;
            }

            if (!_alive(job)) {
              // A catalogue listener may pause/cancel after commit but
              // before this future resumes. Never publish into a new batch.
              if (saved &&
                  !_disposed &&
                  _batchJob == job &&
                  (value.paused ||
                      value.status == ChapterDownloadStatus.cancelled)) {
                recordBatch();
                value = snapshot(
                  status: value.status,
                  message: value.paused
                      ? '已暂停下载，已保存 $completed/$total 章'
                      : value.message,
                );
              }
              return;
            }
            if (saved) {
              prefetched.removeRange(0, entries.length);
              for (var i = 0; i < entries.length; i++) {
                ready.remove(index + i);
              }
              recordBatch();
              index += entries.length - 1;
              value = snapshot(status: ChapterDownloadStatus.downloading);
              fillWindow();
              continue;
            }
          }
        }
        prefetched.removeAt(0);
        ready.remove(index);
        if (batchStore != null && ahead.error != null) pendingErrors--;

        // Earlier writes may have evicted the cache observed by the prefetch.
        // Re-read at the ordered commit point before publishing anything.
        final cached = await cache.read(
          bookId: book.id,
          chapterId: chapter.itemId,
        );
        if (!_alive(job)) return;
        var previous = _readCachedChapter(cached, chapter.title);
        // A user may have cleared this chapter after the original download.
        if (imagesOnly && previous == null) {
          missing.remove(chapter.itemId);
          _batchCursor = index + 1;
          value = snapshot(status: ChapterDownloadStatus.downloading);
          if (_alive(job)) fillWindow();
          continue;
        }
        final error = ahead.error;
        var gap =
            error is EmptyChapterException || error is _ChapterFetchFailure;
        var failure = error is _ChapterFetchFailure ? error : null;
        // The reader may have saved a complete chapter while this request
        // was failing. Use the same cache hit we would accept at prefetch.
        if (error != null &&
            !gap &&
            (previous == null ||
                (offline == null && previous.needsImageRefresh()))) {
          throw error;
        }
        final refresh =
            ahead.content == null &&
            error == null &&
            await _needsRefresh(previous, chapter, offline);
        if (!_alive(job)) return;

        var fetched = ahead.content;
        if (refresh) {
          // A prefetched cache hit no longer covers this chapter. Fetch again
          // instead of restoring the stale snapshot that was evicted.
          if (fetching >= _maxPrefetchedChapters) {
            final slot = pendingRefresh = Completer<void>();
            await slot.future;
            if (!_alive(job)) return;
          } else {
            fetching++;
          }
          try {
            fetched = await _fetch(chapter);
          } on EmptyChapterException {
            // Check for a concurrent reader save before recording a gap.
            gap = true;
          } on _ChapterFetchFailure catch (error) {
            gap = true;
            failure = error;
          } finally {
            fetching--;
          }
          if (!_alive(job)) return;
          // A reader refresh may have completed while this fallback fetched.
          final latest = await cache.read(
            bookId: book.id,
            chapterId: chapter.itemId,
          );
          if (!_alive(job)) return;
          previous = _readCachedChapter(latest, chapter.title);
        }
        if (gap && previous == null) {
          if (failure != null) {
            consecutiveFailures++;
            // A full prefetch window of consecutive request failures suggests
            // an unavailable site. Resume at the first failure of that run.
            if (consecutiveFailures >= _maxPrefetchedChapters &&
                index + 1 < chapters.length) {
              _batchCursor = index + 1 - consecutiveFailures;
              throw StateError(
                '连续 $consecutiveFailures 章请求失败，已停止。原因：${failure.reason}',
              );
            }
            textErrors = Map.unmodifiable({
              ...textErrors,
              chapter.itemId: failure.reason,
            });
          } else {
            clearFetchError(chapter);
          }
          missingText[chapter.itemId] = chapter;
          _batchCursor = index + 1;
          value = snapshot(status: ChapterDownloadStatus.downloading);
          fillWindow();
          continue;
        }
        final content = fetched?.preferCompleteCache(previous) ?? previous!;
        final shouldWrite = !identical(content, previous);
        final cachedText = content.toCacheText();
        // Publish before queuing the disk write so older reader requests can
        // no longer queue a stale write behind it.
        if (shouldWrite || !imagesOnly) {
          onContentAvailable?.call(chapter, cachedText);
        }
        if (!_alive(job)) return;
        if (shouldWrite || (!imagesOnly && (pin || offline != null))) {
          if (writeFence != null && writeToken != null) {
            final saved = await writeFence.writeIfCurrent(
              token: writeToken,
              bookId: book.id,
              chapterId: chapter.itemId,
              title: chapter.title,
              text: cachedText,
              pinned: pin || offline != null,
            );
            if (!saved && batchStore != null) {
              throw StateError('缓存已清理，下载已停止');
            }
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
          value = snapshot(status: ChapterDownloadStatus.downloading);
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
        if (!imagesOnly) {
          clearFetchError(chapter);
          missingText.remove(chapter.itemId);
          completed++;
        }
        _batchCursor = index + 1;
        if (offline == null) {
          if (!imagesReady) unrefreshedImages++;
        } else if (imagesReady) {
          missing.remove(chapter.itemId);
        } else {
          missing[chapter.itemId] = chapter;
        }
        value = snapshot(status: ChapterDownloadStatus.downloading);
        if (_alive(job)) fillWindow();
      }
      if (!_alive(job)) return;
      final remaining = incompleteImages();
      if (missingText.isNotEmpty) {
        final summary = value.missingTextSummary;
        value = snapshot(
          status: ChapterDownloadStatus.incomplete,
          message:
              '已保存 $completed/$total 章，$summary，可单独补下载'
              '${remaining == 0 ? '' : '，另有 $remaining 章插图未下载完'}',
        );
        return;
      }
      value = snapshot(
        status: ChapterDownloadStatus.completed,
        message: imagesOnly
            ? (remaining == 0 ? '缺图补下载完成' : '补下载结束，还有 $remaining 章缺图')
            : offline != null
            ? (remaining == 0
                  ? '正文和插图已下载，可离线阅读'
                  : heifUnsupported
                  ? '已保存 $completed 章正文，其中 $remaining 章含 HEIF 插图未下载，请在 Microsoft Store 安装 HEIF 与 HEVC 扩展后重试'
                  : '已保存 $completed 章正文，其中 $remaining 章的插图未下载完，可联网重试')
            : (remaining == 0
                  ? '缓存完成，可从书架的离线缓存入口继续阅读'
                  : '已保存 $completed/$total 章，其中 $remaining 章插图未更新，联网后可重试'),
      );
    } catch (error, stack) {
      if (!_alive(job)) return;
      // Fence already-started prefetches before reporting the ordered failure.
      // Their futures capture errors, so results no longer consumed are inert.
      ++_job;
      _queuedFetches?.cancel();
      final reason = _downloadFailureReason(error);
      AppLog.e(
        'chapter-download',
        '整书缓存中断 book=${book.id} '
            'chapter=${activeChapter?.itemId ?? '-'} '
            'completed=$completed/$total '
            'type=${error.runtimeType} reason=${_oneLineFailure(error.toString())}',
        stack: stack,
      );
      value = snapshot(
        status: ChapterDownloadStatus.failed,
        errorReason: reason,
        message: imagesOnly
            ? '补下载未完成，已保存 $completed/$total 章。原因：$reason'
            : '缓存未完成，已保存 $completed/$total 章。原因：$reason',
      );
    } finally {
      imageClient?.close();
      if (identical(_imageClient, imageClient)) _imageClient = null;
    }
  }

  /// Stops the running or paused batch. Chapters already written stay on disk.
  void cancel() {
    ++_job;
    _queuedFetches?.cancel();
    _imageClient?.close();
    _imageClient = null;
    final state = value;
    value = ChapterDownloadState(
      status: ChapterDownloadStatus.cancelled,
      completed: state.completed,
      total: state.total,
      incompleteImages: state.incompleteImages,
      missingTextChapters: state.missingTextChapters,
      textFetchErrors: state.textFetchErrors,
      missingIllustrationChapters: state.missingIllustrationChapters,
      message: '已停止缓存，已保存的章节会保留',
    );
  }

  Future<void> cancelAndWait() async {
    final running = _running;
    if (value.running || value.paused) cancel();
    await running;
  }

  @override
  void dispose() {
    _disposed = true;
    ++_job;
    _queuedFetches?.cancel();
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
    final request = _queuedFetches;
    // Only time out the consumer. A loader can still be fetching pages after
    // the deadline, so both gates must keep their slots until it settles.
    final deadline = Completer<String>();
    Timer? timer;
    Future<String> load() {
      if (request?.isCancelled == true) throw BackendRequestAborted('缓存已停止');
      timer = Timer(const Duration(seconds: 30), () {
        deadline.completeError(TimeoutException('请求超时'));
      });
      return loader(chapter);
    }

    Future<String> fetch() =>
        fetchGate?.run(book.id, share: false, request: request, send: load) ??
        load();
    // Wait for a stateful source before taking a shared network slot.
    late final String text;
    try {
      final flight =
          sourceGate?.run(
            book.id,
            share: false,
            request: request,
            send: fetch,
          ) ??
          fetch();
      text = await Future.any([flight, deadline.future]);
    } catch (error) {
      if (request?.isCancelled != true &&
          canSkipFetchError?.call(error) == true) {
        throw _ChapterFetchFailure(_downloadFailureReason(error));
      }
      rethrow;
    } finally {
      timer?.cancel();
    }
    final fetched = ChapterContent.isStructuredCache(text)
        ? ChapterContent.fromCacheText(text)
        : ChapterContent.fromPlainText(text, illustrationsChecked: false);
    if (fetched.withoutLeadingTitle(chapter.title).isEmpty) {
      throw const EmptyChapterException();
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
/// at most one batch per book is ever in flight. A finished batch is kept
/// until a page reports it or the next batch replaces it. An incomplete
/// result remains available until the gaps are handled or replaced.
class WholeBookDownload {
  WholeBookDownload._();

  static const _maxRetainedTasks = 20;
  // Each book prefetches three chapters. Bound the total even when many
  // different books are started together, without throttling reader loads.
  static RequestGate _fetchGate = RequestGate(maxConcurrent: 6);

  static ChapterDownload? _active;
  static final List<ChapterDownload> _tasks = [];
  static final Map<ChapterDownload, VoidCallback> _listeners = {};

  /// Bumped whenever any tracked whole-book batch starts, updates, pauses,
  /// finishes, fails, cancels, or is dismissed.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// Legacy view of the most recent batch. Use [taskForBook] for actions.
  static ChapterDownload? get active {
    final latest = _active;
    if (latest != null && (latest.value.running || latest.value.paused)) {
      return latest;
    }
    return _tasks.where((t) => t.value.running || t.value.paused).firstOrNull ??
        latest;
  }

  /// Active, paused, and recent completed/failed whole-book batches (newest first).
  static List<ChapterDownload> get tasks => List.unmodifiable(_tasks);

  static ChapterDownload? taskForBook(String bookId) {
    for (final task in _tasks) {
      if (task.book.id == bookId) return task;
    }
    return null;
  }

  static void _notify() => changes.value++;

  static void _detach(ChapterDownload download) {
    final listener = _listeners.remove(download);
    if (listener != null) download.removeListener(listener);
  }

  static void _trimFinished() {
    while (_tasks.length > _maxRetainedTasks) {
      final index = _tasks.lastIndexWhere(
        (task) =>
            !task.value.running &&
            !task.value.paused &&
            task.value.status != ChapterDownloadStatus.idle,
      );
      if (index < 0) break;
      final removed = _tasks.removeAt(index);
      if (identical(_active, removed)) _active = null;
      _detach(removed);
    }
  }

  static void _track(ChapterDownload download) {
    for (var i = _tasks.length - 1; i >= 0; i--) {
      if (_tasks[i].book.id == download.book.id) {
        _detach(_tasks.removeAt(i));
      }
    }
    _tasks.insert(0, download);
    void listener() {
      // Cancelled batches drop out of the task queue so explicit cancellation
      // leaves only saved chapters in the cached inventory.
      if (download.value.cancelled) {
        if (_tasks.remove(download)) _detach(download);
        if (identical(_active, download)) _active = null;
      }
      if (!download.value.running) _trimFinished();
      _notify();
    }

    _listeners[download] = listener;
    download.addListener(listener);
    _trimFinished();
  }

  static Future<void> cancelAndWaitForBook(String bookId) async {
    final task = taskForBook(bookId);
    if (task == null) return;
    final stopped = task.cancelAndWait();
    if (identical(_active, task)) _active = null;
    _detach(task);
    _tasks.remove(task);
    _notify();
    await stopped;
  }

  static Future<void> cancelAndClearAll() async {
    // Signal every batch before awaiting any of their in-flight requests.
    final books = _tasks.map((task) => task.book.id).toList(growable: false);
    await Future.wait(books.map(cancelAndWaitForBook));
  }

  static ChapterDownload start({
    required ChapterCache cache,
    required CachedBook book,
    required Future<String> Function(Chapter chapter) loader,
    required int startIndex,
    required int count,
    List<Chapter>? readingOrder,
    RequestGate? sourceGate,
    bool Function(Object error)? canSkipFetchError,
    bool includeIllustrations = false,
  }) {
    final previous = taskForBook(book.id);
    if (previous != null && (previous.value.running || previous.value.paused)) {
      return previous;
    }
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: loader,
      readingOrder: readingOrder,
      fetchGate: _fetchGate,
      sourceGate: sourceGate,
      canSkipFetchError: canSkipFetchError,
    );
    _active = download;
    _track(download);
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

  /// Recreate a user-initiated text batch without starting any network work.
  static ChapterDownload? restorePaused({
    required ChapterCache cache,
    required CachedBook book,
    required List<Chapter> targets,
    required int cachedCount,
    required Future<String> Function(Chapter chapter) loader,
    required bool Function(Object error) canSkipFetchError,
  }) {
    if (targets.isEmpty || taskForBook(book.id) != null) return null;
    final task =
        ChapterDownload(
            cache: cache,
            book: book,
            loader: loader,
            fetchGate: _fetchGate,
            canSkipFetchError: canSkipFetchError,
          )
          .._batchChapters = List.unmodifiable(targets)
          .._recheckOnResume = true
          ..value = ChapterDownloadState(
            status: ChapterDownloadStatus.paused,
            completed: cachedCount,
            total: targets.length,
            message: '已恢复上次任务，已缓存 $cachedCount/${targets.length} 章，点击继续',
          );
    _track(task);
    _notify();
    return task;
  }

  static void pause(String bookId) {
    final task = taskForBook(bookId);
    if (task == null || !task.value.running) return;
    task.pause();
  }

  static Future<void> resume(String bookId) async {
    final task = taskForBook(bookId);
    if (task == null || !task.value.paused) return;
    _active = task;
    _notify();
    unawaited(task.resume());
  }

  static Future<void> retry(String bookId, {Chapter? chapter}) async {
    final task = taskForBook(bookId);
    if (task == null || task.value.running || task.value.paused) return;
    final state = task.value;
    if (chapter != null &&
        (!state.incomplete ||
            !state.missingTextChapters.any(
              (c) => c.itemId == chapter.itemId,
            ))) {
      return;
    }
    if (!state.failed &&
        !state.incomplete &&
        state.missingIllustrationChapters.isEmpty) {
      return;
    }
    _active = task;
    _notify();
    unawaited(chapter == null ? task.retry() : task.retryMissingText(chapter));
  }

  static Future<void> cancel(String bookId) => cancelAndWaitForBook(bookId);

  static void dismiss(String bookId) {
    final task = taskForBook(bookId);
    if (task == null || task.value.running || task.value.paused) return;
    _detach(task);
    _tasks.remove(task);
    if (identical(_active, task)) _active = null;
    _notify();
  }

  static void clearFinished() {
    var removed = false;
    for (var i = _tasks.length - 1; i >= 0; i--) {
      final task = _tasks[i];
      if (!task.value.running && !task.value.paused) {
        _detach(_tasks.removeAt(i));
        if (identical(_active, task)) _active = null;
        removed = true;
      }
    }
    if (removed) _notify();
  }

  /// Drops [download] after completion if no chapters need another pass.
  ///
  /// The finished batch is released, never disposed: pages call this from the
  /// notifier's own listener, and disposing a notifier while it is dispatching
  /// is an error. Recent completed/failed batches remain in [tasks] so the
  /// download management screen can display their status and offer retry.
  static void release(ChapterDownload download) {
    if (identical(_active, download) &&
        !download.value.running &&
        !download.value.paused &&
        download.value.missingTextChapters.isEmpty &&
        download.value.missingIllustrationChapters.isEmpty) {
      _active = null;
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _active = null;
    _fetchGate = RequestGate(maxConcurrent: 6);
    for (final task in _tasks.toList(growable: false)) {
      _detach(task);
      if (task.value.running || task.value.paused) task.cancel();
    }
    _tasks.clear();
    _notify();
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
