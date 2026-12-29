import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/media_item.dart';
import '../pages/home_provider.dart';
import 'home/home_media_card.dart' show StoryCover;

// Both wings reuse the existing feed notifier, including its cache and cursors.
final windowsDramaWing = NotifierProvider.autoDispose<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: dramaTabIndex,
    usesLocalTabs: true,
    keepManjuInVideoFeed: true,
  ),
);
final windowsNovelWing = NotifierProvider.autoDispose<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: HomeNotifier.tabs.indexOf('小说'),
    usesLocalTabs: true,
  ),
);

final windowsMangaWing = NotifierProvider.autoDispose<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: HomeNotifier.tabs.indexOf('漫画'),
    usesLocalTabs: true,
  ),
);

// Prefer familiar authors, preserving feed order inside each group.
// History remains on this device and never becomes a search query.
List<MediaItem> immersivePicks(
  List<MediaItem> items,
  List<Map<String, dynamic>> history,
) {
  final authors = history
      .take(30)
      .map((e) => e['author']?.toString().trim())
      .whereType<String>()
      .where((a) => a.isNotEmpty)
      .toSet();
  bool matches(MediaItem item) => authors.contains(item.author.trim());
  return [...items.where(matches), ...items.where((item) => !matches(item))];
}

typedef SourcePoster = ({MediaItem item, VoidCallback open});

class WindowsHongguoHome extends ConsumerStatefulWidget {
  const WindowsHongguoHome({
    super.key,
    required this.channels,
    required this.onChannel,
    required this.onBrowseAll,
    required this.onSearch,
    required this.onRank,
    required this.onCategory,
    required this.onOpen,
    this.sourceName,
    this.loadPosters,
    this.showDrama = true,
    this.history = const [],
    this.browseLabel = '浏览综合首页',
    this.recent = const [],
    this.onResume,
  });
  final String? sourceName;
  final Future<List<SourcePoster>> Function()? loadPosters;
  final bool showDrama;
  final List<Map<String, dynamic>> history;
  final String browseLabel;
  final List<(String, MediaItem)> recent;
  final ValueChanged<MediaItem>? onResume;
  final List<String> channels;
  final ValueChanged<int> onChannel;
  final VoidCallback onBrowseAll;
  final VoidCallback? onSearch;
  final VoidCallback? onRank;
  final VoidCallback? onCategory;
  final ValueChanged<MediaItem> onOpen;
  @override
  ConsumerState<WindowsHongguoHome> createState() => _WindowsHongguoHomeState();
}

class _WindowsHongguoHomeState extends ConsumerState<WindowsHongguoHome> {
  bool _initialLoading = true;
  bool _sourceFailed = false;
  Map<MediaItem, VoidCallback> _posters = {};

  Future<void> _loadSource() async {
    final loader = widget.loadPosters;
    if (loader == null) return;
    setState(() => _initialLoading = true);
    try {
      final posters = await loader();
      if (!mounted) return;
      setState(() {
        _posters = {for (final poster in posters) poster.item: poster.open};
        _sourceFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _sourceFailed = true);
    } finally {
      if (mounted) setState(() => _initialLoading = false);
    }
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      if (!mounted) return;
      if (widget.sourceName != null) return _loadSource();
      try {
        await Future.wait([
          _loadRight(),
          ref.read(windowsNovelWing.notifier).load(),
        ]);
      } finally {
        if (mounted) setState(() => _initialLoading = false);
      }
    });
  }

  Future<void> _loadRight({bool manualRefresh = false}) async {
    if (!widget.showDrama) {
      await ref
          .read(windowsMangaWing.notifier)
          .load(manualRefresh: manualRefresh);
      return;
    }
    final notifier = ref.read(windowsDramaWing.notifier);
    await notifier.load(manualRefresh: manualRefresh);
    for (var step = 0; step < 3; step++) {
      if (!mounted) return;
      final state = ref.read(windowsDramaWing);
      final liveCount = state.items
          .where((item) => item.isLiveActionDrama)
          .length;
      if (liveCount >= 4 || !state.hasMore || state.error != null) break;
      await notifier.loadMore();
    }
  }

  void _reload() {
    if (widget.sourceName != null) {
      if (!_initialLoading) unawaited(_loadSource());
      return;
    }
    unawaited(_loadRight(manualRefresh: true));
    unawaited(ref.read(windowsNovelWing.notifier).load(manualRefresh: true));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.sourceName != null) {
      final ordered = immersivePicks(_posters.keys.toList(), widget.history);
      return _layout(
        [
          for (var wing = 0; wing < 2; wing++)
            [for (var i = wing; i < ordered.length; i += 2) ordered[i]],
        ],
        const HomeState(),
        const HomeState(),
      );
    }
    final right = ref.watch(
      widget.showDrama ? windowsDramaWing : windowsMangaWing,
    );
    final novels = ref.watch(windowsNovelWing);
    // Some bookstore responses put every book under nested cells.
    final books = <String, MediaItem>{};
    for (final item in novels.items.followedBy(
      novels.cells.expand((cell) => cell.flatten()),
    )) {
      if (item.kind == 'book' && !item.fromDramaCell) {
        books.putIfAbsent(item.id, () => item);
      }
    }
    final picks = [
      immersivePicks(books.values.toList(), widget.history),
      immersivePicks(
        right.items
            .where(
              (item) => widget.showDrama
                  ? item.isLiveActionDrama
                  : item.kind == 'manga',
            )
            .toList(),
        widget.history,
      ),
    ];
    return _layout(picks, novels, right);
  }

  Widget _layout(
    List<List<MediaItem>> picks,
    HomeState novels,
    HomeState right,
  ) {
    return Theme(
      data: ThemeData.dark(useMaterial3: true),
      child: Material(
        key: const Key('windows-hongguo-home'),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = math.max(580.0, constraints.maxHeight);
            final cardWidth = math.min(
              width * .155,
              math.min(height * .185, 210.0),
            );
            final inset = math.min(
              width * .29,
              math.max(width * .23, (width - 404) / 2),
            );
            final cardHeight = cardWidth * 1.38;
            final lowerCardTop = math
                .min(.635, (height - cardHeight - 68) / height)
                .toDouble();
            return SingleChildScrollView(
              child: SizedBox(
                height: height,
                child: Stack(
                  children: [
                    const Positioned.fill(
                      child: CustomPaint(painter: _OrbitBackground()),
                    ),
                    for (var wing = 0; wing < 2; wing++) ...[
                      if (widget.sourceName == null)
                        Positioned(
                          left: width * (wing == 0 ? .055 : .765),
                          top: height * .235 - 34,
                          child: _WingLabel(
                            dark: wing == 1,
                            label: wing == 0
                                ? '小说'
                                : widget.showDrama
                                ? '短剧'
                                : '漫画',
                          ),
                        ),
                      for (var i = 0; i < 4; i++)
                        if (widget.sourceName == null || i < picks[wing].length)
                          Positioned(
                            left:
                                width *
                                (wing == 0
                                    ? [.055, .275, .095, .28][i]
                                    : [.58, .775, .565, .765][i]),
                            top:
                                height *
                                (wing == 0
                                    ? [
                                        .235,
                                        .055,
                                        lowerCardTop,
                                        lowerCardTop,
                                      ][i]
                                    : [
                                        .055,
                                        .235,
                                        lowerCardTop,
                                        lowerCardTop,
                                      ][i]),
                            width: cardWidth,
                            height: cardHeight,
                            child: _wingCard(
                              wing == 0 ? novels : right,
                              picks[wing],
                              wing,
                              i,
                              initialLoading: _initialLoading,
                            ),
                          ),
                    ],
                    Positioned(
                      top: height / 2 - 58,
                      left: inset,
                      right: inset,
                      child: Column(
                        children: [
                          Container(
                            height: 56,
                            decoration: BoxDecoration(
                              color: const Color(0xee17181e),
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(color: Colors.white24),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x16000000),
                                  blurRadius: 28,
                                  offset: Offset(0, 12),
                                ),
                              ],
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(24),
                                    onTap: widget.onSearch,
                                    child: Padding(
                                      padding: const EdgeInsets.all(16),
                                      child: Row(
                                        children: [
                                          Icon(
                                            widget.onSearch == null
                                                ? Icons.library_books_outlined
                                                : Icons.search,
                                            color: Colors.white70,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Text(
                                              widget.onSearch == null
                                                  ? '书源 · ${widget.sourceName}'
                                                  : widget.sourceName == null
                                                  ? '搜索作品、作者或作品 ID…'
                                                  : '搜索 · ${widget.sourceName}',
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Colors.white70,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                if (widget.sourceName == null ||
                                    widget.loadPosters != null)
                                  IconButton(
                                    tooltip: '换一批',
                                    onPressed: _reload,
                                    icon: const Icon(
                                      Icons.refresh,
                                      color: Colors.white60,
                                      size: 18,
                                    ),
                                  ),
                                if (widget.onRank != null)
                                  IconButton(
                                    tooltip: '排行榜',
                                    onPressed: widget.onRank,
                                    icon: const Icon(
                                      Icons.trending_up,
                                      color: Colors.white60,
                                      size: 18,
                                    ),
                                  ),
                                if (widget.onCategory != null)
                                  IconButton(
                                    tooltip: '分类',
                                    onPressed: widget.onCategory,
                                    icon: const Icon(
                                      Icons.grid_view,
                                      color: Colors.white60,
                                      size: 18,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          if (widget.loadPosters != null && _posters.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Material(
                                color: const Color(0xff202028),
                                borderRadius: BorderRadius.circular(16),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 5,
                                    horizontal: 14,
                                  ),
                                  child: Text(
                                    _initialLoading
                                        ? '正在加载书源…'
                                        : _sourceFailed
                                        ? '书源加载失败，点击刷新重试'
                                        : '当前书源暂无推荐',
                                    style: const TextStyle(color: Colors.white),
                                  ),
                                ),
                              ),
                            ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              for (
                                var i = 0;
                                i < widget.channels.length;
                                i++
                              ) ...[
                                if (i > 0) const SizedBox(width: 6),
                                Flexible(
                                  child: _ChannelButton(
                                    label: widget.channels[i],
                                    onPressed: () => widget.onChannel(i),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      bottom: 8,
                      left: 12,
                      right: 12,
                      child: Center(
                        child: Material(
                          color: const Color(0xf01c1c24),
                          borderRadius: BorderRadius.circular(24),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final (verb, item) in widget.recent)
                                Flexible(
                                  child: Tooltip(
                                    message: item.title,
                                    child: TextButton(
                                      onPressed: () =>
                                          widget.onResume?.call(item),
                                      child: Text(
                                        '$verb · ${item.title}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                ),
                              TextButton(
                                onPressed: widget.onBrowseAll,
                                child: Text(widget.browseLabel),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _wingCard(
    HomeState state,
    List<MediaItem> items,
    int wing,
    int index, {
    required bool initialLoading,
  }) {
    if (index >= items.length) {
      return Container(
        decoration: BoxDecoration(
          color: wing == 0
              ? const Color(0x0a24242a)
              : Colors.white.withValues(alpha: .04),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Center(
          child: state.isLoading || initialLoading
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : TextButton(
                  onPressed: () => unawaited(
                    wing == 1
                        ? _loadRight(manualRefresh: true)
                        : ref
                              .read(windowsNovelWing.notifier)
                              .load(manualRefresh: true),
                  ),
                  child: Text(
                    state.error != null ? '加载失败 · 重试' : '暂无内容 · 刷新',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: wing == 0 ? Colors.black45 : Colors.white54,
                    ),
                  ),
                ),
        ),
      );
    }
    final item = items[index];
    return Semantics(
      button: true,
      label: '打开${item.title}',
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [
            BoxShadow(
              color: Color(0x1a100e20),
              offset: Offset(0, 5),
              blurRadius: 14,
              spreadRadius: -3,
            ),
          ],
        ),
        child: Material(
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          color: const Color(0xff24242c),
          child: InkWell(
            onTap: _posters[item] ?? () => widget.onOpen(item),
            child: Stack(
              fit: StackFit.expand,
              children: [
                StoryCover(item: item, cacheWidth: 420),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.center,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Color(0xee000000)],
                    ),
                  ),
                ),
                Positioned(
                  left: 12,
                  right: 10,
                  bottom: 12,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      if (item.ep.isNotEmpty)
                        Text(
                          '● ${item.ep}',
                          style: TextStyle(
                            color: wing == 0
                                ? const Color(0xffff8d81)
                                : const Color(0xffa58aff),
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChannelButton extends StatelessWidget {
  const _ChannelButton({required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final (icon, accent) = switch (label) {
      '小说' => (LucideIcons.book_open, const Color(0xffffa498)),
      '听书' => (LucideIcons.headphones, const Color(0xffffca8e)),
      '短剧' => (LucideIcons.clapperboard, const Color(0xffc4a7ff)),
      '漫剧' => (LucideIcons.tv_minimal, const Color(0xff9dbeff)),
      '漫画' => (LucideIcons.panels_top_left, const Color(0xff8ddaca)),
      _ => (LucideIcons.layout_grid, Colors.white70),
    };
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 84),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final showIcon =
              bounds.maxWidth >=
              32 + MediaQuery.textScalerOf(context).scale(13) * label.length;
          return TextButton(
            onPressed: onPressed,
            style:
                TextButton.styleFrom(
                  backgroundColor: const Color(0xff202028),
                  foregroundColor: const Color(0xfff7f6fb),
                  overlayColor: accent,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 36),
                  visualDensity: VisualDensity.standard,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ).copyWith(
                  side: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.focused) ||
                        states.contains(WidgetState.hovered)) {
                      return BorderSide(color: accent);
                    }
                    return const BorderSide(color: Color(0xff3a3944));
                  }),
                ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (showIcon) ...[
                  Icon(icon, size: 15, color: accent),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _WingLabel extends StatelessWidget {
  const _WingLabel({required this.dark, required this.label});
  final bool dark;
  final String label;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
    decoration: BoxDecoration(
      color: dark ? const Color(0xff181521) : Colors.white,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(
        color: dark ? const Color(0xff3c3158) : const Color(0xfff3d9d6),
      ),
    ),
    child: Text(
      '● $label',
      style: TextStyle(
        color: dark ? const Color(0xffbda3ff) : const Color(0xffd55d50),
        fontSize: 12,
      ),
    ),
  );
}

class _OrbitBackground extends CustomPainter {
  const _OrbitBackground();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xff09080f),
    );
    final left = Path()
      ..lineTo(size.width * .62, 0)
      ..lineTo(size.width * .39, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      left,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xfff3f3f7), Color(0xfffff4f0)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_OrbitBackground oldDelegate) => false;
}
