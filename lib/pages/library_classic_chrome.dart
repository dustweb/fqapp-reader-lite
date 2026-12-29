part of 'library_page.dart';

// The menu and the collapsed summary use the same labels.
const _readingLabels = {
  ShelfReadingFilter.all: '全部',
  ShelfReadingFilter.unread: '未读',
  ShelfReadingFilter.reading: '阅读中',
  ShelfReadingFilter.finished: '已读完',
};
const _sortLabels = {
  ShelfSort.recentRead: '最近阅读',
  ShelfSort.recentAdded: '最近加入',
  ShelfSort.title: '书名',
};
const _sourceLabels = {
  ShelfSourceFilter.all: '全部来源',
  ShelfSourceFilter.local: '本地导入',
  ShelfSourceFilter.cached: '已缓存',
  ShelfSourceFilter.online: '在线收藏',
};

/// Restored from the pre-archive shelf chrome (f329399). Only action wiring and
/// the compact access to newer filters/groups differ from the original UI.
mixin _LibraryClassicChrome on _LibraryShelfViews {
  bool get _classicHasFilters => _classicHasFiltersForTab(_tab);

  bool _classicHasFiltersForTab(int tab) =>
      _activeFiltersForTab(tab) > 0 ||
      (_categoryForTab(tab) != ShelfCategory.all &&
          !_insideFolderForTab(tab)) ||
      (tab != 1 && _hasShelfSearch) ||
      (tab == 0 && _shelfKindFilter != null) ||
      (tab == 2 && _collectionFilter != null);

  String _classicFilterSummary(int tab) {
    final state = ShelfViewStore.instance.state;
    final category = _categoryForTab(tab);
    final kind = tab == 0 ? _shelfKindFilter : _collectionFilter;
    final labels = [
      if (category != ShelfCategory.all && !_insideFolderForTab(tab))
        ShelfGroupStore.instance.nameOf(category),
      if (tab != 1) ...[
        if (kind != null) ShelfKindFilter.labels[kind]!,
        if (state.filter != ShelfReadingFilter.all)
          _readingLabels[state.filter]!,
        if (tab == 0 && state.creation != ShelfCreationFilter.all)
          state.creation.label,
        if (state.source != ShelfSourceFilter.all) _sourceLabels[state.source]!,
        if (_hasShelfSearch) '「${_shelfSearchQuery.trim()}」',
        if (state.sort != ShelfSort.recentRead)
          state.sort == ShelfSort.title ? '按书名' : _sortLabels[state.sort]!,
      ],
    ];
    if (labels.length == 1 &&
        category != ShelfCategory.all &&
        !_insideFolderForTab(tab)) {
      return '已筛选 · ${labels.single}';
    }
    return labels.join(' · ');
  }

  Widget _classicFilterStatus(
    HomePalette palette,
    int tab, {
    VoidCallback? onExpand,
  }) {
    final summary = _classicFilterSummary(tab);
    return SizedBox(
      // 定高等于 M3 TextButton 默认 40：与 [ShelfTokens.filterStatusHeight]
      // 互为约定，空态锚点按它补偿。
      height: ShelfTokens.filterStatusHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ShelfTokens.screenPadding,
        ),
        // 辅助功能大字号（iOS 可达 ~3x）下 TextButton 标签固有高度
        // （14 × 3 × 1.43 ≈ 60）会超过 40 定高向行外溢出；钳制 1.3 倍
        // （≈26 < 40）保住定高契约，与 dock 入口的钳制做法一致。
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: Row(
            key: const Key('classic-shelf-active-filters'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Tooltip(
                  message: summary,
                  excludeFromSemantics: true,
                  child: InkWell(
                    key: const Key('classic-shelf-filter-summary'),
                    onTap: onExpand,
                    borderRadius: BorderRadius.circular(8),
                    child: Row(
                      children: [
                        Icon(Icons.filter_list, size: 15, color: palette.muted),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: ShelfTokens.subtitle,
                              color: palette.muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              TextButton(
                key: const Key('classic-shelf-clear-filters'),
                onPressed: _clearFilters,
                child: const Text('清除筛选'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _classicEditBar(HomePalette palette) => Container(
    height: ShelfTokens.editBarHeight,
    padding: const EdgeInsets.symmetric(horizontal: ShelfTokens.spaceS),
    decoration: BoxDecoration(
      color: palette.canvas,
      border: Border(bottom: BorderSide(color: palette.line, width: .5)),
    ),
    child: Row(
      children: [
        TextButton(
          key: const Key('shelf-select-all'),
          onPressed: _toggleSelectAll,
          style: TextButton.styleFrom(foregroundColor: palette.ink),
          child: Text(
            _allSelected ? '取消全选' : '全选',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: Center(
            child: Text(
              '已选择 ${_selected.length} $_selectionUnit',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: palette.ink,
              ),
            ),
          ),
        ),
        TextButton(
          key: const Key('shelf-edit-done'),
          onPressed: _exitEdit,
          style: TextButton.styleFrom(
            foregroundColor: HomePalette.accentOf(context),
          ),
          child: const Text(
            '完成',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );
}
