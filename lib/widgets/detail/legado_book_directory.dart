import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/chapter_cache_store.dart';
import '../../services/legado_book_service.dart';

/// The UI can reverse or filter the directory. Reading and source switching
/// always use the original index, including volume headings.
class LegadoBookDirectory extends StatefulWidget {
  const LegadoBookDirectory({
    super.key,
    required this.bookId,
    required this.chapters,
    required this.currentIndex,
    required this.onSelected,
  });

  final String bookId;
  final List<LegadoChapterItem> chapters;
  final int? currentIndex;
  final ValueChanged<int> onSelected;

  @override
  State<LegadoBookDirectory> createState() => _LegadoBookDirectoryState();
}

class _Entry {
  const _Entry(this.index, {this.number = 0, this.volume, this.id});

  final int index;
  final int number;
  final _Entry? volume;
  final String? id;
}

class _LegadoBookDirectoryState extends State<LegadoBookDirectory>
    with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _search = TextEditingController();
  final _readable = <_Entry>[];
  final _rows = <_Entry>[];
  final _cache = ChapterCacheStore.instance;
  Timer? _cacheTimer;
  Set<String> _cached = const {};
  int _cacheRequest = 0;
  bool _searching = false;
  bool _reverse = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _cache.changes.addListener(_cacheChanged);
    _indexChapters();
  }

  @override
  void didUpdateWidget(covariant LegadoBookDirectory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.bookId != oldWidget.bookId ||
        !identical(widget.chapters, oldWidget.chapters)) {
      _indexChapters();
    } else if (widget.currentIndex != oldWidget.currentIndex && !_searching) {
      _position(current: true);
    }
  }

  @override
  void dispose() {
    _cache.changes.removeListener(_cacheChanged);
    _cacheTimer?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _cacheChanged() {
    // A whole-book download can update the cache for every chapter.
    if (_cacheTimer?.isActive ?? false) return;
    _cacheTimer = Timer(const Duration(milliseconds: 500), _loadCached);
  }

  Future<void> _loadCached() async {
    final request = ++_cacheRequest;
    try {
      final ids = await _cache.cachedChapterIds(widget.bookId);
      if (!mounted || request != _cacheRequest) return;
      setState(() {
        _cached = {
          for (final entry in _readable)
            if (ids.contains(entry.id)) entry.id!,
        };
      });
    } catch (error) {
      // The remote directory remains usable if the local cache is unavailable.
      debugPrint('无法读取章节缓存状态：$error');
    }
  }

  void _indexChapters() {
    _readable.clear();
    _Entry? volume;
    for (final (index, chapter) in widget.chapters.indexed) {
      if (chapter.isVolume) {
        volume = _Entry(index);
      } else {
        _readable.add(
          _Entry(
            index,
            number: _readable.length + 1,
            volume: volume,
            id: chapter.chapterId,
          ),
        );
      }
    }
    _cached = const {};
    unawaited(_loadCached());
    _filter();
    _position(current: true);
  }

  void _filter() {
    final query = _search.text.trim().toLowerCase();
    final ordinal = int.tryParse(query);
    _rows.clear();
    _Entry? heading;
    for (final entry in _reverse ? _readable.reversed : _readable) {
      final volume = entry.volume;
      if (ordinal != null) {
        if (entry.number != ordinal) continue;
      } else if (query.isNotEmpty &&
          !widget.chapters[entry.index].title.toLowerCase().contains(query) &&
          (volume == null ||
              !widget.chapters[volume.index].title.toLowerCase().contains(
                query,
              ))) {
        continue;
      }
      // Prepend a heading only when its first matching chapter is visible.
      if (volume != null && volume != heading) {
        _rows.add(volume);
        heading = volume;
      }
      _rows.add(entry);
    }
  }

  double get _rowHeight => 32 + MediaQuery.textScalerOf(context).scale(20);

  void _position({bool current = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final index = current && widget.currentIndex != null
          ? _rows.indexWhere((row) => row.index == widget.currentIndex)
          : 0;
      final height = _rowHeight;
      final above = ((position.viewportDimension / height - 1) / 2)
          .floor()
          .clamp(0, 2);
      _scroll.jumpTo(
        ((index - above) * height).clamp(0.0, position.maxScrollExtent),
      );
    });
  }

  void _showAll() {
    _search.clear();
    setState(() {
      _searching = false;
      _filter();
    });
    _position(current: true);
  }

  Widget _toolbar() {
    if (_searching) {
      return TextField(
        key: const Key('legado-toc-query'),
        controller: _search,
        autofocus: true,
        textInputAction: TextInputAction.search,
        onChanged: (_) {
          setState(_filter);
          _position();
        },
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: '搜索章名或章序',
          prefixIcon: IconButton(
            tooltip: '退出章节搜索',
            onPressed: _showAll,
            icon: const Icon(Icons.arrow_back),
          ),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  tooltip: '清空搜索',
                  onPressed: () {
                    _search.clear();
                    setState(_filter);
                    _position();
                  },
                  icon: const Icon(Icons.clear),
                ),
        ),
      );
    }
    final counts =
        '共 ${_readable.length} 章${_cached.isEmpty ? '' : ' · 已缓存 ${_cached.length}'}';
    return Row(
      children: [
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            counts,
            style: Theme.of(context).textTheme.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        IconButton(
          tooltip: '搜索章节',
          icon: const Icon(Icons.search),
          onPressed: () => setState(() => _searching = true),
        ),
        if (widget.currentIndex != null)
          IconButton(
            tooltip: '定位当前章节',
            icon: const Icon(Icons.my_location),
            onPressed: () => _position(current: true),
          ),
        IconButton(
          tooltip: _reverse ? '切换为正序' : '切换为倒序',
          icon: Icon(_reverse ? Icons.arrow_upward : Icons.arrow_downward),
          onPressed: () {
            setState(() {
              _reverse = !_reverse;
              _filter();
            });
            _position();
          },
        ),
      ],
    );
  }

  Widget _row(BuildContext context, int index) {
    final entry = _rows[index];
    final chapter = widget.chapters[entry.index];
    final theme = Theme.of(context);
    if (chapter.isVolume) {
      return Semantics(
        header: true,
        child: Container(
          color: theme.colorScheme.surfaceContainerLow,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.centerLeft,
          child: Text(
            chapter.title,
            style: theme.textTheme.titleSmall,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      );
    }
    final current = entry.index == widget.currentIndex;
    return ListTile(
      key: ValueKey('legado-toc-row-${entry.index}'),
      selected: current,
      selectedTileColor: theme.colorScheme.secondaryContainer,
      selectedColor: theme.colorScheme.onSecondaryContainer,
      leading: current
          ? const Icon(Icons.menu_book, semanticLabel: '当前章节')
          : null,
      title: Text(chapter.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: _cached.contains(entry.id)
          ? const Icon(
              Icons.offline_pin_outlined,
              semanticLabel: '已缓存',
              size: 20,
            )
          : null,
      onTap: () => widget.onSelected(entry.index),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return LayoutBuilder(
      builder: (context, size) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: size.maxHeight),
            child: _toolbar(),
          ),
          Expanded(
            child: _rows.isEmpty
                ? const Center(child: Text('没有匹配的章节'))
                : ListView.builder(
                    key: const Key('legado-toc-list'),
                    controller: _scroll,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemExtent: _rowHeight,
                    itemCount: _rows.length,
                    itemBuilder: _row,
                  ),
          ),
        ],
      ),
    );
  }
}
