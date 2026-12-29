part of '../reader_page.dart';

final _tocWordSpacePattern = RegExp(r'[\s\u200B-\u200F\uFEFF]');

extension _ReaderToc on _ReaderPageState {
  ({List<Chapter> chapters, String id}) _readerOrderFor(String id) {
    final ordered = ReaderChapterOrder.instance.chapters(
      widget.bookId,
      _sourceChapters,
    );
    return _epubDocument?.readingOrder(ordered, id) ??
        (chapters: ordered, id: id);
  }

  Future<void> _initializeChapterOrder() async {
    final chapterId = _chapter.itemId;
    try {
      final order = ReaderChapterOrder.instance;
      await order.load();
      // The EPUB metadata determines which physical sections are readable.
      // Resolve it before the very first fetch, including a saved separator.
      if (ImportedBookStore.isLocalBookId(widget.bookId)) {
        await _preferencesFuture;
      }
      if (!mounted) return;
      _unsubscribeChapterOrder = order.subscribe(
        widget.bookId,
        _applyChapterOrder,
      );
      _setState(() {
        final reading = _readerOrderFor(chapterId);
        _chapters = reading.chapters;
        _index = order.indexOfChapter(_chapters, reading.id, fallback: _index);
      });
      await _load();
    } catch (error) {
      if (mounted) {
        _setState(() {
          _loading = false;
          _error = '目录顺序加载失败：$error';
        });
      }
    }
  }

  Future<void> _applyChapterOrder() async {
    await _chapterNavigationCompletion?.future;
    if (!mounted || _chapters.isEmpty) return;
    ++_chapterOrderRevision;
    _changingChapter = true;
    final completion = _chapterNavigationCompletion = Completer<void>();
    try {
      _stopAutoTurn();
      _pauseListenFollow();
      _finishChapterPreview();
      _captureScrollProgress(updateTextOffset: true);
      final joined = _joined ? _joinedKey.currentState?.position : null;
      final activeIndex = joined?.index ?? _index;
      final activeChapter =
          _chapters[activeIndex.clamp(0, _chapters.length - 1)];
      final activeLayout = joined?.chapter.layout ?? _chapterLayout;
      final chapterId = activeChapter.itemId;
      Map<String, dynamic>? saved;
      try {
        saved = await _history.load(widget.bookId);
      } catch (_) {}
      if (!mounted) return;
      final anchor = <String, dynamic>{
        if (saved?['chapterId'] == chapterId) ...?saved,
        'chapterId': chapterId,
        'positionVersion': 2,
        if (activeLayout != null)
          'textOffset': activeLayout.sourceOffsetForDisplay(_textOffset),
        'position': _lastPosition,
        'maxScroll': _lastMaxScroll,
      };
      _settleReadTime();
      await _persistProgress();
      if (!mounted) return;
      final chapters = _readerOrderFor(chapterId).chapters;
      if (chapters.isEmpty) return;
      final matched = chapters.indexWhere((c) => c.itemId == chapterId);
      final next = matched < 0
          ? activeIndex.clamp(0, chapters.length - 1)
          : matched;
      final retainLayout =
          matched >= 0 &&
          !_joined &&
          activeLayout != null &&
          chapters[next].title == activeChapter.title &&
          chapters[next].version == activeChapter.version;
      ++_readerNavigationGeneration;
      AiReadingController.instance.cancelPrefetch();
      _closeSelectionBar(clearSelection: true);
      _setState(() {
        if (matched < 0) _desktopComments = null;
        _chapters = chapters;
        _index = next;
        // A reversal can leave the middle chapter at its old index while
        // swapping both neighbours. Invalidate pending projections as well.
        if (_nativeEpub) {
          ++_epubWindowGeneration;
          _epubPreparedChapters.clear();
          _epubProjectionLayout = null;
        }
        // Joined scroll caches use numeric indices; recreate them after remapping.
        _joinedKey = GlobalKey<ReaderJoinedScrollState>();
      });
      // Do not sample the old joined-scroll state against the newly ordered list.
      if (matched >= 0) {
        final source = (anchor['textOffset'] as int?) ?? 0;
        final entry = _epubEntryAt(chapterId, source);
        await _history.save({
          ...?saved,
          ...anchor,
          'id': widget.bookId,
          'bookId': widget.bookId,
          'kind': 'book',
          'title': widget.title,
          'cover': widget.cover,
          'episode': next,
          'chapterCount': chapters.length,
          if (entry != null) ..._epubOutline!.history(entry),
          'progress': entry != null
              ? _epubOutline!.progress(
                  entry,
                  chapterId,
                  source,
                  activeLayout?.sourceTextLength ?? 0,
                )
              : (next +
                        (activeLayout == null ||
                                activeLayout.sourceTextLength == 0
                            ? 0
                            : (anchor['textOffset'] as int? ?? 0) /
                                  activeLayout.sourceTextLength)) /
                    chapters.length,
          'time': DateTime.now().millisecondsSinceEpoch,
        });
      }
      // An unchanged loaded chapter keeps its exact scroll/page position.
      // Reloading through a text anchor would snap a partial line to its top.
      if (mounted && !retainLayout) {
        await _load(restorePosition: matched >= 0 ? anchor : null);
      }
    } finally {
      _changingChapter = false;
      _chapterNavigationCompletion = null;
      completion.complete();
    }
  }

  Future<int?> _cachedTocWordCount(Chapter chapter) async {
    if (chapter.wordCount != null) return chapter.wordCount;
    final remembered = _tocWordCounts[chapter.itemId];
    if (remembered != null) return remembered;
    var text = _chapterCache[chapter.itemId];
    if (text == null && ImportedBookStore.isLocalBookId(widget.bookId)) {
      text = await ImportedBookStore.instance.chapterText(
        widget.bookId,
        chapter.itemId,
      );
    }
    text ??= await _diskCache.read(
      bookId: widget.bookId,
      chapterId: chapter.itemId,
    );
    if (text == null) return null;
    final content = ChapterContent.fromCacheText(
      text,
    ).withoutLeadingTitle(chapter.title);
    if (content.isEmpty) return null;
    final count = content.blocks
        .where(
          (block) =>
              block is! ChapterImage &&
              !(block is ChapterParagraph && block.isImageCaption),
        )
        .map((block) => block.readerText)
        .join('\n')
        .replaceAll(_tocWordSpacePattern, '')
        .length;
    _tocWordCounts[chapter.itemId] = count;
    final cache = _diskCache;
    if (cache is ChapterCacheStore) {
      await cache.rememberWordCount(widget.bookId, chapter.itemId, count);
    }
    return count;
  }

  Widget _tocContent({
    required bool embedded,
    Set<String> cachedIds = const {},
    List<AiChapterCheckStatus> statuses = const [],
    ValueChanged<String>? onChapter,
    ValueChanged<ReaderEpubNavigationNode>? onEpubNavigation,
    ValueChanged<ReaderBookmark>? onBookmark,
    VoidCallback? onUnderlines,
    VoidCallback? onClose,
  }) => ReaderDirectorySheet(
    menuSettings: _menuSettings,
    chapters: _chapters,
    currentIndex: _index,
    cachedIds: cachedIds,
    bookId: widget.bookId,
    title: widget.title,
    author: _shelfEntry.author,
    cover: widget.cover,
    aiStatuses: statuses,
    aiController: AiReadingController.instance,
    preset: _effectivePreset,
    embedded: embedded,
    dockPin: embedded ? _desktopPin(directory: true) : null,
    reverseToc: ReaderChapterOrder.instance.isReversed(widget.bookId),
    onReverseToc: (value) =>
        ReaderChapterOrder.instance.setReversed(widget.bookId, value),
    onChapterSelected: onChapter ?? (id) => unawaited(_jumpToChapterId(id)),
    onBookmarkSelected:
        onBookmark ?? (mark) => unawaited(_openTocBookmark(mark)),
    onBrowseUnderlines: onUnderlines ?? () => unawaited(_openBookUnderlines()),
    onClose: onClose,
    bookmarkStore: _bookmarkStore,
    replacementStore: _replacementStore,
    replacementEngine: widget.replacementEngine,
    cachedWordCount: _cachedTocWordCount,
    onResplitToc: _isLocalTxtBook
        ? () => unawaited(_openTxtTocResplit())
        : null,
    epubOutline: _epubOutline,
    currentEpubEntry: _currentEpubEntry,
    epubNavigation:
        _epubOutline?.roots ??
        (_nativeEpub && _epubDocument!.placeholders.isEmpty
            ? _epubDocument?.navigation
            : null) ??
        const [],
    onEpubNavigationSelected:
        onEpubNavigation ?? (entry) => unawaited(_openEpubNavigation(entry)),
    canExportOriginalTxt: _isLocalTxtBook,
  );

  Future<void> _openTxtTocResplit() async {
    if (!_isLocalTxtBook || _changingChapter) return;
    final choice = await showTxtTocResplitSheet(
      context: context,
      bookId: widget.bookId,
      preset: _effectivePreset,
    );
    if (!mounted || choice == null) return;
    _changingChapter = true;
    _replacementCancellation?.cancel();
    try {
      _stopAutoTurn();
      _pauseListenFollow();
      _finishChapterPreview();
      _captureScrollProgress(updateTextOffset: true);
      final activeLayout = _chapterLayout;
      final currentSourceOffset = activeLayout != null
          ? activeLayout.sourceOffsetForDisplay(_textOffset)
          : _textOffset;
      final currentSourceIdx = _sourceChapters.indexWhere(
        (c) => c.itemId == _chapter.itemId,
      );
      await AudioPlaybackScope.stopSystemTtsForBook(context, widget.bookId);
      final res = await LocalTxtResplitter.resplit(
        bookId: widget.bookId,
        rule: choice.rule,
        customPattern: choice.customPattern,
        currentChapterIndex: currentSourceIdx >= 0 ? currentSourceIdx : 0,
        currentTextOffset: currentSourceOffset,
        readerStore: _readerStore,
        bookmarkStore: _bookmarkStore,
        underlineStore: widget.underlineStore,
      );
      if (!mounted) return;
      final order = ReaderChapterOrder.instance;
      final ordered = order.chapters(widget.bookId, res.book.chapters);
      final targetChapterId = res.book.chapters[res.newChapterIndex].itemId;
      final nextIndex = order.indexOfChapter(ordered, targetChapterId);
      _chapterCache.clear();
      _chapterRequests.clear();
      _chapterCacheRevisions.clear();
      _tocWordCounts.clear();
      _ideasCache.clear();
      _underlineCache.clear();
      _tocCachedIdsFuture = null;
      _tocAiStatusesFuture = null;
      _catalogFuture = null;
      _joinedKey = GlobalKey<ReaderJoinedScrollState>();
      ++_chapterOrderRevision;
      ++_readerNavigationGeneration;
      _setState(() {
        _sourceChapters = res.book.chapters;
        _chapters = ordered;
        _desktopComments = null;
        _resetDesktopNavigation();
        _index = nextIndex;
        _setControlsVisible(false);
      });
      await _load(
        restorePosition: {
          'chapterId': targetChapterId,
          'positionVersion': 2,
          'textOffset': res.newTextOffset,
        },
      );
      if (mounted) {
        final extra = <String>[
          if (res.migratedBookmarks > 0) '迁移 ${res.migratedBookmarks} 个书签',
          if (res.migratedUnderlines > 0) '迁移 ${res.migratedUnderlines} 处划线',
        ];
        _showMessage(
          '重切完成：共 ${res.book.chapters.length} 章'
          '${extra.isEmpty ? '' : '（${extra.join('，')}）'}',
        );
      }
    } catch (error) {
      if (mounted) {
        _showMessage(
          '重切目录失败：${error is FormatException ? error.message : error}',
        );
      }
    } finally {
      _changingChapter = false;
    }
  }

  Future<void> _jumpToChapterId(String id) async {
    final index = _chapters.indexWhere((chapter) => chapter.itemId == id);
    if (index >= 0) {
      if (isMediaDesktop) {
        FocusManager.instance.primaryFocus?.unfocus();
        _desktopFocusNode.requestFocus();
      }
      final origin = _desktopAnchor();
      await _jumpToChapter(index);
      if (mounted && _chapter.itemId == id) _recordDesktopJump(origin);
    }
  }

  Future<void> _openTocBookmark(ReaderBookmark mark) async {
    final generation = ++_readerNavigationGeneration;
    await _runBookNoteNavigation(
      mark.chapterId,
      generation,
      () => _navigateBookmark(mark, generation),
    );
  }

  Future<Object?> _selectBookUnderline(
    BuildContext routeContext, {
    bool rawInsets = false,
  }) async {
    final selected = await Navigator.of(routeContext).push<Object>(
      MaterialPageRoute(
        builder: (notesContext) {
          final page = Theme(
            data: _effectivePreset.theme(Theme.of(notesContext)),
            child: Scaffold(
              appBar: AppBar(title: const Text('全书划线')),
              body: SafeArea(
                child: ReaderBookNotes(
                  bookId: widget.bookId,
                  chapters: _chapters,
                  preset: _effectivePreset,
                  bookmarkStore: _bookmarkStore,
                  underlineStore:
                      widget.underlineStore ?? ReaderUnderlineStore.instance,
                  title: widget.title,
                  author: _shelfEntry.author,
                  underlinesOnly: true,
                  onBookmark: (mark) => Navigator.pop(notesContext, mark),
                  onUnderline: (mark) => Navigator.pop(notesContext, mark),
                  onRangeUnderline: (mark) => Navigator.pop(notesContext, mark),
                ),
              ),
            ),
          );
          return rawInsets ? RawSystemInsets(child: page) : page;
        },
      ),
    );
    if (mounted && !_loading) unawaited(_loadUnderlines());
    return selected;
  }

  Future<void> _openBookUnderlines() async {
    _releaseSystemBarsForChildRoute();
    final Object? selected;
    try {
      selected = await _selectBookUnderline(context);
    } finally {
      _finishChildRouteNavigation();
    }
    if (mounted) await _openTocUnderline(selected);
  }

  Future<void> _openTocUnderline(Object? selected) async {
    final generation = ++_readerNavigationGeneration;
    switch (selected) {
      case ReaderUnderline mark:
        await _runBookNoteNavigation(mark.chapterId, generation, () async {
          final layout = _chapterLayout;
          if (layout == null) return;
          ReaderContentBlock? target;
          for (final block in layout.blocks) {
            if (block.textId == null) continue;
            final matches = mark.paraIndex != null
                ? block.paraIndex == mark.paraIndex
                : layout.storedIndexForDisplay(block.start) == mark.blockIndex;
            if (matches) {
              target = block;
              break;
            }
          }
          if (target == null ||
              layout
                      .sourceTextInRange(
                        layout.sourceOffsetForDisplay(target.start),
                        layout.sourceOffsetForDisplay(
                          target.end,
                          bias: TextBoundaryBias.end,
                        ),
                      )
                      .trim() !=
                  mark.text.trim()) {
            _showMessage('原文段落已变化，无法定位这条划线');
            return;
          }
          await _landAtOffset(target.start, end: target.end);
        });
      case ReaderRangeUnderline mark:
        await _runBookNoteNavigation(mark.chapterId, generation, () async {
          final layout = _chapterLayout;
          if (layout == null) return;
          if (layout.sourceTextInRange(mark.start, mark.end).trim() !=
              mark.text.trim()) {
            _showMessage('原文已变化，无法定位这条划线');
            return;
          }
          await _landAtOffset(
            layout.displayOffsetForSource(mark.start),
            end: layout.displayOffsetForSource(
              mark.end,
              bias: TextBoundaryBias.end,
            ),
          );
        });
    }
  }

  Widget _desktopTocContent() => FutureBuilder<Set<String>>(
    future: _tocCachedIdsFuture ??= _diskCache.cachedChapterIds(widget.bookId),
    builder: (context, snapshot) => FutureBuilder<List<AiChapterCheckStatus>>(
      future: _tocAiStatusesFuture ??= _loadTocAiStatuses(),
      builder: (context, statuses) => _tocContent(
        embedded: true,
        cachedIds: ImportedBookStore.isLocalBookId(widget.bookId)
            ? {for (final chapter in _chapters) chapter.itemId}
            : {...?snapshot.data, ..._chapterCache.keys},
        statuses: statuses.data ?? const [],
        onClose: () => _setDesktopSidebarOpen(false),
      ),
    ),
  );

  Future<List<AiChapterCheckStatus>> _loadTocAiStatuses() async {
    try {
      if (AiReadingController.instance.isReady) {
        return await AiReadingController.instance.chapterStatuses(
          widget.bookId,
        );
      }
    } catch (_) {}
    return const [];
  }

  Future<void> _showDirectory() async {
    final request = ++_panelRequestGeneration;
    _pauseAutoTurn();
    Set<String> cachedIds = {};
    try {
      cachedIds = await _diskCache.cachedChapterIds(widget.bookId);
    } catch (_) {}
    if (!mounted || !_canOpenPendingPanel(request)) return;
    cachedIds = ImportedBookStore.isLocalBookId(widget.bookId)
        ? {for (final chapter in _chapters) chapter.itemId}
        : {...cachedIds, ..._chapterCache.keys};
    var statuses = const <AiChapterCheckStatus>[];
    try {
      if (AiReadingController.instance.isReady) {
        statuses = await AiReadingController.instance.chapterStatuses(
          widget.bookId,
        );
      }
    } catch (_) {}
    if (!mounted || !_canOpenPendingPanel(request)) return;
    // Hand navigation directly from the toolbar to the directory. Hiding
    // controls before the cache lookup would hide then re-show the bar.
    _readerPanelOpen = true;
    final Object? selected;
    try {
      _setControlsVisible(false);
      selected = await Navigator.of(context).push<Object>(
        MaterialPageRoute(
          builder: (routeContext) => RawSystemInsets(
            child: _tocContent(
              embedded: false,
              cachedIds: cachedIds,
              statuses: statuses,
              onChapter: (id) => Navigator.pop(routeContext, id),
              onEpubNavigation: (entry) => Navigator.pop(routeContext, entry),
              onBookmark: (mark) => Navigator.pop(routeContext, mark),
              onUnderlines: () async {
                final mark = await _selectBookUnderline(
                  routeContext,
                  rawInsets: true,
                );
                if (routeContext.mounted && mark != null) {
                  Navigator.pop(routeContext, mark);
                }
              },
              onClose: () => Navigator.pop(routeContext),
            ),
          ),
        ),
      );
    } finally {
      _releaseReaderPanelIfCurrent();
    }
    if (!mounted) return;
    _maybeEinkRefresh();
    if (selected is String) await _jumpToChapterId(selected);
    if (selected is ReaderEpubNavigationNode) {
      await _openEpubNavigation(selected);
    }
    if (selected is ReaderBookmark) await _openTocBookmark(selected);
    if (selected is ReaderUnderline || selected is ReaderRangeUnderline) {
      await _openTocUnderline(selected);
    }
    if (mounted) _resumeAutoReadAfterMenu();
  }
}
