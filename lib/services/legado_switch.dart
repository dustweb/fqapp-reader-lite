import 'package:flutter/foundation.dart';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import 'chapter_cache_store.dart';
import 'chapter_text_formatter.dart';
import 'legado_book_service.dart';
import 'legado_candidates.dart';
import 'legado_reader_bridge.dart';
import 'legado_reader_catalogue.dart';
import 'legado_source_store.dart';
import 'legado_switch_bookmarks.dart';
import 'legado_switch_journal.dart';
import 'legado_webview_client.dart';
import 'library_store.dart';
import 'reader_history.dart';
import 'reader_mark_moves.dart';
import 'reader_source_anchor.dart';
import 'shelf_store.dart';

export 'legado_switch_bookmarks.dart' show matchingLegadoChapter;

class LegadoSwitchTarget {
  const LegadoSwitchTarget._(
    this._originalId,
    this._guard,
    this._originalPosition,
    this._originalChapters,
    this.source,
    this.book,
    this.chapters,
    this.index,
    this._sample,
    this._cacheToken,
    this.preview,
  );
  final String _originalId;
  final ReadingDataWriteGuard _guard;
  final Map<String, dynamic>? _originalPosition;
  final List<Chapter> _originalChapters;
  final LegadoBookSource source;
  final LegadoBookItem book;
  final List<LegadoChapterItem> chapters;
  final int index;
  final ReaderSourcePreview preview;
  // A switch can still be declined after the trial request. Keep the original
  // write fence so a cache clear during confirmation also wins.
  final String _sample;
  final ChapterCacheWriteToken _cacheToken;
}

class LegadoSwitch {
  LegadoSwitch({LegadoBookService? service})
    : service = service ?? LegadoBookService.instance;
  final LegadoBookService service;
  final _probes = <LegadoBackgroundProbe>{};
  int retainedBookmarks = 0;

  void cancelInspections() {
    for (final probe in _probes) {
      probe.cancel();
    }
  }

  Future<LegadoCandidateStats?> currentStats(
    LegadoBookSource source,
    LegadoBookItem book,
    List<LegadoChapterItem>? currentToc,
  ) async {
    final toc = currentToc ?? await service.cachedToc(source, book);
    if (toc == null || toc.isEmpty) return null;
    return LegadoCandidateStats.fromToc(toc);
  }

  // The detail route below a replaced reader must follow the new edition.
  static final changed =
      ValueNotifier<({String oldId, LegadoSwitchTarget target})?>(null);

  static void _validate(LegadoBookSource source) {
    final live = LegadoSourceStore.instance.findByUrl(source.sourceId);
    if (live == null ||
        !LegadoCandidates.readable(live) ||
        !identical(live, source)) {
      throw StateError('书源已更新或停用，请刷新后重试');
    }
  }

  /// Only request metadata and the directory. Preview failures leave the
  /// candidate selectable for foreground verification and the saved book intact.
  Future<LegadoCandidateStats> inspect(
    LegadoBookItem candidate, {
    required bool Function() isCurrent,
    bool refresh = false,
  }) async {
    final source = LegadoSourceStore.instance.findByUrl(candidate.sourceUrl);
    if (source == null) throw StateError('书源已删除');
    _validate(source);
    final probe = LegadoBackgroundProbe(
      () =>
          isCurrent() &&
          identical(
            LegadoSourceStore.instance.findByUrl(source.sourceId),
            source,
          ),
    );
    _probes.add(probe);
    try {
      return await LegadoBookService.withSession(
        source,
        () => probe.run(const Duration(seconds: 12), () async {
          probe.check();
          if (!refresh) {
            final cached = await service.cachedToc(source, candidate);
            probe.check();
            if (cached != null && cached.any((entry) => !entry.isVolume)) {
              return LegadoCandidateStats.fromToc(cached);
            }
          }
          final timer = Stopwatch()..start();
          final book = await service.bookInfo(source, candidate);
          probe.check();
          final chapters = refresh
              ? await service.refreshToc(source, book)
              : await service.toc(source, book);
          probe.check();
          final stats = LegadoCandidateStats.fromToc(
            chapters,
            elapsedMs: timer.elapsedMilliseconds,
          );
          if (stats.chapters == 0) throw StateError('目录为空');
          return stats;
        }),
      );
    } finally {
      _probes.remove(probe);
    }
  }

  Future<LegadoSwitchTarget?> prepare({
    required LegadoBookItem current,
    required LegadoBookItem candidate,
    Chapter? currentChapter,
    List<LegadoChapterItem>? currentToc,
    ReaderSourceAnchor? anchor,
    required Future<int?> Function(
      List<LegadoChapterItem> chapters,
      String? title,
      int index,
    )
    choose,
  }) async {
    final source = LegadoSourceStore.instance.findByUrl(candidate.sourceUrl);
    if (source == null || current.scopedBookId == candidate.scopedBookId) {
      throw StateError('请选择其他可用书源');
    }
    if (LegadoCandidates.conflicts(current, candidate)) {
      throw StateError('书名或作者不一致，无法换源');
    }
    _validate(source);
    if (ShelfStore.instance.containsItem(
      LegadoReaderBridge.toShelfMediaItem(source, candidate),
    )) {
      throw StateError('该版本已在书架，请从书架直接打开');
    }
    final guard = ReadingDataWriteGuard(LibraryStore.instance);
    final history = LibraryStore.instance.isInitialized
        ? await ReaderHistory(LibraryStore.instance).load(current.scopedBookId)
        : null;
    final id = currentChapter?.itemId ?? history?['chapterId'];
    String? title = currentChapter?.title;
    int fallback = (history?['episode'] as num?)?.toInt() ?? 0;
    String? previous, next;
    var list = currentToc != null
        ? LegadoReaderBridge.readerChaptersOf(currentToc)
        : const <Chapter>[];
    if (id != null) {
      // A failed first load may not have written a catalogue yet. The live
      // directory still disambiguates repeated headings by their neighbours.
      if (currentToc == null) {
        list =
            (await ChapterCacheStore.instance.savedCatalogue(
              current.scopedBookId,
            ))?.chapters ??
            const <Chapter>[];
      }
      final i = list.indexWhere((c) => c.itemId == id);
      // Some sources reuse a URL when a directory changes. Neighbours of
      // the old heading are not evidence for the chapter currently on screen.
      if (i >= 0 &&
          (title == null || chapterTitlesMatch(list[i].title, title))) {
        fallback = i;
        title ??= list[i].title;
        if (i > 0) previous = list[i - 1].title;
        if (i + 1 < list.length) next = list[i + 1].title;
        final offset = history?['textOffset'];
        if (currentChapter == null &&
            history?['positionVersion'] == 2 &&
            offset is int &&
            offset > 0) {
          final raw = await ChapterCacheStore.instance.read(
            bookId: current.scopedBookId,
            chapterId: list[i].itemId,
          );
          if (raw != null) {
            anchor = ReaderSourcePreview.anchorAt(
              title,
              ChapterContent.fromCacheText(raw),
              offset,
            );
          }
        }
      }
    }
    _validate(source);
    final token = ChapterCacheStore.instance.writeToken(candidate.scopedBookId);
    final (book, chapters) = await LegadoBookService.withSession(
      source,
      () async {
        _validate(source);
        final book = await service.bookInfo(source, candidate);
        _validate(source);
        if (book.scopedBookId != candidate.scopedBookId ||
            LegadoCandidates.conflicts(current, book)) {
          throw StateError('书籍详情与原书不符，无法换源');
        }
        return (book, await service.toc(source, book));
      },
    );
    _validate(source);
    final first = chapters.indexWhere((e) => !e.isVolume);
    if (first < 0) throw StateError('该书源没有可读章节');
    final same = LegadoCandidates.sameWork(current, book);
    int? index = same && title != null
        ? matchingLegadoChapter(chapters, title, previous: previous, next: next)
        : null;
    final matchedChapter = index != null;
    if (same && history == null && currentChapter == null) index = first;
    final positions = [
      for (var i = 0; i < chapters.length; i++)
        if (!chapters[i].isVolume) i,
    ];
    index ??= await choose(
      chapters,
      title,
      positions[fallback.clamp(0, positions.length - 1)],
    );
    if (index == null) return null;
    _validate(source);
    final selected = chapters[index];
    final text = await LegadoBookService.withSession(source, () {
      _validate(source);
      return service.content(source, book, selected);
    });
    if (text.rawText.trim().isEmpty ||
        (text.paragraphs.length == 1 &&
            chapterTitlesMatch(text.paragraphs.single, selected.title))) {
      throw StateError('目标章节正文为空');
    }
    _validate(source);
    return LegadoSwitchTarget._(
      current.scopedBookId,
      guard,
      history,
      list,
      source,
      book,
      chapters,
      index,
      text.rawText,
      token,
      ReaderSourcePreview(
        selected.title,
        text.rawText,
        anchor: matchedChapter ? anchor : null,
      ),
    );
  }

  /// Metadata and progress are made durable first. Keep the original shelf
  /// entry until the last step, never overwrite an already shelved edition.
  Future<void> commit(
    LegadoBookSource origin,
    LegadoBookItem current,
    LegadoSwitchTarget target, {
    Map<String, dynamic>? expectedProgress,
  }) => LegadoSwitchJournal.exclusive(() async {
    void validate() {
      _validate(target.source);
      if (!target._guard.canWriteHistory) throw StateError('阅读记录已清空，请重新换源');
      if (ChapterCacheStore.instance.wasClearedSince(target._cacheToken)) {
        throw StateError('目标缓存已清理，请重新试读');
      }
    }

    if (target._originalId != current.scopedBookId ||
        current.sourceUrl != origin.sourceId ||
        LegadoCandidates.conflicts(current, target.book)) {
      throw StateError('原书或作者已变化，请重新换源');
    }
    validate();
    final shelf = ShelfStore.instance;
    final before = LegadoReaderBridge.toShelfMediaItem(origin, current);
    final after = LegadoReaderBridge.toShelfMediaItem(
      target.source,
      target.book,
    );
    final old = shelf.recordOf(before);
    final same = LegadoCandidates.sameWork(current, target.book);
    final library = LibraryStore.instance;
    final history = ReaderHistory(library);
    final key = after.id;
    final sourcePosition = await history.load(before.id);
    final oldProgress = await history.load(key);
    if (!mapEquals(sourcePosition, target._originalPosition)) {
      throw StateError('原书阅读记录已变化，请重新换源');
    }
    if (!mapEquals(oldProgress, expectedProgress)) {
      throw StateError('目标阅读记录已变化，请重新换源');
    }
    final newChapters = LegadoReaderBridge.readerChaptersOf(target.chapters);
    final ch = target.chapters[target.index];
    final index = newChapters.indexWhere((c) => c.itemId == ch.chapterId);
    if (index < 0) throw StateError('未找到目标章节');
    _validate(target.source);
    if (shelf.containsItem(after)) throw StateError('目标版本已在书架中，请从书架直接打开');
    final saved = await LegadoReaderBridge.loadRememberedBook(before.id);
    final destination = await LegadoReaderBridge.loadRememberedBook(key);
    if ((saved != null &&
            (saved.scopedBookId != before.id ||
                LegadoCandidates.conflicts(current, saved))) ||
        (destination != null &&
            (destination.scopedBookId != key ||
                LegadoCandidates.conflicts(target.book, destination) ||
                LegadoCandidates.conflicts(current, destination)))) {
      throw StateError('书源的书籍资料已变化，请重新换源');
    }
    retainedBookmarks = 0;
    final plan = same
        ? await planLegadoBookmarks(
            from: before.id,
            to: after.id,
            originalChapters: target._originalChapters,
            chapters: target.chapters,
            sampleIndex: target.index,
            sample: target._sample,
          )
        : (moves: ReaderMarkMoves(), retained: 0);
    retainedBookmarks = plan.retained;
    validate();
    final cached = await LegadoReaderCatalogue.cacheVerifiedChapter(
      target.book,
      target.chapters,
      target.index,
      target._sample,
      target._cacheToken,
    );
    if (!cached) throw StateError('目标缓存已变化或保存失败，请检查剩余空间后重新试读');
    _validate(target.source);
    if (same &&
        (saved == null || !LegadoCandidates.sameWork(current, saved)) &&
        !await LegadoReaderBridge.rememberBook(origin, current)) {
      throw StateError('无法保存上个书源');
    }
    if (!await LegadoReaderBridge.rememberBook(target.source, target.book)) {
      throw StateError('无法保存新书源');
    }
    _validate(target.source);
    Map<String, dynamic>? progress;
    final preview = target.preview;
    if (sourcePosition != null ||
        oldProgress != null ||
        index > 0 ||
        preview.matchedParagraph != null) {
      final fraction = preview.sourceTextLength == 0
          ? 0.0
          : preview.textOffset / preview.sourceTextLength;
      progress = {
        'id': key,
        'bookId': key,
        'kind': 'book',
        'source': after.source,
        'contentId': key,
        'title': after.title,
        'author': after.author,
        // The shelf owns custom images. Keep history usable after a reset.
        'cover': after.cover,
        'chapterId': ch.chapterId,
        'episode': index,
        'chapterCount': newChapters.length,
        'position': 0.0,
        'positionVersion': 2,
        'maxScroll': 0.0,
        'textOffset': preview.textOffset,
        if (preview.matchedParagraph != null)
          'sourceTextLength': preview.sourceTextLength,
        'progress': (index + fraction) / newChapters.length,
        'time': DateTime.now().millisecondsSinceEpoch,
      };
    }
    await LegadoSwitchJournal.apply(
      before: before,
      after: after,
      old: old,
      sameWork: same,
      moves: plan.moves,
      original: sourcePosition,
      prior: oldProgress,
      progress: progress,
      validate: validate,
    );
    // Listeners consume the event synchronously. Release the complete TOC
    // and source rules once existing detail pages have followed the reader.
    changed.value = (oldId: current.scopedBookId, target: target);
    changed.value = null;
  });
}
