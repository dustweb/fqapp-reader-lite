import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/library_store.dart';
import '../services/plugin_manager.dart';
import 'plugin_source_pages.dart';
import '../services/shelf_store.dart';
import 'reader_page.dart';

/// 通用插件小说搜索页：由已启用的小说书源插件 `search` 接口提供真实上游搜索结果。
class PluginNovelSearchPage extends StatefulWidget {
  const PluginNovelSearchPage({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  State<PluginNovelSearchPage> createState() => _PluginNovelSearchPageState();
}

class _PluginNovelSearchPageState extends State<PluginNovelSearchPage> {
  final _controller = TextEditingController();
  List<PluginDiscoverItem> _results = const [];
  String? _error;
  bool _loading = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await PluginManager.instance.search(widget.plugin, q);
      if (!mounted) return;
      setState(() {
        _results = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${widget.plugin.name} · 搜索')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                    decoration: const InputDecoration(
                      hintText: '输入书名或作者关键词',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _loading ? null : _search,
                  child: const Text('搜索'),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(child: Text('搜索失败：$_error'))
                : _results.isEmpty
                ? const Center(child: Text('输入关键词搜索小说'))
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) {
                      final item = _results[i];
                      return Card(
                        child: ListTile(
                          title: Text(item.title),
                          subtitle: Text(
                            '${item.author} · ${item.category}\n${item.intro}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          isThreeLine: true,
                          onTap: () {
                            Navigator.of(ctx).push(
                              MaterialPageRoute<void>(
                                builder: (_) => PluginNovelDetailPage(
                                  plugin: widget.plugin,
                                  bookId: item.bookId,
                                  initialTitle: item.title,
                                ),
                              ),
                            );
                          },
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// 通用插件小说详情与目录页：由插件 `detail` 与 `chapters` 喂数据，
/// 支持加入书架，点击章节直接进入主阅读器 [ReaderPage]（完整翻页/排版/主题/历史/章节缓存）。
class PluginNovelDetailPage extends StatefulWidget {
  const PluginNovelDetailPage({
    super.key,
    required this.plugin,
    required this.bookId,
    this.initialTitle = '',
  });

  final InstalledPlugin plugin;
  final String bookId;
  final String initialTitle;

  @override
  State<PluginNovelDetailPage> createState() => _PluginNovelDetailPageState();
}

class _PluginNovelDetailPageState extends State<PluginNovelDetailPage> {
  PluginBookDetail? _detail;
  List<PluginChapterItem> _chapters = const [];
  String? _error;
  bool _loading = true;
  bool _inShelf = false;

  String get _scopedBookId =>
      historyStorageKeyFor(widget.bookId, 'book', source: widget.plugin.id);

  @override
  void initState() {
    super.initState();
    _inShelf = ShelfStore.instance.contains(_scopedBookId, '小说');
    _load();
  }

  MediaItem _buildShelfItem() {
    return MediaItem(
      id: _scopedBookId,
      title: _detail?.title ?? widget.initialTitle,
      author: _detail?.author ?? '',
      cover: '',
      badge: _detail?.category ?? '',
      ep: _chapters.isNotEmpty ? '${_chapters.length}章' : '',
      kind: 'book',
    );
  }

  Future<void> _toggleShelf() async {
    final item = _buildShelfItem();
    final added = await ShelfStore.instance.toggle(item);
    if (!mounted) return;
    setState(() => _inShelf = added);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(added ? '已加入书架' : '已移出书架')));
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await PluginManager.instance.detail(
        widget.plugin,
        widget.bookId,
      );
      final ch = await PluginManager.instance.chapters(
        widget.plugin,
        widget.bookId,
      );
      if (!mounted) return;
      setState(() {
        _detail = d;
        _chapters = ch;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _openInMainReader(int index) {
    final readerChapters = _chapters
        .map(
          (c) => Chapter(
            itemId: c.chapterId,
            title: c.title,
            volumeName: c.volume,
          ),
        )
        .toList(growable: false);

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(
          bookId: _scopedBookId,
          title: _detail?.title ?? widget.initialTitle,
          cover: '',
          chapters: readerChapters,
          startIndex: index,
          localOnly: true,
          shelfItem: _buildShelfItem(),
          chapterLoader: (chapter) async {
            final res = await PluginManager.instance.content(
              widget.plugin,
              widget.bookId,
              chapter.itemId,
            );
            return res.paragraphs.join('\n');
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_detail?.title ?? widget.initialTitle)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text('加载详情失败：$_error'))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _detail!.title,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${_detail!.author} · ${_detail!.category} · ${_chapters.length} 章',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _detail!.intro,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          if (_chapters.isNotEmpty)
                            FilledButton(
                              onPressed: () => _openInMainReader(0),
                              child: const Text('开始阅读'),
                            ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _toggleShelf,
                            icon: Icon(
                              _inShelf ? Icons.bookmark : Icons.bookmark_border,
                            ),
                            label: Text(_inShelf ? '已在书架' : '加入书架'),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () {
                              showModalBottomSheet<void>(
                                context: context,
                                showDragHandle: true,
                                isScrollControlled: true,
                                builder: (_) => SafeArea(
                                  child: SingleChildScrollView(
                                    child: PluginBookCommentsSection(
                                      plugin: widget.plugin,
                                      bookId: widget.bookId,
                                    ),
                                  ),
                                ),
                              );
                            },
                            icon: const Icon(Icons.comment_outlined),
                            label: const Text('评论'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: _chapters.length,
                    itemBuilder: (ctx, i) {
                      final c = _chapters[i];
                      return ListTile(
                        dense: true,
                        title: Text(c.title),
                        onTap: () => _openInMainReader(i),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
