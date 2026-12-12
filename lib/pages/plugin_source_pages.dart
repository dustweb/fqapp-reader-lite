import 'package:material_ui/material_ui.dart';

import '../services/plugin_manager.dart';
import '../widgets/book_source_switcher.dart';
import '../widgets/plugin_capability_degraded.dart';
import 'plugin_novel_pages.dart';

/// Media channels supported across first-class plugin book sources.
class PluginMediaChannel {
  const PluginMediaChannel({
    required this.id,
    required this.label,
    required this.icon,
  });

  final String id;
  final String label;
  final IconData icon;

  bool isSupportedBy(InstalledPlugin plugin) {
    return switch (id) {
      'novel' => plugin.hasCapability('home') || plugin.supportsNovelFullChain,
      'audio' => plugin.supportsAudio,
      'drama' => plugin.supportsDrama || plugin.supportsDiscover,
      'motion_comic' => plugin.supportsMotionComic,
      'comic' => plugin.supportsComic,
      _ => plugin.supportsHome,
    };
  }
}

const List<PluginMediaChannel> kPluginMediaChannels = [
  PluginMediaChannel(id: 'novel', label: '小说', icon: Icons.menu_book_outlined),
  PluginMediaChannel(id: 'audio', label: '听书', icon: Icons.headphones_outlined),
];

/// Home feed body rendered when a first-class plugin book source is active.
class PluginSourceHomeBody extends StatefulWidget {
  const PluginSourceHomeBody({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  State<PluginSourceHomeBody> createState() => _PluginSourceHomeBodyState();
}

class _PluginSourceHomeBodyState extends State<PluginSourceHomeBody> {
  List<PluginDiscoverItem> _items = const [];
  bool _loading = false;
  String? _error;
  int _channelIndex = 0;

  PluginMediaChannel get _channel => kPluginMediaChannels[_channelIndex];

  @override
  void initState() {
    super.initState();
    _channelIndex = _defaultChannelIndex(widget.plugin);
    if (_channel.isSupportedBy(widget.plugin) && widget.plugin.supportsHome) {
      _load();
    }
  }

  int _defaultChannelIndex(InstalledPlugin plugin) {
    for (var i = 0; i < kPluginMediaChannels.length; i++) {
      if (kPluginMediaChannels[i].isSupportedBy(plugin)) return i;
    }
    return 0;
  }

  @override
  void didUpdateWidget(covariant PluginSourceHomeBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.plugin.id != widget.plugin.id) {
      _items = const [];
      _error = null;
      _channelIndex = _defaultChannelIndex(widget.plugin);
      if (_channel.isSupportedBy(widget.plugin) && widget.plugin.supportsHome) {
        _load();
      }
    }
  }

  Future<void> _selectChannel(int index) async {
    if (_channelIndex == index) return;
    setState(() {
      _channelIndex = index;
      _items = const [];
      _error = null;
    });
    if (_channel.isSupportedBy(widget.plugin) && widget.plugin.supportsHome) {
      await _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await PluginManager.instance.home(
        widget.plugin,
        channel: _channel.id,
      );
      if (!mounted) return;
      setState(() {
        _items = list;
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

  Widget _buildChannelStrip() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          for (var i = 0; i < kPluginMediaChannels.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            ChoiceChip(
              key: ValueKey(
                'plugin_media_channel_${kPluginMediaChannels[i].id}',
              ),
              avatar: Icon(kPluginMediaChannels[i].icon, size: 16),
              label: Text(kPluginMediaChannels[i].label),
              selected: _channelIndex == i,
              onSelected: (_) => _selectChannel(i),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final channelSupported = _channel.isSupportedBy(widget.plugin);
    Widget content;
    if (_channel.id == 'novel' &&
        widget.plugin.supportsNovelFullChain &&
        !widget.plugin.supportsHome) {
      content = Center(
        child: FilledButton.icon(
          icon: const Icon(Icons.search),
          label: const Text('搜索小说'),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => PluginNovelSearchPage(plugin: widget.plugin),
            ),
          ),
        ),
      );
    } else if (!widget.plugin.supportsHome && channelSupported) {
      content = PluginCapabilityDegradedView(
        plugin: widget.plugin,
        capabilityLabel: '首页',
        onSwitchSource: () => showBookSourceSwitcherSheet(context),
      );
    } else if (!channelSupported) {
      content = PluginCapabilityDegradedView(
        plugin: widget.plugin,
        capabilityLabel: '${_channel.label}频道',
        onSwitchSource: () => showBookSourceSwitcherSheet(context),
      );
    } else if (_loading && _items.isEmpty) {
      content = const Center(child: CircularProgressIndicator());
    } else if (_error != null && _items.isEmpty) {
      content = Center(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 110),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '加载插件「${_channel.label}」失败：$_error',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    } else {
      content = RefreshIndicator(
        onRefresh: _load,
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          itemCount: _items.length + 1,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            if (index == 0) {
              return _PluginSourceBanner(plugin: widget.plugin);
            }
            final item = _items[index - 1];
            return Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: CircleAvatar(child: Icon(_channel.icon, size: 18)),
                title: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  [
                    if (item.author.isNotEmpty) item.author,
                    if (item.category.isNotEmpty) item.category,
                    if (item.intro.isNotEmpty) item.intro,
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  if (!widget.plugin.supportsDetail) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('当前书源「${widget.plugin.name}」未声明「详情」能力'),
                      ),
                    );
                    return;
                  }
                  Navigator.push(
                    context,
                    MaterialPageRoute(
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
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildChannelStrip(),
        Expanded(child: content),
      ],
    );
  }
}

class _PluginSourceBanner extends StatelessWidget {
  const _PluginSourceBanner({required this.plugin});

  final InstalledPlugin plugin;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final caps = plugin.capabilityLabels.join(' / ');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                plugin.isOfficial
                    ? Icons.verified_outlined
                    : Icons.extension_outlined,
                size: 18,
                color: cs.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '当前书源：${plugin.name}（v${plugin.version}）· $caps',
                  style: Theme.of(context).textTheme.bodySmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => showBookSourceSwitcherSheet(context),
                child: const Text('切换'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ActionChip(
                avatar: Icon(
                  plugin.supportsSearch ? Icons.search : Icons.block,
                  size: 16,
                ),
                label: Text(plugin.supportsSearch ? '搜索' : '搜索(未支持)'),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => plugin.supportsSearch
                          ? PluginNovelSearchPage(plugin: plugin)
                          : PluginSourceSearchDegradedPage(plugin: plugin),
                    ),
                  );
                },
              ),
              ActionChip(
                avatar: Icon(
                  plugin.supportsCategories
                      ? Icons.category_outlined
                      : Icons.block,
                  size: 16,
                ),
                label: Text(plugin.supportsCategories ? '分类' : '分类(未支持)'),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PluginSourceCategoryPage(plugin: plugin),
                    ),
                  );
                },
              ),
              ActionChip(
                avatar: Icon(
                  plugin.supportsRankings
                      ? Icons.leaderboard_outlined
                      : Icons.block,
                  size: 16,
                ),
                label: Text(plugin.supportsRankings ? '榜单' : '榜单(未支持)'),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PluginSourceRankPage(plugin: plugin),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Category page routed from HomePage when a plugin book source is active.
class PluginSourceCategoryPage extends StatefulWidget {
  const PluginSourceCategoryPage({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  State<PluginSourceCategoryPage> createState() =>
      _PluginSourceCategoryPageState();
}

class _PluginSourceCategoryPageState extends State<PluginSourceCategoryPage> {
  List<PluginCategoryItem> _categories = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.plugin.supportsCategories) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await PluginManager.instance.categories(widget.plugin);
      if (!mounted) return;
      setState(() {
        _categories = list;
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
      appBar: AppBar(title: Text('${widget.plugin.name} · 分类')),
      body: !widget.plugin.supportsCategories
          ? PluginCapabilityDegradedView(
              plugin: widget.plugin,
              capabilityLabel: '分类',
              onSwitchSource: () => showBookSourceSwitcherSheet(context),
            )
          : _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('加载分类失败：$_error'),
                  const SizedBox(height: 12),
                  FilledButton.tonal(onPressed: _load, child: const Text('重试')),
                ],
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: _categories.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, index) {
                final cat = _categories[index];
                return Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    title: Text(cat.name),
                    subtitle: cat.count > 0 ? Text('${cat.count} 部作品') : null,
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      if (!widget.plugin.supportsSearch) return;
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              PluginNovelSearchPage(plugin: widget.plugin),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
    );
  }
}

/// Rankings page routed from HomePage when a plugin book source is active.
class PluginSourceRankPage extends StatefulWidget {
  const PluginSourceRankPage({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  State<PluginSourceRankPage> createState() => _PluginSourceRankPageState();
}

class _PluginSourceRankPageState extends State<PluginSourceRankPage> {
  List<PluginRankItem> _items = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.plugin.supportsRankings) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await PluginManager.instance.rankings(widget.plugin);
      if (!mounted) return;
      setState(() {
        _items = list;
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
      appBar: AppBar(title: Text('${widget.plugin.name} · 榜单')),
      body: !widget.plugin.supportsRankings
          ? PluginCapabilityDegradedView(
              plugin: widget.plugin,
              capabilityLabel: '榜单',
              onSwitchSource: () => showBookSourceSwitcherSheet(context),
            )
          : _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('加载榜单失败：$_error'),
                  const SizedBox(height: 12),
                  FilledButton.tonal(onPressed: _load, child: const Text('重试')),
                ],
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: _items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, index) {
                final item = _items[index];
                return Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    leading: CircleAvatar(child: Text('${item.rank}')),
                    title: Text(item.title),
                    subtitle: Text(
                      [
                        if (item.author.isNotEmpty) item.author,
                        if (item.category.isNotEmpty) item.category,
                        if (item.score.isNotEmpty) item.score,
                      ].join(' · '),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      if (!widget.plugin.supportsDetail) return;
                      Navigator.push(
                        context,
                        MaterialPageRoute(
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
    );
  }
}

/// Degraded search page shown when the active plugin does not declare `search`.
class PluginSourceSearchDegradedPage extends StatelessWidget {
  const PluginSourceSearchDegradedPage({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${plugin.name} · 搜索')),
      body: PluginCapabilityDegradedView(
        plugin: plugin,
        capabilityLabel: '搜索',
        onSwitchSource: () => showBookSourceSwitcherSheet(context),
      ),
    );
  }
}

/// Book comments section embedded in `PluginNovelDetailPage`.
class PluginBookCommentsSection extends StatefulWidget {
  const PluginBookCommentsSection({
    super.key,
    required this.plugin,
    required this.bookId,
  });

  final InstalledPlugin plugin;
  final String bookId;

  @override
  State<PluginBookCommentsSection> createState() =>
      _PluginBookCommentsSectionState();
}

class _PluginBookCommentsSectionState extends State<PluginBookCommentsSection> {
  List<PluginCommentItem> _comments = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.plugin.supportsBookReviews) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await PluginManager.instance.bookComments(
        widget.plugin,
        widget.bookId,
      );
      if (!mounted) return;
      setState(() {
        _comments = list;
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
    if (!widget.plugin.supportsBookReviews) {
      return PluginCapabilityDegradedView(
        plugin: widget.plugin,
        capabilityLabel: '评论',
        compact: true,
      );
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text('评论加载失败：$_error'),
      );
    }
    if (_comments.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text('暂无书评'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            '书评（${_comments.length}）',
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        for (final c in _comments.take(10))
          ListTile(
            dense: true,
            title: Text(c.author),
            subtitle: Text(
              c.content,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: c.likes > 0 ? Text('👍 ${c.likes}') : null,
          ),
      ],
    );
  }
}
