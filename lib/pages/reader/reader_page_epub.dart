part of '../reader_page.dart';

class _ReaderEpubPreparedChapter {
  const _ReaderEpubPreparedChapter({
    required this.index,
    required this.chapter,
    required this.projection,
    required this.section,
    required this.docKey,
    required this.revision,
  });
  final int index, section, revision;
  final String docKey;
  final JoinedReaderChapter chapter;
  final ReaderEpubProjection projection;
}

class _ReaderEpubPreparedWindow {
  const _ReaderEpubPreparedWindow(
    this.active,
    this.chapters, {
    required this.previousDocKey,
    required this.nextDocKey,
  });
  final String? previousDocKey, nextDocKey;
  final _ReaderEpubPreparedChapter active;
  final List<_ReaderEpubPreparedChapter> chapters;
}

extension _ReaderPageEpub on _ReaderPageState {
  bool get _nativeEpub =>
      _isEpub &&
      !_useSavedEpubText &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      _epubDocument != null;

  int? get _readerPageCount => _nativeEpub
      ? (_epubPositionChapterId == _chapter.itemId
            ? _epubPosition?.pageCount
            : null)
      : _chapterLayout?.pages.length;

  EpubChapterIndex? get _epubOutline => _epubDocument?.outline?.ordered(
    ReaderChapterOrder.instance.isReversed(widget.bookId),
  );

  void _pinEpubTarget(int source) {
    final layout = _chapterLayout;
    if (_epubOutline == null || layout == null) return;
    _textOffset = layout.displayOffsetForSource(source);
    _epubTarget = (
      id: _chapter.itemId,
      offset: source,
      scroll: _lastPosition,
      page: _pageIndex,
    );
  }

  int? _pinnedSource(String id, double scroll, int page) {
    final target = _epubTarget;
    if (target == null) return null;
    if (target.id != id ||
        (target.scroll - scroll).abs() > 0.5 ||
        (_paged && page != target.page)) {
      _epubTarget = null;
      return null;
    }
    return target.offset;
  }

  ReaderEpubNavigationNode? _epubEntryAt(String id, int offset) {
    final outline = _epubOutline;
    if (outline == null) return null;
    return outline.forChapter(id, offset);
  }

  ReaderEpubNavigationNode? get _currentEpubEntry {
    if (_epubOutline == null || _chapters.isEmpty) return null;
    if (_progressPreviewActive && _epubScrubEntry != null) {
      return _epubScrubEntry;
    }
    final offset = _chapterLayout?.sourceOffsetForDisplay(_textOffset);
    return _epubEntryAt(_chapter.itemId, offset ?? 0);
  }

  int get _logicalIndex {
    final entry = _currentEpubEntry;
    return entry == null ? _index : _epubOutline!.readableIndex(entry);
  }

  int get _logicalCount => _currentEpubEntry == null
      ? _chapters.length
      : _epubOutline!.readable.length;
  bool get _canPrevChapter => _logicalIndex > 0 && !_loading;
  bool get _canNextChapter => _logicalIndex + 1 < _logicalCount && !_loading;

  Future<void> _selectLogicalChapter(int target) async {
    if (_currentEpubEntry == null) return _jumpToChapter(target);
    final entries = _epubOutline!.readable;
    if (target < 0 || target >= entries.length || _changingChapter) return;
    _pauseListenFollow();
    _pauseAutoTurn();
    _finishChapterPreview();
    await _openEpubNavigation(entries[target]);
  }

  Future<void> _loadEpubConfiguration(ImportedBook book) async {
    final generation = _epubWindowGeneration;
    bool current() =>
        mounted &&
        widget.bookId == book.id &&
        generation == _epubWindowGeneration;
    final features = await ReaderEpubLayoutPreferences.load(book.id);
    if (!current()) return;
    _epubFeatures = features;
    Object? failure;
    try {
      final document = await ImportedBookStore.instance.openEpubDocument(
        book,
        chapterId: _chapters.isEmpty ? null : _chapter.itemId,
      );
      if (!current()) return;
      _epubDocument = document;
      if (document != null) return;
    } on Exception catch (error) {
      if (!current()) return;
      _epubDocument = null;
      failure = error;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!current()) return;
      if (failure == null) {
        _showMessage('找不到原书，已显示本地正文。重新导入可恢复原书排版。');
      } else {
        _showEpubFallback(failure);
      }
    });
  }

  void _showEpubFallback([Object? error]) {
    if (error != null) debugPrint('EPUB 原书排版不可用：$error');
    _showMessage('原书排版暂不可用，已显示本地正文');
  }

  // Start only once the first page is actually usable. A later error must
  // not reflow the visible chapter, move history or replace the current book.
  void _startEpubVerification() {
    final document = _epubDocument;
    if (document == null || _epubVerificationStarted) return;
    _epubVerificationStarted = true;
    document.pauseVerification(!_appActive || !_routeCurrent);
    unawaited(
      document.verifyRemaining().catchError((Object error) {
        if (mounted && identical(document, _epubDocument)) {
          debugPrint('EPUB 后续校验失败：$error');
          _showMessage('部分章节校验失败，翻到时会自动重试');
        }
      }),
    );
  }

  void _releaseEpubDocument() {
    _epubDocument?.stopVerification();
    _epubDocument = null;
    _epubVerificationStarted = false;
    _epubPosition = null;
    _epubPositionChapterId = null;
    _epubScrubEntry = null;
    _epubTarget = null;
    ++_epubSeekRevision;
    _epubRenderError = null;
    _epubPreparedWindow = null;
    _epubProjectionLayout = null;
    _epubWindowFuture = null;
    _epubWindowShape = '';
    _epubPreparedChapters.clear();
    ++_epubWindowGeneration;
  }

  void _fallbackEpub() {
    final source = _chapterLayout?.sourceOffsetForDisplay(_textOffset) ?? 0;
    _setState(() {
      _savedPosition = {
        'chapterId': _chapter.itemId,
        'positionVersion': 2,
        'textOffset': source,
      };
      _needsRestore = true;
      _requestedStartAtEnd = _keepChapterEndAnchor;
      // Falling back changes the renderer, not the book's reading order.
      _useSavedEpubText = true;
      _epubDocument?.stopVerification();
      _epubWindowFuture = null;
      _epubRenderError = null;
      _epubPreparedWindow = null;
      _epubProjectionLayout = null;
      _epubWindowShape = '';
      _epubPreparedChapters.clear();
      ++_epubWindowGeneration;
      _chapterLayout = null;
      _progressReady = false;
    });
  }

  void _retryEpub() => _setState(() {
    _epubRenderError = null;
    _epubPreparedChapters.clear();
    _epubProjectionLayout = null;
    _epubWindowShape = '';
  });

  Future<ReaderEpubProjection> _projectEpub(
    ReaderChapterLayout layout,
    String chapterId,
  ) async {
    final document = _epubDocument!;
    final section = document.sections.firstWhere(
      (item) => item.chapterId == chapterId,
    );
    final html = await document.readSection(chapterId);
    return ReaderEpubProjection.prepare(
      html: html,
      layout: layout,
      sectionPath: section.path,
      legacySource: section.legacySource,
      allowEditedSource: _editedChapterText(chapterId) != null,
      mediaSourceResolver: _epubMediaUrl,
    );
  }

  String _epubMediaUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri?.scheme == 'file') {
      return 'https://reader.fqapp.invalid/__reader_asset/${Uri.encodeComponent(uri!.toFilePath())}';
    }
    if (uri?.scheme == 'epub-resource') {
      return 'https://reader.fqapp.invalid${uri!.path}';
    }
    return value;
  }

  Future<_ReaderEpubPreparedWindow> _prepareEpubWindow(
    ReaderChapterLayout layout,
    int generation,
  ) async {
    // Capture the same chapter identities for content and boundaries, even
    // if the directory is reversed while a neighbour is being loaded.
    final chapters = _chapters;
    final activeIndex = _index;
    String key(int index) => '${widget.bookId}:${chapters[index].itemId}';
    final active = JoinedReaderChapter(
      _content,
      _chapterContent,
      _replacement,
      layout,
      ideas: _ideas,
      underlines: _underlines,
      paragraphUnderlineColors: {
        for (final entry in _paragraphUnderlineColors.entries)
          entry.key: Color(entry.value),
      },
      rangeUnderlines: _rangeUnderlines,
      displayRevision: _aiRevision,
      sceneRevision: _readerSceneRevision,
      aiView: _currentAiView,
    );
    final document = _epubDocument!;
    final first = _joined ? math.max(0, activeIndex - 1) : activeIndex;
    final last = _joined
        ? math.min(chapters.length - 1, activeIndex + 1)
        : activeIndex;
    Future<_ReaderEpubPreparedChapter?> prepareChapter(int index) async {
      final current = index == activeIndex;
      final id = chapters[index].itemId;
      final docKey = key(index);
      final cached = _epubPreparedChapters[index];
      if (cached != null &&
          cached.docKey == docKey &&
          cached.chapter.layout.spec == layout.spec &&
          cached.chapter.sceneRevision == _readerSceneRevision &&
          (!current || identical(cached.chapter.layout, layout))) {
        return cached;
      }
      bool expired() =>
          generation != _epubWindowGeneration ||
          !identical(document, _epubDocument) ||
          index >= _chapters.length ||
          _chapters[index].itemId != id;
      try {
        final chapter = current
            ? active
            : await _loadJoinedChapter(
                index,
                layout.spec,
                isCancelled: expired,
              );
        if (expired()) throw const _JoinedLoadCancelled();
        final section = document.sections.indexWhere(
          (item) => item.chapterId == id,
        );
        if (section < 0) throw const FormatException('原书章节与已保存目录不匹配');
        final projection = await _projectEpub(chapter.layout, id);
        if (expired()) throw const _JoinedLoadCancelled();
        return _epubPreparedChapters[index] = _ReaderEpubPreparedChapter(
          index: index,
          chapter: chapter,
          projection: projection,
          section: section,
          docKey: docKey,
          revision: ++_epubContentRevision,
        );
      } on Exception catch (error) {
        if (current || error is _JoinedLoadCancelled || expired()) rethrow;
        // A failed neighbor must not replace the readable page. Retry at
        // the real boundary, where _load can fall back to the saved text.
        debugPrint('EPUB 相邻章节预加载失败：$error');
        return null;
      }
    }

    final results = await Future.wait([
      for (var index = first; index <= last; index++) prepareChapter(index),
    ]);
    final prepared = results.nonNulls.toList(growable: false);
    if (generation == _epubWindowGeneration) {
      _epubPreparedChapters.removeWhere(
        (index, _) => index < first || index > last,
      );
    }
    return _ReaderEpubPreparedWindow(
      prepared.firstWhere((item) => item.index == activeIndex),
      prepared,
      previousDocKey: prepared.first.index == first && first > 0
          ? key(first - 1)
          : null,
      nextDocKey: prepared.last.index == last && last + 1 < chapters.length
          ? key(last + 1)
          : null,
    );
  }

  String _epubColor(Color color) {
    final argb = color.toARGB32();
    return '#${(argb & 0xffffff).toRadixString(16).padLeft(6, '0')}${(argb >> 24 & 255).toRadixString(16).padLeft(2, '0')}';
  }

  List<String> _epubPrivateAssets(ReaderPreferences preferences) {
    final store = ReaderHighlightRuleStore.instance;
    final paths = <String>{
      for (final scene in ReaderAiFeaturesStore.instance.scenesFor(
        widget.bookId,
      ))
        scene.path,
      for (final rule in [
        ...store.effective(preferences.style),
        ...ReaderCharacterStore.instance.generatedRules(),
      ]) ...[
        if (store.fontFamily(rule.config.text('fontPath')) != null)
          rule.config.text('fontPath'),
        if (store.image(rule.config.text('bgImage')) != null)
          rule.config.text('bgImage'),
      ],
    };
    return paths.toList()..sort();
  }

  Map<String, dynamic> _epubProjectionData(
    _ReaderEpubPreparedChapter prepared,
    ReaderLayoutSpec visualSpec,
  ) {
    final layout = prepared.chapter.layout;
    return {
      ...prepared.projection.toJson(),
      'bubbles': [
        for (final block in layout.blocks)
          if (block.hasBubble && block.paraIndex != null)
            () {
              final count = block.bubbleCount!;
              final metrics = ReaderBubbleMetrics.forFontSize(
                visualSpec.textScaler.scale(visualSpec.bodyStyle.fontSize!),
                variant: block.bubbleVariant ?? ParagraphBubbleVariant.plain,
              ).forCount(count).configured();
              return {
                'start': layout.sourceOffsetForDisplay(block.start),
                'end': layout.sourceOffsetForDisplay(
                  block.end,
                  bias: TextBoundaryBias.end,
                ),
                'paraIndex': block.paraIndex,
                'count': count,
                'label': count > ReaderBubbleMetrics.overflowThreshold
                    ? '${ReaderBubbleMetrics.overflowThreshold}+'
                    : '$count',
                'asset':
                    'https://reader.fqapp.invalid/__reader_flutter_asset/${metrics.asset}',
                'width': metrics.width,
                'height': metrics.height,
                'textSize': metrics.textSize,
                'gap': ReaderBubbleMetrics.gap,
                'color': _epubColor(
                  readerParagraphBubbleColor(
                    _effectivePreset,
                    textColor: visualSpec.bodyStyle.color,
                  ),
                ),
              };
            }(),
      ],
    };
  }

  List<Map<String, dynamic>> _epubDecorations(
    ReaderChapterLayout layout, {
    JoinedReaderChapter? chapter,
    ReaderLayoutSpec? visualSpec,
  }) {
    final decorationSpec = visualSpec ?? layout.spec;
    // The layout is immutable. Only the static rule ranges can be reused.
    // Append current marks, selections and search hits on every refresh.
    final key = (
      decorationSpec.preferences,
      decorationSpec.textScaler.scale(1),
      ReaderHighlightRuleStore.instance.revision,
      ReaderCharacterStore.instance.revision,
    );
    var cached = _epubRuleRanges[layout];
    if (cached == null || cached.key != key) {
      final ranges = resolveReaderEpubRuleRanges(
        layout,
        decorationSpec,
        resolver: ReaderRuleResolver(preferences: decorationSpec.preferences),
        assetUrlResolver: (path) => _epubMediaUrl(Uri.file(path).toString()),
      );
      cached = (key: key, ranges: ranges);
      _epubRuleRanges[layout] = cached;
    }
    final ranges = [...cached.ranges];
    void add(
      int start,
      int end,
      Color color, {
      bool underline = false,
      bool dashed = false,
      bool deletion = false,
      String type = 'mark',
    }) {
      if (end < start || end == start && !deletion) return;
      ranges.add({
        'start': layout.sourceOffsetForDisplay(start),
        'end': layout.sourceOffsetForDisplay(end, bias: TextBoundaryBias.end),
        'color': _epubColor(color),
        'underline': underline,
        'dashed': dashed,
        'deletion': deletion,
        'type': type,
      });
    }

    final active = chapter == null || identical(chapter.layout, _chapterLayout);
    if (active) {
      for (final mark in _displayRangeUnderlines) {
        add(
          mark.start,
          mark.end,
          mark.payload == null && mark.color != null
              ? Color(mark.color!)
              : _effectivePreset.selectionUnderlineColor,
          underline: true,
          dashed: mark.dashed,
          deletion: mark.deletion,
          type: 'underline',
        );
      }
    } else {
      for (final mark in chapter.rangeUnderlines) {
        add(
          layout.displayOffsetForSource(mark.start),
          layout.displayOffsetForSource(mark.end, bias: TextBoundaryBias.end),
          mark.payload == null && mark.color != null
              ? Color(mark.color!)
              : _effectivePreset.selectionUnderlineColor,
          underline: true,
          dashed: mark.dashed,
          type: 'underline',
        );
      }
    }
    for (final block in layout.blocks) {
      if (block.textId != null && block.underlined) {
        add(
          block.start,
          block.end,
          block.underlineColor ?? _effectivePreset.selectionUnderlineColor,
          underline: true,
          type: 'paragraph',
        );
      }
    }
    final narration = active ? _narrationRange : null;
    if (narration != null) {
      final scope = _marksScopeFor(_effectivePreset, layout);
      add(
        narration.$1,
        narration.$2,
        scope.narrationColor,
        underline: scope.narrationUnderline,
        type: 'narration',
      );
    }
    final location = active ? _locationHighlight : null;
    if (location != null) {
      add(
        location.start,
        location.end,
        _effectivePreset.selectionAccentColor,
        type: 'location',
      );
    }
    final search = active ? _searchHighlight : null;
    if (search != null) {
      add(
        search.start,
        search.end,
        _effectivePreset.selectionAccentColor,
        type: 'search',
      );
    }
    if (_preferences.dialogueHighlight) {
      for (final block in layout.blocks) {
        for (final range
            in layout.dialogueRangesByBlock[block.index] ??
                const <(int, int)>[]) {
          add(
            block.start + range.$1,
            block.start + range.$2,
            _effectivePreset.dialogueHighlightColor,
            underline: _preferences.dialogueUnderlineFor(_effectivePreset),
            type: 'dialogue',
          );
        }
      }
    }
    return ranges;
  }

  Widget _buildEpubContent(
    ReaderChapterLayout layout,
    ReaderThemePreset preset,
    EdgeInsets padding, {
    bool hold = false,
  }) {
    final firstWindowIndex = _joined ? math.max(0, _index - 1) : _index;
    final lastWindowIndex = _joined
        ? math.min(_chapters.length - 1, _index + 1)
        : _index;
    final windowShape = '$firstWindowIndex:$lastWindowIndex:${_joined ? 1 : 0}';
    if (!hold &&
        (!identical(_epubProjectionLayout, layout) ||
            _epubWindowShape != windowShape)) {
      _epubProjectionLayout = layout;
      _epubWindowShape = windowShape;
      _epubWindowFuture = _prepareEpubWindow(layout, ++_epubWindowGeneration);
    }
    final future = _epubWindowFuture!;
    return FutureBuilder<_ReaderEpubPreparedWindow>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('原书正文映射失败：${snapshot.error}'),
                  TextButton(onPressed: _retryEpub, child: const Text('重试')),
                  TextButton(
                    onPressed: _fallbackEpub,
                    child: const Text('继续阅读已保存正文'),
                  ),
                ],
              ),
            ),
          );
        }
        final window = snapshot.data;
        final matching = window?.chapters
            .where(
              (item) =>
                  item.index == _index &&
                  identical(item.chapter.layout, layout),
            )
            .firstOrNull;
        if (window == null) {
          _epubPreparedWindow = null;
          return Center(
            child: CircularProgressIndicator(
              color: preset.paletteOf(context).accentColor,
            ),
          );
        }
        final coherent = matching != null && !hold && !_loading;
        final prepared = matching ?? window.active;
        if (coherent || hold) _epubPreparedWindow = window;
        final surfaceLayout = prepared.chapter.layout;
        final projection = prepared.projection;
        final document = _epubDocument!;
        final section = document.sections.indexWhere(
          (item) => item.chapterId == _chapter.itemId,
        );
        if (section < 0) {
          return const Center(child: Text('原书章节与已保存目录不匹配，请重新导入'));
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            _epubViewport = constraints.biggest;
            final visualSpec = _readerLayoutSpec(constraints);
            return Stack(
              key: _selectionOverlayKey,
              fit: StackFit.expand,
              children: [
                ImageFiltered(
                  imageFilter: _readerWhitePointFilter(
                    _preferences.negativeBrightness,
                  ),
                  enabled: _preferences.negativeBrightness > 0,
                  child: AbsorbPointer(
                    absorbing: !coherent,
                    child: ReaderEpubSurface(
                      key: ValueKey('epub-${widget.bookId}'),
                      document: document,
                      controller: _epubController,
                      docKey: prepared.docKey,
                      contentRevision: prepared.revision,
                      preparedHtml: projection.html,
                      projection: _epubProjectionData(prepared, visualSpec),
                      privateAssets: _epubPrivateAssets(visualSpec.preferences),
                      windowDocuments: _joined
                          ? [
                              for (final item in window.chapters)
                                {
                                  'chapterId':
                                      document.sections[item.section].chapterId,
                                  'section': item.section,
                                  'docKey': item.docKey,
                                  'contentRevision': item.revision,
                                  'html': item.projection.html,
                                  'projection': _epubProjectionData(
                                    item,
                                    visualSpec,
                                  ),
                                  'sourceLength': item.projection
                                      .toJson()['sourceLength'],
                                  'decorations': _epubDecorations(
                                    item.chapter.layout,
                                    chapter: item.chapter,
                                    visualSpec: visualSpec,
                                  ),
                                },
                            ]
                          : const [],
                      hasPrevious: window.previousDocKey != null,
                      hasNext: window.nextDocKey != null,
                      previousDocKey: window.previousDocKey,
                      nextDocKey: window.nextDocKey,
                      sectionIndex: prepared.section,
                      initialTextOffset: _keepChapterEndAnchor
                          ? -1
                          : layout.sourceOffsetForDisplay(_textOffset),
                      initialViewportY:
                          _epubPositionChapterId == _chapter.itemId
                          ? _epubPosition?.viewportY ?? 0
                          : 0,
                      preferences: _displayPreferences.copyWith(
                        pageMode: _effectivePageMode,
                      ),
                      features: _epubFeatures,
                      layoutOptions: {
                        'fontSize': visualSpec.textScaler.scale(
                          visualSpec.bodyStyle.fontSize!,
                        ),
                        'titleSize': visualSpec.textScaler.scale(
                          visualSpec.titleStyle.fontSize!,
                        ),
                        'letterSpacing': visualSpec.textScaler.scale(
                          visualSpec.bodyStyle.letterSpacing ?? 0,
                        ),
                        'titleLetterSpacing': visualSpec.textScaler.scale(
                          visualSpec.titleStyle.letterSpacing ?? 0,
                        ),
                        'paragraphSpacingPx': visualSpec.paragraphSpacing,
                        'doubleTap': _doubleTapArmed,
                        'pageTouchSlop': _menuSettings.integer('pageTouchSlop'),
                        'pageTouchClick': _menuSettings.integer(
                          'pageTouchClick',
                        ),
                        'imageClickWay': _menuSettings.text('clickImgWay', '0'),
                        'transparentBackground':
                            _displayPreferences.useCustomImage ||
                            _displayPreferences.activeBackgroundType > 0,
                      },
                      decorations: _epubDecorations(
                        surfaceLayout,
                        chapter: prepared.chapter,
                        visualSpec: visualSpec,
                      ),
                      imageClick: _menuSettings.text('clickImgWay', '0') != '3',
                      onPosition: (_) {},
                      onEvent: _onEpubEvent,
                      onError: (message) {
                        if (mounted) {
                          _setState(() => _epubRenderError = message);
                        }
                      },
                    ),
                  ),
                ),
                ?_selectionBar(preset, padding, constraints.biggest),
                if (_epubRenderError != null)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: Material(
                      color: preset.paletteOf(context).panelColor,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_epubRenderError!),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                TextButton(
                                  onPressed: _retryEpub,
                                  child: const Text('重试原书排版'),
                                ),
                                TextButton(
                                  onPressed: _fallbackEpub,
                                  child: const Text('阅读已保存正文'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  void _onEpubPosition(ReaderEpubPosition position) {
    final layout = _chapterLayout;
    if (!mounted || layout == null || _loading) return;
    final previous = _epubPosition;
    final first = _epubPositionChapterId != _chapter.itemId;
    _setState(() {
      _epubPosition = position;
      _epubPositionChapterId = _chapter.itemId;
      _pageIndex = position.pageIndex;
      _lastPosition = position.scroll;
      final saved = first && _savedPosition?['chapterId'] == _chapter.itemId
          ? (_savedPosition?['textOffset'] as int?)
          : null;
      final pinned = _pinnedSource(
        _chapter.itemId,
        position.scroll,
        position.pageIndex,
      );
      if (saved != null &&
          _epubOutline != null &&
          saved >= position.textOffset &&
          saved < position.endOffset) {
        _pinEpubTarget(saved);
      } else {
        _textOffset = layout.displayOffsetForSource(
          pinned ?? position.textOffset,
        );
      }
      _lastMaxScroll = position.maxScroll;
      _progressReady = true;
      _keepChapterEndAnchor = false;
      if (_appActive && !_sessionActive) {
        _sessionActive = true;
        _readStart = DateTime.now();
      }
    });
    if (first) {
      _startEpubVerification();
      unawaited(_persistProgress(createHistory: true));
    }
    if (_einkEpdActive && !first && previous != null) {
      if (!_paged && _effectiveEinkRefreshMode != EinkRefreshMode.system) {
        if (previous.scroll != position.scroll) {
          _recordEinkScroll(
            (position.scroll - previous.scroll).abs(),
            position.viewportHeight,
          );
        }
      } else if (previous.pageIndex != position.pageIndex) {
        _recordEinkPageTurn();
      }
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      _settleReadTime();
      unawaited(_persistProgress());
      unawaited(_maybeAiPrefetch());
    });
  }

  void _onEpubEvent(Map<String, dynamic> event) {
    if (!mounted || _loading || !_nativeEpub) return;
    final active = _epubPreparedWindow?.chapters
        .where(
          (item) =>
              item.index == _index &&
              identical(item.chapter.layout, _chapterLayout),
        )
        .firstOrNull;
    if (active == null) return;
    final prepared = _epubPreparedWindow?.chapters
        .where(
          (item) =>
              item.docKey == event['docKey'] &&
              item.revision == event['contentRevision'],
        )
        .firstOrNull;
    if (prepared == null ||
        prepared.chapter.layout.spec != _chapterLayout?.spec) {
      return;
    }
    if (prepared.index != _index) {
      if (event['type'] == 'windowBoundary') {
        _setState(() => _epubProjectionLayout = null);
        return;
      }
      if (event['type'] != 'position') return;
      if (!_joined || !_progressReady || _changingChapter) return;
      _onJoinedPosition(
        JoinedReaderPosition(
          prepared.index,
          prepared.chapter,
          (event['scroll'] as num?)?.toDouble() ?? 0,
          0,
        ),
        sourceOffset: (event['offset'] as num?)?.toInt() ?? 0,
      );
      if (_index != prepared.index) return;
    }
    final layout = _chapterLayout;
    if (layout == null) return;
    int number(String key) => (event[key] as num?)?.toInt() ?? 0;
    switch (event['type']) {
      case 'position':
        _onEpubPosition(ReaderEpubPosition.fromJson(event));
      case 'windowBoundary':
        if (_epubProjectionLayout != null) {
          _setState(() => _epubProjectionLayout = null);
        }
      case 'boundary':
        final direction = number('direction');
        if (event['swipe'] == true) {
          // A joined WebView also reaches a hard edge at the ends of the
          // book. Keep native overscroll there and retry only missing pages.
          final target = _index + direction;
          if (!_joined ||
              direction.abs() != 1 ||
              target < 0 ||
              target >= _chapters.length ||
              _epubPreparedWindow!.chapters.any((c) => c.index == target)) {
            return;
          }
        }
        unawaited(_pageBoundary(direction));
      case 'link':
        unawaited(_openEpubLink(event['url']?.toString() ?? ''));
      case 'image':
        final actionUrl = event['actionUrl']?.toString() ?? '';
        if (actionUrl.isNotEmpty) {
          unawaited(_openEpubLink(actionUrl));
        } else if (event['unsupportedClick'] == true) {
          _showMessage('此图片的书内脚本操作暂不支持，可查看图片');
        }
      case 'paragraphComment':
        unawaited(_showIdeas(focusParaIndex: number('paraIndex')));
      case 'selection':
        final start = layout.displayOffsetForSource(number('start'));
        final end = layout.displayOffsetForSource(
          number('end'),
          bias: TextBoundaryBias.end,
        );
        if (end <= start || event['text'] == '') {
          if (_selection != null) _closeSelectionBar(clearSelection: true);
          return;
        }
        _pauseAutoTurn();
        final rawRect = event['rect'];
        final rect = rawRect is Map ? rawRect : const {};
        final local = Offset(
          (rect['left'] as num?)?.toDouble() ?? _epubViewport.width / 2,
          (rect['bottom'] as num?)?.toDouble() ?? _epubViewport.height / 2,
        );
        final box =
            _selectionOverlayKey.currentContext?.findRenderObject()
                as RenderBox?;
        _setState(() {
          _mouseSelection = false;
          final selection = ReaderTextSelection(start: start, end: end);
          _selection = selection.copyWith(
            isWholeParagraph: _isWholeParagraphSelection(selection),
          );
          _selectionBarAnchor = box?.localToGlobal(local) ?? local;
          _selectionBarOpen = true;
        });
      case 'tap':
        final source = number('sourceOffset');
        final offset = layout.displayOffsetForSource(source);
        final block = layout.blockAtOffset(offset);
        if (block != null && !block.isImage) {
          final character = ReaderCharacterStore.instance.characterAt(
            block.text,
            (offset - block.start).clamp(0, block.text.length),
          );
          if (character != null) {
            unawaited(
              showReaderCharacterCard(
                context,
                character: character,
                onPickImage: _pickBackgroundImage,
              ),
            );
            return;
          }
        }
        if (_selection != null) {
          _closeSelectionBar(clearSelection: true);
          return;
        }
        _clearLocationHighlight();
        if (_dismissDesktopPanels()) return;
        if (_controlsVisible) {
          _toggleControls();
          return;
        }
        final point = Offset(
          (event['x'] as num?)?.toDouble() ?? 0,
          (event['y'] as num?)?.toDouble() ?? 0,
        );
        final edge = _menuSettings.tapEdgeInset(_epubViewport.shortestSide);
        if (point.dx < edge ||
            point.dy < edge ||
            point.dx > _epubViewport.width - edge ||
            point.dy > _epubViewport.height - edge) {
          return;
        }
        _syncKeepLight();
        final center =
            point.dx >= _epubViewport.width / 3 &&
            point.dx <= _epubViewport.width * 2 / 3 &&
            point.dy >= _epubViewport.height / 3 &&
            point.dy <= _epubViewport.height * 2 / 3;
        if (_autoRead.isActive && center) {
          unawaited(_showAutoReadSheet());
          return;
        }
        _handleTapZone(point, BoxConstraints.tight(_epubViewport));
      case 'doubleTap':
        if (_doubleTapArmed) {
          unawaited(
            _seekToTappedSentence(
              Offset.zero,
              displayOffset: layout.displayOffsetForSource(
                number('sourceOffset'),
              ),
            ),
          );
        }
      case 'gesture':
        _epubGesture = event['active'] == true;
        if (_epubGesture) {
          _takeOverListening();
          _pauseAutoReadForGesture();
          _hideControlsOnDrag();
          _closeSelectionBar(clearSelection: true);
        } else {
          _scheduleAutoReadGestureResume();
        }
    }
  }

  Future<void> _openEpubLink(String raw) async {
    if (raw.startsWith('epub-resource:')) {
      raw = _epubMediaUrl(raw);
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host != 'reader.fqapp.invalid') {
      if (uri != null && resolveAppLink(raw) != null) {
        await openAppLink(context, raw);
      } else {
        _showMessage('无法打开本书链接');
      }
      return;
    }
    final document = _epubDocument!;
    final section = document.sections.indexWhere(
      (item) => item.path == uri.pathSegments.join('/'),
    );
    if (section < 0) {
      _showMessage('本书中没有找到链接目标');
      return;
    }
    final id = document.sections[section].chapterId;
    // A publisher link can still point to a volume separator omitted from
    // the directory. Its fragment belongs only to the original file.
    final target = document.placeholders.contains(id)
        ? _readerOrderFor(id).id
        : id;
    await _goToEpubSection(
      target,
      target == id
          ? section
          : document.sections.indexWhere((item) => item.chapterId == target),
      target == id ? uri.fragment : null,
    );
  }

  Future<void> _openEpubNavigation(ReaderEpubNavigationNode entry) async {
    final document = _epubDocument;
    final section = entry.sectionIndex;
    final chapterId = entry.chapterId;
    if (document == null ||
        section == null ||
        section < 0 ||
        section >= document.sections.length ||
        chapterId == null) {
      return;
    }
    if (!_nativeEpub) {
      final index = _chapters.indexWhere((c) => c.itemId == chapterId);
      if (index < 0 || entry.start == null) return;
      final origin = _desktopAnchor();
      final generation = ++_readerNavigationGeneration;
      bool current() =>
          mounted &&
          identical(_epubDocument, document) &&
          _readerNavigationGeneration == generation;
      if (index != _index) {
        await _jumpToChapter(index, navigationGeneration: generation);
        if (!current()) return;
        await _awaitChapterLayoutReady();
      }
      final layout = _chapterLayout;
      if (!current() || layout == null || _chapter.itemId != chapterId) return;
      final offset = layout.displayOffsetForSource(entry.start!);
      await _landAtOffset(offset, end: offset, isCurrent: current);
      if (current()) _recordDesktopJump(origin);
      return;
    }
    await _goToEpubSection(
      chapterId,
      section,
      entry.fragment,
      targetOffset: entry.start,
    );
  }

  Future<void> _goToEpubSection(
    String chapterId,
    int section,
    String? fragment, {
    int? targetOffset,
  }) async {
    final index = _chapters.indexWhere((item) => item.itemId == chapterId);
    final document = _epubDocument;
    if (document == null ||
        index < 0 ||
        section < 0 ||
        section >= document.sections.length) {
      return;
    }
    final origin = _desktopAnchor();
    if (index != _index) await _jumpToChapter(index);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted ||
        !identical(_epubDocument, document) ||
        _chapter.itemId != chapterId) {
      return;
    }
    if (!await _awaitEpubReady(chapterId)) return;
    try {
      final revision = ++_epubSeekRevision;
      await _epubController.command('goTo', {
        'section': section,
        if (fragment != null && fragment.isNotEmpty)
          'fragment': fragment
        else
          'offset': 0,
      });
      if (targetOffset != null &&
          mounted &&
          revision == _epubSeekRevision &&
          _chapter.itemId == chapterId) {
        _setState(() => _pinEpubTarget(targetOffset));
        await _persistProgress();
      }
      _recordDesktopJump(origin);
    } on PlatformException catch (error) {
      if (mounted) _showMessage('本书链接定位失败：${error.message}');
    }
  }

  Future<bool> _awaitEpubReady(String chapterId) async {
    try {
      await _epubController.waitUntilReady('${widget.bookId}:$chapterId');
      return mounted &&
          _nativeEpub &&
          !_loading &&
          _chapter.itemId == chapterId &&
          _progressReady;
    } on TimeoutException {
      if (mounted) _showMessage('原书排版尚未就绪，请稍后重试');
      return false;
    }
  }

  Future<void> _epubGoDisplayOffset(
    int offset, {
    bool onlyIfOutside = false,
  }) async {
    final layout = _chapterLayout;
    if (layout == null) return;
    final source = layout.sourceOffsetForDisplay(offset);
    final position = _epubPosition;
    if (onlyIfOutside &&
        position != null &&
        source >= position.textOffset &&
        source < position.endOffset) {
      return;
    }
    final section = _epubDocument!.sections.indexWhere(
      (item) => item.chapterId == _chapter.itemId,
    );
    if (section >= 0 && await _awaitEpubReady(_chapter.itemId)) {
      await _epubController.goTo(section, textOffset: source);
    }
  }
}
