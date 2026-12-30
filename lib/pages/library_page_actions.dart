part of 'library_page.dart';

/// 书架页的动作部分：页头、更多菜单、编辑栏共用的动作，以及打开书籍与
/// 移出书架 / 删除历史。原来都写在 `library_page.dart` 的状态类里，把那个
/// 文件推过了行数预算，按职责挪到这里。
mixin _LibraryPageActions on _LibraryPageStateBase {
  bool _exportingImportedEpub = false;

  ShelfTabScope get _scope => _scopeForTab(_tab);

  ShelfTabScope _scopeForTab(int tab) => switch (tab) {
    1 => ShelfTabScope.history,
    2 => ShelfTabScope.collection,
    _ => ShelfTabScope.shelf,
  };

  /// 当前 tab 持久化的分类原值；只给分类弹层的选中态用。
  String get _rawCategory => ShelfViewStore.instance.categoryOf(_scope);

  /// 当前 tab 实际参与过滤的分类。分组未就绪时 [ShelfGroupStore.resolveCategory]
  /// 返回 null：此时必须降级成「全部」，否则持久化的组 id 在
  /// [ShelfGroupStore.matchesKey] 里永远匹配不到（未就绪时 `groupOfKey` 恒为
  /// `_unfiled`），书架 / 收藏 / 历史会整页为空（design D-M4）。
  String get _category => _categoryForTab(_tab);

  String _categoryForTab(int tab) =>
      ShelfGroupStore.instance.resolveCategory(
        ShelfViewStore.instance.categoryOf(_scopeForTab(tab)),
      ) ??
      ShelfCategory.all;

  /// 分类弹层的选中值：就绪时用解析后的分类（已删除的组回落到全部），
  /// 未就绪时保留原值，弹层自己显示只读提示。
  String get _categoryForSheet =>
      ShelfGroupStore.instance.resolveCategory(_rawCategory) ?? _rawCategory;

  int get _activeFilters => _activeFiltersForTab(_tab);

  int _activeFiltersForTab(int tab) {
    if (tab == 1) return 0;
    final state = ShelfViewStore.instance.state;
    return (state.sort != ShelfSort.recentRead ? 1 : 0) +
        (state.filter != ShelfReadingFilter.all ? 1 : 0) +
        (tab == 0 && state.creation != ShelfCreationFilter.all ? 1 : 0) +
        (state.source != ShelfSourceFilter.all ? 1 : 0);
  }

  void _selectTab(int tab) {
    if (tab == _tab || tab < 0 || tab >= _tabTitles.length) return;
    _backCoordinator?.resetExit();
    setState(() {
      _tab = tab;
      _classicFilterExpanded = false;
      // 编辑态与选中集合属于当前 tab，切 tab 时回到浏览态。
      _setEditing(false);
      _selected.clear();
    });
    if (tab == 0) unawaited(_refreshUpdates());
  }

  void _toggleShelfSearch() {
    _backCoordinator?.resetExit();
    setState(() {
      if (_shelfSearchOpen) {
        _shelfSearchOpen = false;
        _shelfSearchQuery = '';
        _pruneFolderSelection();
        _shelfSearchController.clear();
        _shelfSearchFocusNode.unfocus();
      } else {
        _classicFilterExpanded = false;
        _shelfSearchOpen = true;
      }
    });
    if (_shelfSearchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _shelfSearchOpen) _shelfSearchFocusNode.requestFocus();
      });
    }
  }

  void _updateShelfSearch(String query) {
    if (_shelfSearchQuery == query) return;
    setState(() {
      _shelfSearchQuery = query;
      _pruneFolderSelection();
    });
  }

  void _clearShelfSearch() {
    _shelfSearchController.clear();
    _updateShelfSearch('');
  }

  void _setShelfKindFilter(String? kind) {
    setState(() {
      _shelfKindFilter = kind;
      _pruneFolderSelection();
    });
  }

  Future<void> _selectCategory(String category) async {
    await _persist(
      () => ShelfViewStore.instance.setCategoryOf(_scope, category),
      message: '分类已更新，但未能保存',
    );
  }

  bool get _hasShelfSearch => _shelfSearchQuery.trim().isNotEmpty;

  String? _groupNameForKey(String contentKey) {
    final store = ShelfGroupStore.instance;
    if (!store.isReady) return null;
    final group = store.groupOfKey(contentKey);
    if (group == ShelfCategory.unfiled) return null;
    return store.nameOf(group);
  }

  bool get _allSelectedPinned {
    final selected = _selectedShelfEntries;
    return selected.isNotEmpty && selected.every((entry) => entry.pinned);
  }

  List<_ShelfEntry> get _selectedShelfEntries {
    return [
      for (final entry in _selectionSource)
        if (_selected.contains(entry.selectionKey)) entry,
    ];
  }

  Future<void> _togglePinSelected() async {
    final selected = _selectedShelfEntries;
    if (selected.isEmpty) return;
    final pin = !selected.every((entry) => entry.pinned);
    final keys = [for (final entry in selected) ShelfStore.keyOf(entry.item)];
    try {
      await ShelfStore.instance.setPinnedKeys(keys, pinned: pin);
      if (!mounted) return;
      _exitEdit();
      _showSnack(
        pin ? '已置顶 ${selected.length} 本' : '已取消置顶 ${selected.length} 本',
      );
    } catch (_) {
      if (mounted) _showSnack('更新置顶状态失败，请重试');
    }
  }

  Future<void> _togglePinSingle(_ShelfEntry entry) async {
    try {
      final pinned = await ShelfStore.instance.togglePin(entry.item);
      if (mounted) {
        _showSnack(pinned ? '已置顶《${entry.title}》' : '已取消置顶《${entry.title}》');
      }
    } catch (_) {
      if (mounted) _showSnack('更新置顶状态失败，请重试');
    }
  }

  String get _selectionUnit {
    if (_tab == 2) return '部';
    if (_tab != 0 || _selected.isEmpty) return '本';
    final selected = _selectedShelfEntries;
    final videos = selected.where((e) => isVideoKind(e.item.kind)).length;
    if (videos == 0) return '本';
    return videos == selected.length ? '部' : '项';
  }

  bool get _canExportSelected => _selectedShelfEntries.isNotEmpty;

  Future<void> _exportSelectedBooks() async {
    final selected = _selectedShelfEntries;
    if (selected.isEmpty) return;
    if (selected.length == 1) {
      _exitEdit();
      await _exportShelfBook(selected.single);
      return;
    }
    final books = selected.where((entry) => entry.item.kind == 'book').toList();
    final started = await showBatchBookExportFlow(
      context,
      library: _cachedLibrary,
      media: [
        for (final entry in selected)
          if (entry.item.kind != 'book') (item: entry.item, cached: null),
      ],
      books: [
        for (final entry in books)
          (
            title: entry.item.title,
            hasCache: () async {
              final item = entry.item;
              if (ImportedBookStore.isLocalBookId(item.id)) return true;
              final key = historyStorageKeyFor(
                item.seriesId ?? item.id,
                'book',
                source: item.source,
              );
              return (await _cachedLibrary.novels.cachedChapterIds(
                key,
              )).isNotEmpty;
            },
            loadCatalog: (range) => BookExportSourceResolver.loadCatalog(
              item: entry.item,
              refreshDirectory: range.mode == BookExportRangeMode.all,
              cacheStore: _cachedLibrary.novels,
            ),
          ),
      ],
    );
    if (started && mounted && _editing) _exitEdit();
  }

  Future<void> _editSelectedBookInfo() async {
    final selected = _selectedShelfEntries;
    if (selected.length != 1) return;
    final target = selected.single;
    _exitEdit();
    await _editBookInfo(target);
  }

  Future<void> _editBookInfo(_ShelfEntry entry) async {
    final record =
        ShelfStore.instance.recordOf(entry.item) ?? entry.toShelfRecord();
    try {
      final saved = await showShelfBookEditSheet(context, record: record);
      if (saved && mounted) {
        _load();
        _showSnack('已保存书籍信息');
      }
    } catch (error) {
      if (mounted) {
        _showSnack(error is FormatException ? error.message : '保存失败，请重试');
      }
    }
  }

  Future<void> _openBookQuickActions(_ShelfEntry entry) async {
    if (_editing || _tab == 1) return;
    final groupName = _groupNameForKey(entry.contentKey);
    final action = await showShelfBookQuickActions(
      context,
      item: entry.item,
      pinned: entry.pinned,
      groupName: groupName,
      readingText: entry.readingText,
      cache: widget.cacheStore,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case ShelfQuickAction.pinToggle:
        await _togglePinSingle(entry);
      case ShelfQuickAction.editInfo:
        await _editBookInfo(entry);
      case ShelfQuickAction.switchSource:
        await switchLegadoShelfBook(context, entry.item);
      case ShelfQuickAction.cacheChapters:
        await showShelfLegadoCacheSheet(
          context,
          item: entry.item,
          cache: widget.cacheStore,
        );
      case ShelfQuickAction.checkUpdates:
        await _refreshLegadoBook(entry.item);
      case ShelfQuickAction.linkOriginalFile:
        await _linkOriginalFile(entry.item);
      case ShelfQuickAction.moveCategory:
        await _moveSingleToCategory(entry);
      case ShelfQuickAction.exportEpub:
      case ShelfQuickAction.exportMedia:
        await _exportShelfBook(entry);
      case ShelfQuickAction.remove:
        await _removeSingleFromShelf(entry);
    }
  }

  Future<void> _linkOriginalFile(MediaItem item) async {
    if (_importingBook) return;
    setState(() => _importingBook = true);
    try {
      final actions = LocalBookUpdateActions(context);
      final updated = await ImportedBookStore.instance.linkOriginalFile(
        item.id,
        beforeMigrate: actions.beforeMigrate,
        confirmEditConflicts: actions.confirmEditConflicts,
        confirm: (name) async {
          if (!mounted) return false;
          return await showDialog<bool>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: const Text('关联原文件'),
                  scrollable: true,
                  content: Text(
                    '用「$name」更新《${item.title}》的正文和目录？\n\n以后每次打开都会检查这个文件。原文件不会被修改，无法读取时会保留上次的副本。',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(dialogContext, true),
                      child: const Text('关联并更新'),
                    ),
                  ],
                ),
              ) ??
              false;
        },
        selectTxtEncoding: (name) async =>
            mounted ? _selectImportTxtEncoding(name) : null,
      );
      if (updated == null) return;
      await onLocalBookUpdated(updated);
      if (mounted) {
        _load();
        _showSnack('已关联原文件并更新书籍');
      }
    } catch (error) {
      if (mounted) {
        _showSnack(error is FormatException ? error.message : '无法关联原文件，已保留原书');
      }
    } finally {
      if (mounted) setState(() => _importingBook = false);
    }
  }

  Future<void> _exportShelfBook(_ShelfEntry entry) async {
    if (_exportingImportedEpub) return;
    if (entry.item.kind != 'book') {
      await showBatchBookExportFlow(
        context,
        books: const [],
        library: _cachedLibrary,
        media: [(item: entry.item, cached: null)],
      );
      return;
    }
    _exportingImportedEpub = true;
    try {
      await showBookExportFlow(
        context,
        item: entry.item,
        authorOverride: entry.item.author,
        coverOverride: entry.item.cover,
      );
    } finally {
      _exportingImportedEpub = false;
    }
  }

  Future<void> _moveSingleToCategory(_ShelfEntry entry) async {
    final store = ShelfGroupStore.instance;
    if (!store.isReady) {
      _showSnack('分类暂不可用，请稍后再试');
      return;
    }
    final category = await chooseShelfCategory(
      context,
      store: store,
      selected: store.groupOfKey(entry.contentKey),
      reduceMotion: _reduceMotion,
    );
    if (!mounted || category == null) return;
    try {
      await store.assignKeys([entry.contentKey], category);
      if (mounted) _showSnack('已移至「${store.nameOf(category)}」');
    } catch (error) {
      if (mounted) {
        _showSnack(error is FormatException ? error.message : '移动分类失败，请重试');
      }
    }
  }

  Future<void> _removeSingleFromShelf(_ShelfEntry entry) async {
    setState(() {
      _selected
        ..clear()
        ..add(entry.selectionKey);
    });
    await _removeFromShelf();
  }

  Widget _buildShelfGroupStrip(int tab) {
    if (tab == 0 && ShelfViewStore.instance.state.showFolders) {
      return _insideFolder && !_editing
          ? _folderBackButton()
          : const SizedBox.shrink();
    }
    final store = ShelfGroupStore.instance;
    if (tab != 0 ||
        _editing ||
        !store.isReady ||
        (store.groups.isEmpty && _shelf.isEmpty)) {
      return const SizedBox.shrink();
    }
    final counts = <String, int>{};
    var unfiledCount = 0;
    for (final entry in _shelf) {
      if (!DramaFeaturePreferences.allowsKind(entry.item.kind)) continue;
      final group = store.groupOfKey(entry.contentKey);
      if (group == ShelfCategory.unfiled) {
        unfiledCount++;
      } else {
        counts[group] = (counts[group] ?? 0) + 1;
      }
    }
    final total = _shelf
        .where((e) => DramaFeaturePreferences.allowsKind(e.item.kind))
        .length;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: ShelfGroupStrip(
        selected: _categoryForTab(tab),
        groups: store.groups,
        counts: counts,
        totalCount: total,
        unfiledCount: unfiledCount,
        onSelect: _selectCategory,
        onManage: _openCategorySheet,
      ),
    );
  }

  Widget _folderBackButton({bool showName = false}) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      key: const Key('shelf-folder-back'),
      icon: const Icon(Icons.arrow_back, size: 18),
      label: Text(
        showName
            ? '返回书架 · ${ShelfGroupStore.instance.nameOf(_categoryForTab(0))}'
            : '返回书架',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onPressed: () => _selectCategory(ShelfCategory.all),
    ),
  );

  Widget _buildShelfSearchBar(int tab) {
    if (_editing || tab == 1) return const SizedBox.shrink();
    return ShelfSearchBar(
      visible: _shelfSearchOpen,
      controller: _shelfSearchController,
      focusNode: _shelfSearchFocusNode,
      onChanged: _updateShelfSearch,
      onClear: _clearShelfSearch,
      onClose: _toggleShelfSearch,
    );
  }

  Widget? _itemActionButton(_ShelfEntry entry, {bool onCover = false}) {
    if (_editing || _tab == 1) return null;
    if (onCover && !LegadoReaderBridge.isLegadoItem(entry.item)) return null;
    final palette = HomePalette.of(context);
    return IconButton(
      key: Key('shelf-item-actions-${entry.contentKey}'),
      tooltip: '书籍操作',
      onPressed: () => unawaited(_openBookQuickActions(entry)),
      visualDensity: VisualDensity.compact,
      constraints: onCover
          ? const BoxConstraints.tightFor(width: 48, height: 48)
          : const BoxConstraints(minWidth: 32, minHeight: 32),
      padding: EdgeInsets.zero,
      icon: onCover
          ? const CircleAvatar(
              radius: 13,
              backgroundColor: Colors.black54,
              child: Icon(Icons.more_horiz, size: 18, color: Colors.white),
            )
          : Icon(Icons.more_vert, size: 18, color: palette.muted),
    );
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _persist(
    Future<void> Function() action, {
    String message = '设置已更新，但未能保存',
  }) async {
    try {
      await action();
    } catch (_) {
      _showSnack(message);
    }
  }

  Future<void> _openViewSheet({
    ShelfViewTarget target = ShelfViewTarget.all,
  }) async {
    final view = ShelfViewStore.instance;
    await showJellySheet<void>(
      context: context,
      reduceMotion: _reduceMotion,
      heightFactor: .86,
      builder: (sheet) => ListenableBuilder(
        listenable: view,
        builder: (context, _) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: ShelfViewOptions(
            target: target,
            mode: view.mode,
            onModeChanged: (mode) =>
                _persist(() => view.setMode(mode), message: '布局已更新，但未能保存'),
            density: view.state.density,
            onDensityChanged: (density) =>
                _persist(() => view.setGridDensity(density)),
            preferences: view.shelfPreferences,
            onPreferencesChanged: (preferences) =>
                _persist(() => view.setShelfPreferences(preferences)),
            gridViewport: _gridViewport,
            onShowLayoutOptions: target == ShelfViewTarget.collection
                ? () {
                    Navigator.pop(sheet);
                    unawaited(_openViewSheet());
                  }
                : null,
          ),
        ),
      ),
    );
  }

  Future<void> _openFilterSheet() async {
    final view = ShelfViewStore.instance;
    await showJellySheet<void>(
      context: context,
      reduceMotion: _reduceMotion,
      heightFactor: .82,
      builder: (sheet) => ListenableBuilder(
        listenable: view,
        builder: (context, _) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: ShelfFilterOptions(
            sort: view.state.sort,
            reading: view.state.filter,
            creation: view.state.creation,
            source: view.state.source,
            cachedAvailable: _cacheScanComplete,
            onSort: (value) => _persist(() => view.setSort(value)),
            onReading: (value) => _persist(() => view.setFilter(value)),
            onCreation: _tab == 0
                ? (value) => _persist(() => view.setCreation(value))
                : null,
            onSource: (value) => _persist(() => view.setSource(value)),
          ),
        ),
      ),
    );
  }

  Future<void> _openCategorySheet() async {
    final store = ShelfGroupStore.instance;
    final scope = _scope;
    final items = [for (final entry in _entriesForScope(scope)) entry.item];
    final result = await showShelfGroupsSheet(
      context,
      store: store,
      selected: _categoryForSheet,
      reduceMotion: _reduceMotion,
      items: items,
      showFolders: scope == ShelfTabScope.shelf && !_editing
          ? ShelfViewStore.instance.state.showFolders
          : null,
      onShowFolders: (enabled) => unawaited(
        _persist(() => ShelfViewStore.instance.setShowFolders(enabled)),
      ),
    );
    if (!mounted || result == null || !store.isReady) return;
    await _persist(
      () => ShelfViewStore.instance.setCategoryOf(scope, result),
      message: '分类已更新，但未能保存',
    );
  }

  Future<void> _clearFilters() async {
    final view = ShelfViewStore.instance;
    final scope = _scope;
    final keepFolder = _insideFolder;
    // Apply all choices in the same frame. The store queues disk writes so
    // a later tap cannot be undone by a reset waiting on an earlier write.
    final pending = Future.wait([
      _persist(() => view.setSort(ShelfSort.recentRead)),
      _persist(() => view.setFilter(ShelfReadingFilter.all)),
      if (scope == ShelfTabScope.shelf)
        _persist(() => view.setCreation(ShelfCreationFilter.all)),
      _persist(() => view.setSource(ShelfSourceFilter.all)),
      if (!keepFolder)
        _persist(() => view.setCategoryOf(scope, ShelfCategory.all)),
    ]);
    _shelfSearchController.clear();
    setState(() {
      if (_tab == 2) _collectionFilter = null;
      if (_tab == 0) _shelfKindFilter = null;
      _shelfSearchQuery = '';
      _shelfSearchOpen = false;
      _pruneFolderSelection();
    });
    await pending;
  }

  Future<void> _openMoreMenu(BuildContext anchor) async {
    final action = await showGlassMenu<_MenuAction>(
      context: anchor,
      reduceMotion: _reduceMotion,
      builder: (menu) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final value in _MenuAction.values)
            if (value != _MenuAction.updateFanqie || !isLinuxDesktop)
              GlassMenuItem(
                key: Key('library-menu-${value.name}'),
                label: value.label,
                icon: value.icon,
                order: value.index,
                enabled:
                    value != _MenuAction.clearHistory ||
                    _browseHistory.isNotEmpty,
                onPressed: () => Navigator.pop(menu, value),
              ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _MenuAction.importBook:
        await _importLocalBook();
      case _MenuAction.updateFanqie:
        await _updateFanqieShelf();
      case _MenuAction.cachedBooks:
        _openCachedBooks();
      case _MenuAction.clearHistory:
        await _confirmClear();
    }
  }

  Future<void> _updateFanqieShelf() async {
    final count = await Navigator.of(context).push<int>(
      MaterialPageRoute(builder: (_) => const FanqieShelfUpdatePage()),
    );
    if (mounted && count != null) {
      _showSnack(count == 0 ? '所选小说已在书架中' : '已添加 $count 本小说到书架');
    }
  }

  Future<void> _importLocalBook() async {
    if (_importingBook) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            key: const ValueKey('local-book-import-sheet'),
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(
                title: Text(
                  '导入本地书籍',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '支持 TXT / EPUB / PDF / MOBI / AZW3 批量多选与文件夹扫描导入',
                ),
              ),
              const Divider(height: 1),
              ListTile(
                key: const ValueKey('local-import-files'),
                leading: const Icon(LucideIcons.files),
                title: const Text('选择文件导入（支持多选）'),
                subtitle: const Text(
                  '选择 1 本或多本 TXT / EPUB / PDF / MOBI / AZW3 文件',
                ),
                onTap: () => Navigator.pop(sheetContext, 'files'),
              ),
              if (supportsLocalFolderImport)
                ListTile(
                  key: const ValueKey('local-import-folder'),
                  leading: const Icon(LucideIcons.folder_search),
                  title: const Text('扫描文件夹导入'),
                  subtitle: const Text(
                    '递归扫描文件夹内 TXT / EPUB / PDF / MOBI / AZW3 并自动去重',
                  ),
                  onTap: () => Navigator.pop(sheetContext, 'folder'),
                ),
              ListTile(
                key: const ValueKey('local-import-toc-rules'),
                leading: const Icon(LucideIcons.list_tree),
                title: const Text('TXT 目录规则设置'),
                subtitle: const Text('管理内置/自定义分章正则与 Legado 规则'),
                onTap: () => Navigator.pop(sheetContext, 'rules'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'rules') {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => const TxtTocRulesPage()),
      );
      return;
    }
    setState(() => _importingBook = true);
    try {
      List<PickedBookDescriptor>? descriptors;
      var folderTruncated = false;
      String? folderName;
      if (choice == 'folder') {
        final folder = await ImportedBookStore.instance.pickBookFolder();
        if (folder == null) return;
        folderName = folder.folderName;
        folderTruncated = folder.truncated;
        descriptors = folder.files;
        if (descriptors.isEmpty) {
          if (mounted) _showSnack('文件夹「$folderName」中未找到 TXT 或 EPUB 文件');
          return;
        }
      } else {
        descriptors = await ImportedBookStore.instance.pickBookFiles();
        if (descriptors == null || descriptors.isEmpty) return;
      }
      if (!mounted) {
        await ImportedBookStore.instance.releasePickedBooks();
        return;
      }
      await _runBatchImport(
        descriptors,
        folderName: folderName,
        folderTruncated: folderTruncated,
      );
    } catch (e) {
      if (mounted) {
        final message = e is FormatException ? e.message : '请重试';
        _showSnack('导入失败：$message');
      }
    } finally {
      if (mounted) setState(() => _importingBook = false);
    }
  }

  Future<void> _runBatchImport(
    List<PickedBookDescriptor> descriptors, {
    String? folderName,
    bool folderTruncated = false,
  }) async {
    var cancelled = false;
    final progressNotifier = ValueNotifier<BatchImportProgress>(
      BatchImportProgress(
        currentIndex: 0,
        total: descriptors.length,
        currentName: descriptors.first.name,
        importedCount: 0,
        skippedCount: 0,
        failedCount: 0,
      ),
    );
    BuildContext? dialogContext;
    if (descriptors.length > 1 && mounted) {
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) {
            dialogContext = ctx;
            return ValueListenableBuilder<BatchImportProgress>(
              valueListenable: progressNotifier,
              builder: (_, p, _) => AlertDialog(
                key: const ValueKey('local-batch-import-progress'),
                title: Text(
                  folderName != null ? '正在导入文件夹：$folderName' : '正在批量导入书籍',
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LinearProgressIndicator(
                      value: p.total > 0 ? p.currentIndex / p.total : null,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '正在处理 (${p.currentIndex}/${p.total})：${p.currentName}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '成功 ${p.importedCount} · 跳过重复 ${p.skippedCount} · 失败 ${p.failedCount}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
                actions: [
                  TextButton(
                    key: const ValueKey('local-batch-import-cancel'),
                    onPressed: () => cancelled = true,
                    child: const Text('停止导入'),
                  ),
                ],
              ),
            );
          },
        ),
      );
    }
    BatchImportResult result;
    try {
      result = await ImportedBookStore.instance.importBatch(
        descriptors,
        onProgress: (p) => progressNotifier.value = p,
        isCancelled: () => cancelled,
        onBookImported: (book) async {
          await ShelfStore.instance.add(book.toMediaItem());
        },
        selectTxtEncoding: _selectImportTxtEncoding,
      );
    } finally {
      if (dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
      }
      progressNotifier.dispose();
    }
    if (!mounted) return;
    if (result.imported.isNotEmpty) _load();
    if (result.grantLimitedCopies.isEmpty &&
        descriptors.length == 1 &&
        result.imported.length == 1 &&
        result.failures.isEmpty) {
      _showSnack('已导入《${result.imported.first.title}》');
      return;
    }
    if (result.grantLimitedCopies.isEmpty &&
        result.failures.isEmpty &&
        result.skippedDuplicates.isEmpty &&
        !folderTruncated) {
      _showSnack('已批量导入 ${result.imported.length} 本书籍');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('local-batch-import-summary'),
        title: Text(result.cancelled ? '批量导入已停止' : '批量导入完成'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '成功导入 ${result.imported.length} 本'
                  '${result.skippedDuplicates.isNotEmpty ? '，跳过重复 ${result.skippedDuplicates.length} 本' : ''}'
                  '${result.failures.isNotEmpty ? '，失败 ${result.failures.length} 本' : ''}。',
                ),
                if (result.grantLimitedCopies.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    '系统文件授权名额不足，以下 ${result.grantLimitedCopies.length} 本书只导入了副本，原文件修改后不会自动更新。',
                  ),
                  SelectableText(result.grantLimitedCopies.join('\n')),
                ],
                if (folderTruncated)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text(
                      '注：文件夹文件过多，本次最多扫描前 500 本。',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                if (result.failures.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  const Text(
                    '失败明细：',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  for (final f in result.failures.take(10))
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '• ${f.name}：${f.reason}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<TxtEncoding?> _selectImportTxtEncoding(String fileName) =>
      showDialog<TxtEncoding>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          key: const ValueKey('txt-import-encoding-dialog'),
          title: const Text('请选择 TXT 编码'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('无法可靠判断「$fileName」的编码，请选择原文件使用的编码。'),
                for (final encoding in const [
                  TxtEncoding.utf8,
                  TxtEncoding.utf16Le,
                  TxtEncoding.utf16Be,
                  TxtEncoding.gbk,
                ])
                  ListTile(
                    key: ValueKey('txt-import-encoding-${encoding.name}'),
                    title: Text(encoding.label),
                    onTap: () => Navigator.pop(dialogContext, encoding),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消此文件'),
            ),
          ],
        ),
      );

  void _openSearch() {
    unawaited(openBookSourceSearch(context));
  }

  /// 优先用缓存续读；未命中时保留离线阅读与详情页加载入口。
  ///
  /// 书旗离线缓存使用独立命名空间；未命中时仍进书旗详情，不进入番茄续读。
  Future<void> _open(MediaItem item, {bool importedResume = false}) async {
    // Acquire before the first preference/cache await. Keep it through the
    // pushed route's lifetime so taps during loading cannot stack readers.
    if (_openingBook) return;
    _openingBook = true;
    try {
      await _openEntry(item, importedResume: importedResume);
    } finally {
      _openingBook = false;
    }
  }

  Future<void> _openEntry(
    MediaItem item, {
    required bool importedResume,
  }) async {
    if (await RssReaderBridge.openFromShelfOrHistory(context, item) ||
        !mounted) {
      return;
    }
    if (LegadoReaderBridge.isLegadoItem(item)) {
      await openBookDetail(context, item, entry: BookOpenEntry.shelf);
      return;
    }
    final preferences = BookOpenPreferences.instance;
    await preferences.load();
    if (!mounted) return;
    final directReader = preferences.shelfDirectReader.value;
    if (isShuqiItem(item)) {
      if (directReader && (await _openCached(item) || !mounted)) return;
      if (directReader &&
          await openRecentBook(
            context,
            item,
            cache: widget.cacheStore,
            readerStore: widget.readerStore,
            directoryLoader: widget.directoryLoader,
            readerBuilder: widget.debugRecentReaderBuilder,
          )) {
        return;
      }
      if (!mounted) return;
      await openBookDetail(context, item, entry: BookOpenEntry.shelf);
      return;
    }
    if (ImportedBookStore.isLocalBookId(item.id)) {
      await _openLocalBook(item);
      return;
    }
    final offlineOnly =
        item.kind == 'manga' &&
        !(await (widget.connectivity ?? currentConnectivity)()).online;
    if (!mounted) return;
    if (directReader &&
        await openRecentBook(
          context,
          item,
          cache: widget.cacheStore,
          readerStore: widget.readerStore,
          directoryLoader: widget.directoryLoader,
          offlineOnly: offlineOnly,
          readerBuilder: widget.debugRecentReaderBuilder,
        )) {
      return;
    }
    if (!mounted) return;
    if (directReader && await _openCached(item)) return;
    if (!mounted) return;
    if (importedResume && PluginManager.instance.usesCore(item.source)) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(
            item: item,
            readerStore: widget.readerStore,
            autoOpenReader: directReader,
          ),
        ),
      );
      return;
    }
    await openBookDetail(context, item, entry: BookOpenEntry.shelf);
  }

  Future<void> _openLocalBook(MediaItem item) async {
    final opened = await openLocalBook(
      context,
      item,
      readerStore: widget.readerStore,
    );
    if (!opened && mounted && ModalRoute.of(context)?.isCurrent != false) {
      _showSnack('本地书籍文件不可用');
    }
  }

  /// 仅无网且来源对应的章节缓存可用时，才抢在联网详情页前面。
  Future<bool> _openCached(MediaItem item) async {
    final cache = widget.cacheStore ?? ChapterCacheStore.instance;
    final book = await cachedBookForOfflineOpen(
      item,
      cache: cache,
      connectivity: await (widget.connectivity ?? currentConnectivity)(),
    );
    if (book == null || !mounted) return false;
    return openCachedBook(
      context,
      book: book,
      cache: cache,
      readerStore: widget.readerStore,
      shelfItem: item,
    );
  }

  /// 空书架上的「查看离线缓存」入口：书架空不等于本地没内容。
  void _openCachedBooks() => _selectTab(_cachedTabIndex);

  List<_ShelfEntry> _entriesForScope(ShelfTabScope scope) => switch (scope) {
    ShelfTabScope.history => _browseHistory,
    ShelfTabScope.collection => _collection,
    ShelfTabScope.shelf => _shelf,
  };

  /// 当前 tab 的可见条目：历史只按分类过滤、保持时间倒序；书架与收藏走
  /// 同一套排序 / 阅读状态 / 来源 / 分类投影（收藏先按 video/manju 过滤）。
  @override
  List<_ShelfEntry> get _visibleEntries => _contentForTab(_tab).books;

  /// 邻页预览只读取目标 tab 的投影，不提前切换当前索引或触发副作用。
  _ShelfContent _contentForTab(int tab) {
    if (tab == _cachedTabIndex) return const _ShelfContent.plain([]);
    final category = _categoryForTab(tab);
    final view = ShelfViewStore.instance.state;
    final entryRevision = switch (tab) {
      1 => _historyEntriesRevision,
      2 => _collectionEntriesRevision,
      _ => _shelfEntriesRevision,
    };
    final projectionKey = (
      tab: tab,
      entryRevision: entryRevision,
      view: view,
      category: category,
      searchQuery: _shelfSearchQuery,
      shelfKindFilter: _shelfKindFilter,
      collectionFilter: _collectionFilter,
      dramaVisible: DramaFeaturePreferences.visible,
      groupRevision: ShelfGroupStore.instance.isReady
          ? _groupChanges.value
          : -1,
      cacheScanRevision: _cacheScanRevision,
      cacheScanComplete: _cacheScanComplete,
    );
    final cached = _visibleEntriesCache[tab];
    if (cached != null && cached.key == projectionKey) {
      return cached.content;
    }

    final facts = ShelfFilterFacts(
      cachedContentKeys: _cachedContentKeys,
      cacheScanComplete: _cacheScanComplete,
    );
    final store = ShelfGroupStore.instance;
    late final List<_ShelfEntry> entries;
    switch (tab) {
      case 1:
        entries = [
          for (final entry in _browseHistory)
            if (DramaFeaturePreferences.allowsKind(entry.item.kind) &&
                store.matchesKey(entry.contentKey, entry.author, category))
              entry,
        ];
        break;
      case 2:
        final rows = [
          for (final entry in _collection)
            if (_collectionFilter == null || entry.kind == _collectionFilter)
              entry,
        ];
        entries = ShelfProjection.apply(
          rows,
          sort: view.sort,
          reading: view.filter,
          source: view.source,
          category: category,
          facts: facts,
          categories: store,
          searchQuery: _shelfSearchQuery,
          groupNameOf: _groupNameForKey,
        );
        break;
      default:
        entries = ShelfProjection.apply(
          _shelfKindFilter == null &&
                  view.creation == ShelfCreationFilter.all &&
                  DramaFeaturePreferences.visible
              ? _shelf
              : _shelf.where(
                  (entry) =>
                      DramaFeaturePreferences.allowsKind(entry.kind) &&
                      view.creation.matches(entry.item.creationStatus) &&
                      (_shelfKindFilter == null ||
                          entry.kind == _shelfKindFilter),
                ),
          sort: view.sort,
          reading: view.filter,
          source: view.source,
          category: category,
          facts: facts,
          categories: store,
          searchQuery: _shelfSearchQuery,
          groupNameOf: _groupNameForKey,
        );
        break;
    }
    final content =
        tab == 0 &&
            view.showFolders &&
            store.isReady &&
            category == ShelfCategory.all &&
            !_hasShelfSearch
        ? _ShelfContent.grouped(
            entries,
            store,
            includeEmpty:
                view.filter == ShelfReadingFilter.all &&
                view.creation == ShelfCreationFilter.all &&
                view.source == ShelfSourceFilter.all &&
                _shelfKindFilter == null,
          )
        : _ShelfContent.plain(entries);
    _visibleEntriesCache[tab] = _VisibleEntriesCache(
      key: projectionKey,
      content: content,
    );
    final debugCounter = widget.debugVisibleProjectionBuildCount;
    if (debugCounter != null) debugCounter.value++;
    return content;
  }

  bool get _allSelected {
    final entries = _visibleEntries;
    return entries.isNotEmpty &&
        entries.every((entry) => _selected.contains(entry.selectionKey));
  }

  void _toggleSelected(_ShelfEntry entry) {
    setState(() {
      if (!_selected.add(entry.selectionKey)) {
        _selected.remove(entry.selectionKey);
      }
    });
  }

  void _toggleSelectAll() {
    final entries = _visibleEntries;
    final keys = [for (final entry in entries) entry.selectionKey];
    final allSelected = _allSelected;
    setState(() {
      // 取消只作用于当前可见条目：筛选态下不悄悄清掉看不见的选择。
      if (allSelected) {
        _selected.removeAll(keys);
      } else {
        _selected.addAll(keys);
      }
    });
  }

  void _enterEdit([_ShelfEntry? entry]) {
    setState(() {
      _setEditing(true);
      if (entry != null) _selected.add(entry.selectionKey);
    });
  }

  void _exitEdit() {
    setState(() {
      _setEditing(false);
      _selected.clear();
    });
  }

  /// 非编辑态长按条目：触感反馈后进编辑态并选中该项。
  void _longPress(_ShelfEntry entry) {
    if (HapticPreferences.instance.value) {
      HapticFeedback.mediumImpact();
    }
    _enterEdit(entry);
  }

  _ShelfEntry? _entryForItem(MediaItem item) {
    final key = ShelfIdentity.contentKeyOf(item);
    for (final entry in _visibleEntries) {
      if (entry.contentKey == key) return entry;
    }
    return null;
  }

  void _tap(_ShelfEntry entry) {
    if (!DramaFeaturePreferences.allowsKind(entry.item.kind)) return;
    if (_editing) {
      _toggleSelected(entry);
    } else {
      _open(entry.item, importedResume: entry.importedResume);
    }
  }

  void _tapItem(MediaItem item) {
    final entry = _entryForItem(item);
    if (entry != null) _tap(entry);
  }

  void _longPressItem(MediaItem item) {
    final entry = _entryForItem(item);
    if (entry != null) _longPress(entry);
  }

  Future<void> _moveToCategory() async {
    if (_assigningCategory) return;
    final scope = _scope;
    final keys = {
      for (final entry in _selectionSource)
        if (_selected.contains(entry.selectionKey)) entry.contentKey,
    };
    if (keys.isEmpty) return;
    final store = ShelfGroupStore.instance;
    if (!store.isReady) {
      _showSnack('分类暂不可用，请稍后再试');
      return;
    }
    final groups = {for (final key in keys) store.groupOfKey(key)};
    setState(() => _assigningCategory = true);
    try {
      final category = await chooseShelfCategory(
        context,
        store: store,
        selected: groups.length == 1 ? groups.single : ShelfCategory.all,
        reduceMotion: _reduceMotion,
      );
      if (!mounted || category == null || _scope != scope || !_editing) return;
      if (_folderMode && !setEquals(_selected, keys)) return;
      await store.assignKeys(keys, category);
      if (!mounted) return;
      // A completed write must not dismiss a newer selection or another tab.
      if (_scope == scope &&
          _editing &&
          (setEquals(_selected, keys) || (_folderMode && _selected.isEmpty))) {
        _exitEdit();
      }
      _showSnack('已移至「${store.nameOf(category)}」');
    } catch (error, stack) {
      AppLog.w('shelf', '移动分类失败', error: error, stack: stack);
      _showSnack(error is FormatException ? error.message : '移动分类失败，请重试');
    } finally {
      if (mounted) setState(() => _assigningCategory = false);
    }
  }

  /// 书架 / 收藏 tab 的「移出书架」：只把条目移出本地收藏库，阅读
  /// 历史保留；本地导入书的文件也保留，保证从历史记录仍能打开（#778）。
  ///
  /// 直接移出，在提示中说明阅读记录会保留，并提供限时撤销。
  Future<void> _removeFromShelf() async {
    final fromCollection = _tab == 2;
    final selected = _selectedShelfEntries;
    if (selected.isEmpty) return;
    // 撤销要按原 addedAt / pinnedAt / note / editedFields 恢复：移出前把 ShelfRecord 快照留在闭包里。
    final records = [for (final entry in selected) entry.toShelfRecord()];
    final keys = [for (final entry in selected) ShelfStore.keyOf(entry.item)];
    final localKeys = [
      for (final entry in selected)
        if (entry.isLocal) entry.contentKey,
    ];
    final removed = {for (final entry in selected) entry.selectionKey};
    // The list is updated before the write lands: leaving the selection on
    // screen until the disk round trip finishes reads as a dead button.
    _exitEdit();
    setState(() {
      if (fromCollection) {
        _collection = [
          for (final entry in _collection)
            if (!removed.contains(entry.selectionKey)) entry,
        ];
        _collectionEntriesRevision++;
        _invalidateVisibleEntries(2);
      } else {
        _shelf = [
          for (final entry in _shelf)
            if (!removed.contains(entry.selectionKey)) entry,
        ];
        _shelfEntriesRevision++;
        _invalidateVisibleEntries(0);
      }
    });
    try {
      await ShelfStore.instance.removeKeys(keys);
      if (localKeys.isNotEmpty) {
        // 本地书文件不删除：阅读历史仍指向这些文件，删掉会让历史里的条目
        // 变成点不进去的死记录（#778）。只清理已移出条目的分组归属。
        try {
          await ShelfGroupStore.instance.removeAssignments(localKeys);
        } catch (error, stack) {
          AppLog.w('shelf', '清理本地书分组失败', error: error, stack: stack);
        }
      }
    } catch (_) {
      if (mounted) {
        _showSnack('移出书架失败，请重试');
        // A failed write means the optimistic list was wrong: reload it.
        _shelfRecordsDirty = true;
        _shelfDirty = true;
        _collectionDirty = true;
        _load();
      }
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: ShelfRemovalNotice(
          '已移出 ${selected.length} ${fromCollection ? '部' : '本'}，阅读记录会保留',
        ),
        // 带操作的提示默认常驻（#211）。读屏时延长撤销时间，到时仍自动收起。
        duration: MediaQuery.accessibleNavigationOf(context)
            ? const Duration(seconds: 10)
            : const Duration(seconds: 4),
        persist: false,
        showCloseIcon: true,
        action: SnackBarAction(
          key: const Key('shelf-undo-button'),
          label: '撤销',
          onPressed: () => _undoRemove(records),
        ),
      ),
    );
  }

  /// 撤销移出：按原 addedAt 写回。仅内存级——进程死亡即失效（SnackBar 已
  /// 过期），诚实不做伪恢复。
  Future<void> _undoRemove(List<ShelfRecord> records) async {
    try {
      await ShelfStore.instance.restoreAll(records);
    } catch (_) {
      if (mounted) {
        _showSnack('撤销失败，请重新添加');
        // 恢复失败意味着乐观列表可能与磁盘不一致：回真。
        _shelfRecordsDirty = true;
        _shelfDirty = true;
        _collectionDirty = true;
        _load();
      }
    }
  }

  /// 浏览历史 tab 的「删除」：按选中条目单条删除
  /// （[LibraryStore.removeHistoryEntries]，短剧页已在用的同一 API）。
  ///
  /// 决策：不可逆操作必拦——历史删除没有撤销窗口，保留确认（上游果冻
  /// 确认，只有显式确认才返回 true）。
  Future<void> _deleteHistory() => _deleteHistoryEntries([
    for (final entry in _browseHistory)
      if (_selected.contains(entry.selectionKey)) entry,
  ]);

  Future<void> _deleteHistoryEntries(List<_ShelfEntry> selected) async {
    if (selected.isEmpty) return;
    final confirmed = await confirmArchiveAction(
      context,
      title: '删除历史记录',
      message: '确定删除选中的 ${selected.length} 条记录吗？此操作无法撤销。',
      confirmLabel: '删除',
      reduceMotion: _reduceMotion,
      destructive: true,
      confirmKey: const Key('history-delete-confirm'),
      cancelKey: const Key('history-delete-cancel'),
    );
    if (!confirmed || !mounted) return;
    final targets = [
      for (final entry in selected)
        (
          contentId: entry.contentId,
          kind: entry.item.kind,
          source: entry.item.source,
        ),
    ];
    final removed = {for (final entry in selected) entry.selectionKey};
    // Same optimistic update as 移出书架: the rows leave the screen now, and a
    // failed write reloads the snapshot instead of leaving a lie behind.
    _exitEdit();
    setState(() {
      _browseHistory = [
        for (final entry in _browseHistory)
          if (!removed.contains(entry.selectionKey)) entry,
      ];
      _historyEntriesRevision++;
      _invalidateVisibleEntries(1);
    });
    try {
      await LibraryStore.instance.removeHistoryEntries(targets);
    } catch (_) {
      if (mounted) {
        _showSnack('删除失败，请重试');
        // Restore the optimistic rows even if the failed operation did not
        // emit a history notification.
        _historyChanged();
      }
    }
  }

  Future<void> _confirmClear() async {
    final confirmed = await confirmArchiveAction(
      context,
      title: '清空历史',
      message: '确定清空全部阅读历史吗？',
      confirmLabel: '清空',
      reduceMotion: _reduceMotion,
      destructive: false,
      confirmKey: const Key('clear-history-confirm'),
      cancelKey: const Key('clear-history-cancel'),
    );
    if (!confirmed || !mounted) return;
    try {
      await LibraryStore.instance.clearHistory();
    } catch (_) {
      if (mounted) _showSnack('清空失败，请重试');
    }
  }
}

typedef _VisibleEntriesCacheKey = ({
  int tab,
  int entryRevision,
  ShelfViewState view,
  String category,
  String searchQuery,
  String? shelfKindFilter,
  String? collectionFilter,
  bool dramaVisible,
  int groupRevision,
  int cacheScanRevision,
  bool cacheScanComplete,
});

final class _VisibleEntriesCache {
  const _VisibleEntriesCache({required this.key, required this.content});

  final _VisibleEntriesCacheKey key;
  final _ShelfContent content;
}
