part of '../reader_page.dart';

extension _ReaderPageConfiguration on _ReaderPageState {
  Future<void> _showReaderCharacters() => showReaderCharacterSheet(
    context,
    bookName: widget.title,
    bookAuthor: _bookAuthor,
    bookUrl: widget.bookId,
    onPickImage: _pickBackgroundImage,
  );
  Future<void> _showReaderAiFeatures({
    String? selectedText,
    int? paragraphIndex,
    ReaderAiFeature? initialFeature,
  }) => showReaderAiFeaturesSheet(
    context,
    bookId: widget.bookId,
    bookName: widget.title,
    bookAuthor: _bookAuthor,
    chapterId: _chapter.itemId,
    chapterTitle: _chapter.title,
    chapterText: selectedText ?? _chapterContent.legacyText,
    paragraphIndex: paragraphIndex ?? _readerAiParagraphIndex(),
    initialFeature: initialFeature,
    onSceneSelected: (scene) => unawaited(_openReaderScene(scene)),
    onPurify: _showAiPanel,
    onChanged: _onReaderAiFeaturesChanged,
  );

  int _readerAiParagraphIndex() {
    final layout = _chapterLayout;
    if (layout == null) return 0;
    final offset = _selection?.start ?? _textOffset;
    final paragraphs = layout.blocks
        .where((block) => !block.isTitle && !block.isImage)
        .toList();
    final index = paragraphs.lastIndexWhere((block) => block.start <= offset);
    return math.max(0, index);
  }

  Map<int, List<ChapterImage>> _readerSceneImages(String chapterId) {
    final store = ReaderAiFeaturesStore.instance;
    if (store.scenePreferences(widget.bookId).hideSavedInText) return const {};
    final images = <int, List<ChapterImage>>{};
    for (final scene
        in store.scenesFor(widget.bookId, chapterId: chapterId).reversed) {
      images
          .putIfAbsent(scene.paragraphIndex, () => [])
          .add(
            ChapterImage(url: Uri.file(scene.path).toString(), alt: 'AI 场景插图'),
          );
    }
    return images;
  }

  double get _readerSceneHeight =>
      ReaderAiFeaturesStore.instance
          .scenePreferences(widget.bookId)
          .heightLimitPercent /
      100;

  void _onReaderAiFeaturesChanged() {
    if (!mounted) return;
    ++_readerSceneRevision;
    if (!_preferencesReady || _loading) return;
    _captureScrollProgress(updateTextOffset: true);
    final anchor = _chapterLayout?.sourceOffsetForDisplay(_textOffset);
    _setState(() {
      if (!_needsRestore && anchor != null) {
        _savedPosition = {
          'chapterId': _chapter.itemId,
          'positionVersion': 2,
          'textOffset': anchor,
        };
        _requestedStartAtEnd = false;
      }
      _chapterLayout = null;
      if (anchor != null) {
        _needsRestore = true;
        _progressReady = false;
      }
      _narrationRange = null;
    });
    _scheduleJoinedAiRefresh();
  }

  Future<void> _openReaderScene(ReaderAiSceneImage scene) async {
    final target = _chapters.indexWhere(
      (chapter) => chapter.itemId == scene.chapterId,
    );
    if (target < 0) {
      _showMessage('目录中已找不到插图所在章节');
      return;
    }
    final generation = ++_readerNavigationGeneration;
    while (_chapterNavigationCompletion != null) {
      await _chapterNavigationCompletion!.future;
      if (!mounted || generation != _readerNavigationGeneration) return;
    }
    if (target != _index) {
      await _jumpToChapter(target, navigationGeneration: generation);
    }
    await WidgetsBinding.instance.endOfFrame;
    if (_nativeEpub && !await _awaitEpubReady(scene.chapterId)) return;
    if (!mounted || generation != _readerNavigationGeneration) return;
    if (_chapter.itemId != scene.chapterId || _error != null) {
      _showMessage(_error != null ? '目标章节加载失败：$_error' : '插图章节暂时无法打开，请重试');
      return;
    }
    if (ReaderAiFeaturesStore.instance
        .scenePreferences(widget.bookId)
        .hideSavedInText) {
      _showMessage('已关闭正文插图显示，可在场景设置中开启');
      return;
    }
    final url = Uri.file(scene.path).toString();
    final image = _chapterLayout?.blocks
        .where((block) => block.illustration?.url == url)
        .firstOrNull;
    if (image == null || !_progressReady || _loading) {
      _showMessage('插图位置暂时不可用，正文或图库可能已更新');
      return;
    }
    await _landAtOffset(image.start);
  }

  bool _openReaderCharacterAt(Offset globalPosition) {
    final offset = _marksScope?.geometry.chapterOffsetAt(globalPosition);
    final layout = _chapterLayout;
    if (offset == null || layout == null) return false;
    final block = layout.blocks
        .where((b) => offset >= b.start && offset < b.end)
        .firstOrNull;
    if (block == null) return false;
    final character = ReaderCharacterStore.instance.characterAt(
      block.text,
      offset - block.start,
    );
    if (character == null) return false;
    unawaited(
      showReaderCharacterCard(
        context,
        character: character,
        onPickImage: _pickBackgroundImage,
      ),
    );
    return true;
  }

  Widget _configuredTips({required bool header, Widget? player}) =>
      ReaderConfigurableTips(
        style: _preferences.style,
        header: header,
        preset: _effectivePreset,
        status: _deviceStatus,
        bookTitle: widget.title,
        chapterTitle: _displayChapterTitle,
        progress: _chapterProgress(),
        chapterIndex: _index,
        chapterCount: _chapters.length,
        pageIndex: _pageIndex,
        pageCount: _readerPageCount,
        playerControl: player,
        onBack: () => Navigator.of(context).pop(),
        showProgress: !_controlsVisible,
      );

  Widget _readerPageProgressControl(ReaderThemePreset preset) {
    final count = _readerPageCount ?? 1;
    return Row(
      children: [
        Text(
          '本章',
          style: TextStyle(color: preset.paletteOf(context).mutedTextColor),
        ),
        Expanded(
          child: Slider(
            value: _pageIndex.clamp(0, count - 1).toDouble(),
            min: 0,
            max: math.max(1, count - 1).toDouble(),
            divisions: math.max(1, count - 1),
            onChanged: count < 2
                ? null
                : (value) => _onPageChanged(value.round()),
          ),
        ),
        Text(
          '${_pageIndex + 1}/$count',
          style: TextStyle(color: preset.paletteOf(context).mutedTextColor),
        ),
      ],
    );
  }

  Future<void> _loadTitleFont(String path) async {
    try {
      final family = path.isEmpty ? null : await ReaderFonts.load(path);
      if (!mounted || _preferences.style.text('titleFont') != path) return;
      _setState(() => _titleFontFamily = family);
    } catch (e) {
      if (mounted) _showMessage('标题字体读取失败：$e');
    }
  }

  Future<ReaderPreferences> _loadReaderConfiguration(
    ReaderPreferences fallback,
  ) async {
    _menuSettings = await ReaderMenuSettings.load();
    await ReaderContentConfig.load();
    await ReaderStyleStore.instance.load();
    try {
      await ReaderHighlightRuleStore.instance.load();
    } catch (e) {
      if (mounted) _showMessage('高亮规则读取失败：$e');
    }
    if (!mounted) return fallback;
    ReaderHighlightRuleStore.instance.addListener(
      _ruleConfigurationChangedListener,
    );
    _bookAuthor = widget.shelfItem?.author ?? '';
    if (ImportedBookStore.isLocalBookId(widget.bookId)) {
      final book = await ImportedBookStore.instance.book(widget.bookId);
      _isEpub = book?.format == 'epub';
      _isLocalTxtBook = book?.format == 'txt';
      _bookAuthor = book?.author ?? _bookAuthor;
    }
    await _loadEpubConfiguration();
    await ReaderCharacterStore.instance.load();
    if (!mounted) return fallback;
    final profile = await ReaderCharacterStore.instance.ensureProfile(
      bookName: widget.title,
      bookAuthor: _bookAuthor,
      latestBookUrl: widget.bookId,
    );
    if (!mounted) return fallback;
    ReaderCharacterStore.instance.setActiveWork(profile.workKey);
    ReaderCharacterStore.instance.addListener(
      _ruleConfigurationChangedListener,
    );
    try {
      await ReaderAiFeaturesStore.instance.load();
    } catch (e) {
      if (mounted) _showMessage('AI 扩展记录读取失败：$e');
    }
    if (mounted) {
      ReaderAiFeaturesStore.instance.addListener(
        _readerAiFeaturesChangedListener,
      );
    }
    return ReaderStyleStore.instance.resolve(widget.bookId, fallback);
  }

  void _onRuleConfigurationChanged() {
    if (!mounted || !_preferencesReady) return;
    _captureScrollProgress(updateTextOffset: true);
    _setState(() => _chapterLayout = null);
  }

  void _syncKeepLight() {
    _keepLightTimer?.cancel();
    final seconds = _menuSettings.integer(
      'keep_light',
      _preferences.keepScreenOn ? -1 : 0,
    );
    unawaited(_device.keepScreenOn(_autoRead.isActive || seconds != 0));
    if (seconds > 0 && !_autoRead.isActive) {
      _keepLightTimer = Timer(Duration(seconds: seconds), () {
        if (mounted) unawaited(_device.keepScreenOn(false));
      });
    }
  }

  void _syncOrientation() {
    if (!_preferencesReady || !_deviceActive || _chapters.isEmpty) return;
    unawaited(_device.syncOrientation(_menuSettings.screenOrientation));
  }

  void _changeMenuSettings(ReaderMenuSettings settings) {
    final previous = _menuSettings;
    _captureScrollProgress(updateTextOffset: true);
    _setState(() => _menuSettings = settings);
    unawaited(
      settings.save().catchError((Object e) {
        if (mounted) _showMessage('菜单设置保存失败：$e');
      }),
    );
    if (previous.integer('doubleHorizontalPage') !=
        settings.integer('doubleHorizontalPage')) {
      _previewPreferences(
        _preferences.copyWith(
          style: _preferences.style.update({
            'doubleHorizontalPage': settings.integer('doubleHorizontalPage'),
          }),
        ),
      );
      unawaited(_savePreferences());
    }
    if (previous.text('readThemeMode.v1') !=
        settings.text('readThemeMode.v1')) {
      _applyReaderTheme(settings.text('readThemeMode.v1'));
    }
    _applyDeviceSettings();
  }

  void _applyDeviceSettings() {
    _syncKeepLight();
    _syncVolumeKeyEnabled();
    _syncSystemBars();
    _syncOrientation();
    unawaited(
      _device.configureReader(
        bodyToCutout: _menuSettings.flag('readBodyToLh', true),
        avoidCutout: _menuSettings.flag('paddingDisplayCutouts'),
      ),
    );
  }

  Future<void> _selectReaderTool(ReaderBottomTool tool) async {
    switch (tool) {
      case ReaderBottomTool.catalog:
        await _showDirectory();
      case ReaderBottomTool.readAloud:
        await _openListening();
      case ReaderBottomTool.interfaceSettings:
        await _showAppearanceSettings();
      case ReaderBottomTool.more:
        await showReaderMoreConfigSheet(
          context: context,
          preset: _effectivePreset,
          settings: _menuSettings,
          onChanged: _changeMenuSettings,
          onToolSelected: (tool) => unawaited(_selectReaderTool(tool)),
          onPageTurning: () => unawaited(_showReaderPageTurning()),
        );
      case ReaderBottomTool.pageTurning:
        await _showReaderPageTurning();
      case ReaderBottomTool.content:
        await showReaderContentSettingsSheet(
          context: context,
          preset: _effectivePreset,
          bookId: widget.bookId,
          onChanged: () => unawaited(_reloadReaderContentSettings()),
          onReplacement: () => unawaited(_showTextReplacement()),
          epub: _isEpub,
        );
      case ReaderBottomTool.floating:
        await showReaderFloatingSettingsSheet(
          context: context,
          preset: _effectivePreset,
          settings: _menuSettings,
          onChanged: _changeMenuSettings,
          style: _preferences.style,
          onStyleChanged: (style) {
            _previewPreferences(_preferences.copyWith(style: style));
            unawaited(_savePreferences());
          },
        );
      case ReaderBottomTool.characters:
        await _showReaderCharacters();
      case ReaderBottomTool.scroll:
        _toggleAutoTurn();
      case ReaderBottomTool.ai:
        await _showReaderAiFeatures();
    }
  }

  Future<void> _showReaderPageTurning() => showReaderPageTurningSettingsSheet(
    context: context,
    preset: _effectivePreset,
    settings: _menuSettings,
    onChanged: _changeMenuSettings,
    pageSettings: StatefulBuilder(
      builder: (context, setLocal) => ReaderTurnSettings(
        value: _preferences,
        onChanged: (value) {
          _previewPreferences(value);
          setLocal(() {});
          unawaited(_savePreferences());
        },
      ),
    ),
  );

  Future<void> _reloadReaderContentSettings() async {
    if (_nativeEpub) {
      final features = await ReaderEpubLayoutPreferences.load(widget.bookId);
      if (!mounted) return;
      _setState(() => _epubFeatures = features);
    }
    await _onReplacementChanged();
  }

  Future<void> _readerFloatingAction(String action) async {
    switch (action) {
      case 'search':
        await _showFullSearch();
      case 'replace':
        await _showTextReplacement();
      case 'read_aloud':
        await _openListening();
      case 'auto_scroll':
        _toggleAutoTurn();
      case 'ai_purify':
        _showAiPanel();
      case 'ai_characters':
        await _showReaderCharacters();
      case 'ai_settings':
        await _showReaderAiFeatures();
    }
  }

  void _selectReaderTheme(String mode) {
    _changeMenuSettings(_menuSettings.update({'readThemeMode.v1': mode}));
    _applyReaderTheme(mode);
  }

  void _applyReaderTheme(String mode) {
    final dark =
        mode == 'night' ||
        (mode == 'follow' &&
            MediaQuery.platformBrightnessOf(context) == Brightness.dark);
    _previewPreferences(
      _preferences.copyWith(
        themePreset: dark ? ReaderThemePreset.dark : _dayTheme,
      ),
    );
    unawaited(_savePreferences());
  }

  void _selectReaderAnimation(int index) {
    final styles = [
      ReaderPageTurnStyle.curl,
      ReaderPageTurnStyle.cover,
      ReaderPageTurnStyle.slide,
      ReaderPageTurnStyle.none,
      ...ReaderPageTurnStyle.shaderStyles,
    ];
    _previewPreferences(
      index == 3
          ? _preferences.copyWith(pageMode: ReaderPageMode.scroll)
          : _preferences.copyWith(
              pageMode: ReaderPageMode.paged,
              pageTurnStyle:
                  styles[index >= 5
                      ? index - 1
                      : index == 4
                      ? 3
                      : index.clamp(0, 2)],
              instantSwipeTurn: false,
            ),
    );
    unawaited(_savePreferences());
  }

  Future<void> _readerNarrationParagraph(int direction) async {
    final layout = _chapterLayout;
    if (layout == null || _loading || _narrationParagraphJumping) return;
    final paragraphs = layout.blocks
        .where(
          (block) => block.isProse && !block.isTitle && block.textId != null,
        )
        .toList();
    if (paragraphs.isEmpty) return;
    final offset = _narrationLayoutRange(layout)?.$1 ?? _textOffset;
    var current = paragraphs.lastIndexWhere((block) => block.start <= offset);
    if (current < 0) current = 0;
    final target = current + direction;
    if (target < 0 || target >= paragraphs.length) {
      _showMessage(direction < 0 ? '已到本章首段' : '已到本章末段');
      return;
    }
    final block = paragraphs[target];
    _narrationParagraphJumping = true;
    try {
      final handled = await AudioPlaybackScope.jumpActiveTtsToOffset(
        context,
        bookId: widget.bookId,
        chapterId: _chapter.itemId,
        offset: _ttsOffsetForParagraph(block.textId),
      );
      if (handled || !mounted) return;
      final session = ListeningSession.instance;
      if (!_defaultListenEngineIsSystem &&
          !_defaultListenEngineIsHttp &&
          session.matchesBook(widget.bookId) &&
          session.matchesChapter(_chapter.itemId)) {
        await _openUpstreamListening(
          fromMs: block.startMs,
          textId: block.textId,
          openPage: false,
          keepControls: true,
        );
      } else {
        await _openListening(
          fromMs: block.startMs,
          textId: block.textId,
          keepControls: true,
        );
      }
    } finally {
      _narrationParagraphJumping = false;
    }
  }

  Future<void> _editReaderContent() async {
    final layout = _chapterLayout;
    if (layout == null || _loading) return;
    final displayOffset = _selection?.start ?? _textOffset;
    final block = layout.blockAtOffset(displayOffset);
    if (block == null || !block.isProse || block.isTitle) {
      _showMessage('请长按需要编辑的正文段落');
      return;
    }
    final chapterId = _chapter.itemId;
    final original = _chapterContent;
    final body = original.withoutLeadingTitle(_chapter.title).blocks;
    final bodyIndex = body.indexWhere(
      (element) =>
          element is ChapterParagraph &&
          paragraphUnderlineId(
                paraIndex: element.paraIndex,
                blockIndex: body.indexOf(element),
              ) ==
              block.textId,
    );
    if (bodyIndex < 0) return;
    final paragraph = body[bodyIndex] as ChapterParagraph;
    final text = await showAiTextInputDialog(
      context,
      title: '编辑正文段落',
      initial: paragraph.text,
      hint: '仅保存到本机，不修改书源',
    );
    if (text == null ||
        text == paragraph.text ||
        !mounted ||
        _chapter.itemId != chapterId) {
      return;
    }
    if (!identical(original, _chapterContent)) {
      _showMessage('正文已更新，请重新打开编辑');
      return;
    }
    final blocks = original.blocks.toList();
    final index = blocks.indexOf(paragraph);
    if (index < 0) return;
    blocks[index] = ChapterParagraph(
      text,
      paraIndex: paragraph.paraIndex,
      isImageCaption: paragraph.isImageCaption,
    );
    final edited = ChapterContent(
      blocks: blocks,
      illustrationsChecked: original.illustrationsChecked,
      paragraphIdsChecked: original.paragraphIdsChecked,
      timelineChecked: true,
      blockTypesChecked: original.blockTypesChecked,
    ).toCacheText();
    try {
      final book = ReaderStyleStore.instance.book(widget.bookId);
      final edits = Map<String, dynamic>.from(
        book.values['chapterContentEdits'] as Map? ?? const {},
      );
      edits[chapterId] = edited;
      await _persistProgress();
      await ReaderStyleStore.instance.updateBook(widget.bookId, {
        'chapterContentEdits': edits,
      });
      _chapterCacheRevisions.update(
        chapterId,
        (revision) => revision + 1,
        ifAbsent: () => 1,
      );
      _rememberChapter(chapterId, edited);
      if (!mounted || _chapter.itemId != chapterId) return;
      await AudioPlaybackScope.stopSystemTtsForBook(context, widget.bookId);
      if (!mounted || _chapter.itemId != chapterId) return;
      await _load();
    } catch (e) {
      if (mounted) _showMessage('正文保存失败：$e');
    }
  }
}
