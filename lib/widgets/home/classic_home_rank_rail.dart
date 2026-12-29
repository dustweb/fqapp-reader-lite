import 'dart:math' as math;
import 'package:smooth_page_indicator/smooth_page_indicator.dart';

import 'package:material_3_expressive/material_3_expressive.dart'
    show
        M3ECarousel,
        M3ECarouselItem,
        M3ECarouselType,
        M3EShapeContainer,
        M3EShapeKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/media_item.dart';
import 'home_design.dart';
import 'home_loading_indicator.dart';
import 'home_media_card.dart';
import 'home_shelf.dart';

const double _carouselExtent = 148;
const double _rankCardWidth = 100;
const double _rankCoverHeight = 140;
const double _rankCardGap = 12;

/// 最小触控尺寸（Material 48dp）：「更多」与榜单胶囊共用。
const double _minTapSize = 48;
const double _boardGap = 4;
const double _rankTopInset = 8;

/// f329399's horizontal TOP-cover rail. Only presentation lives here:
/// HomeRankCell retains the selected board, loader and request generation.
class ClassicHomeRankRail extends StatelessWidget {
  const ClassicHomeRankRail({
    super.key,
    required this.title,
    required this.names,
    required this.selectedIndex,
    required this.books,
    required this.loading,
    required this.onSelect,
    required this.onOpen,
    required this.onMore,
    this.gutter = homeGutter,
  });

  /// 上游区块名。经典首页不再绘制可见标题，仅作为区块语义标签保留。
  final String title;
  final List<String> names;
  final int selectedIndex;
  final List<MediaItem> books;
  final bool loading;
  final ValueChanged<int> onSelect;
  final ValueChanged<MediaItem> onOpen;
  final VoidCallback onMore;

  /// 「更多」、榜签视口和卡片共用的左右留白。
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final boardRowHeight = math.max(_minTapSize, scaler.scale(13) * 1.2 + 16);
    final railHeight =
        _rankCoverHeight +
        8 +
        scaler.scale(13) * 1.35 * 2 +
        4 +
        (scaler.scale(11) * 1.3).ceilToDouble();
    return Semantics(
      container: true,
      label: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: _rankTopInset),
            child: SizedBox(
              width: double.infinity,
              height: boardRowHeight,
              child: Row(
                children: [
                  SizedBox(width: gutter),
                  Expanded(
                    child: names.isEmpty
                        ? const SizedBox.shrink()
                        : _BoardChips(
                            names: names,
                            selectedIndex: selectedIndex,
                            onSelect: onSelect,
                            rowHeight: boardRowHeight,
                          ),
                  ),
                  ClassicHomeBlockMore(onTap: onMore),
                  SizedBox(width: gutter),
                ],
              ),
            ),
          ),
          if (loading)
            SizedBox(
              height: railHeight,
              child: Center(
                child: HomeLoadingIndicator(
                  diameter: 20,
                  expressiveSize: 44,
                  color: HomePalette.accentOf(context),
                ),
              ),
            )
          else if (books.length > 1 &&
              HomePalette.of(context).builtInExpressive &&
              scaler.scale(13) <= 18)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: gutter - math.min(4, gutter),
              ),
              child: _RankPages(
                key: ValueKey((
                  'rank-carousel',
                  selectedIndex,
                  books.first.kind,
                  books.first.id,
                )),
                child: M3ECarousel(
                  type: M3ECarouselType.uncontained,
                  height: railHeight,
                  freeScroll: true,
                  uncontainedItemExtent: _carouselExtent,
                  uncontainedShrinkExtent: 54,
                  itemPadding: const EdgeInsets.symmetric(horizontal: 4),
                  childElementBorderRadius: 22,
                  children: [
                    for (final (i, book) in books.indexed)
                      M3ECarouselItem(
                        image: _ExpressiveRankCover(
                          key: ValueKey('rank:${book.kind}:${book.id}'),
                          item: book,
                          rank: i + 1,
                        ),
                        semanticLabel: '${i + 1} ${book.title}',
                        onTap: () => onOpen(book),
                      ),
                  ],
                ),
              ),
            )
          else
            SizedBox(
              height: railHeight,
              child: ListView.separated(
                key: const Key('classic_home_rank_rail'),
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: gutter),
                itemCount: books.length,
                separatorBuilder: (_, _) => const SizedBox(width: _rankCardGap),
                itemBuilder: (context, index) {
                  final item = books[index];
                  return _RankCard(
                    key: ValueKey('rank:${item.kind}:${item.id}'),
                    item: item,
                    rank: index + 1,
                    onTap: () => onOpen(item),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Dots track the leading card. A tail shorter than half a card shares
/// the final dot with the preceding full step.
class _RankPages extends StatefulWidget {
  const _RankPages({super.key, required this.child});
  final Widget child;
  @override
  State<_RankPages> createState() => _RankPagesState();
}

class _RankPagesState extends State<_RankPages> {
  final _pages = ValueNotifier((0, 1));
  bool _update(ScrollMetrics m) {
    if (m.axis == Axis.horizontal &&
        m.viewportDimension > 0 &&
        m.maxScrollExtent.isFinite) {
      final span = m.maxScrollExtent - m.minScrollExtent;
      final extent = math.min(_carouselExtent, m.viewportDimension);
      final steps = (span / extent).round();
      final offset = (m.pixels - m.minScrollExtent).clamp(0.0, span);
      // Move the last boundary earlier only for a shortened final step.
      final lastStop = math.min(span, steps * extent);
      final lastMidpoint = ((steps - 1) * extent + lastStop) / 2;
      _pages.value = (
        offset >= lastMidpoint ? steps : (offset / extent).round(),
        steps + 1,
      );
    }
    return false;
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Column(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (n) => _update(n.metrics),
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: (n) => _update(n.metrics),
            child: widget.child,
          ),
        ),
        ValueListenableBuilder(
          valueListenable: _pages,
          builder: (_, pages, _) => pages.$2 < 2
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: AnimatedSmoothIndicator(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 300),
                    activeIndex: pages.$1,
                    count: pages.$2,
                    effect: ScrollingDotsEffect(
                      dotHeight: 6,
                      dotWidth: 6,
                      spacing: 6,
                      activeDotColor: c.primary,
                      dotColor: c.surfaceContainerHighest,
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// Original 12sp action and arrow, with no archive label or code.
class ClassicHomeBlockMore extends StatelessWidget {
  const ClassicHomeBlockMore({
    super.key,
    required this.onTap,
    this.label = '更多',
  });

  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Align(
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.2,
                    color: palette.muted,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(LucideIcons.chevron_right, size: 13, color: palette.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Board filters shown in the horizontally scrollable part of the action row.
class _BoardChips extends StatelessWidget {
  const _BoardChips({
    required this.names,
    required this.selectedIndex,
    required this.onSelect,
    required this.rowHeight,
  });

  final List<String> names;
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final double rowHeight;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final tonal = palette.useExpressiveLayout(context);
    final selectedColor = tonal ? palette.accentText : palette.canvas;
    final duration = palette.eink || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var index = 0; index < names.length; index++)
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: index == 0 ? 0 : _boardGap,
              ),
              child: Semantics(
                button: true,
                selected: index == selectedIndex,
                label: names[index],
                onTap: () => onSelect(index),
                excludeSemantics: true,
                child: InkWell(
                  onTap: () => onSelect(index),
                  borderRadius: BorderRadius.circular(18),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: _minTapSize),
                    child: SizedBox(
                      height: rowHeight,
                      child: Center(
                        child: AnimatedContainer(
                          duration: duration,
                          curve: Curves.easeOutCubic,
                          constraints: BoxConstraints(
                            minHeight: tonal ? 32 : 36,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            color: !tonal && index == selectedIndex
                                ? palette.ink
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Center(
                            widthFactor: 1,
                            heightFactor: 1,
                            child: AnimatedDefaultTextStyle(
                              duration: duration,
                              curve: Curves.easeOutCubic,
                              style: TextStyle(
                                fontFamily: palette.isExpressive
                                    ? DefaultTextStyle.of(
                                        context,
                                      ).style.fontFamily
                                    : null,
                                fontSize: 13,
                                height: 1.2,
                                fontWeight: index == selectedIndex
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: index == selectedIndex
                                    ? selectedColor
                                    : palette.muted,
                              ),
                              child: Text(names[index], maxLines: 1),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ExpressiveRankCover extends StatelessWidget {
  const _ExpressiveRankCover({
    super.key,
    required this.item,
    required this.rank,
  });
  final MediaItem item;
  final int rank;

  Widget _rankPlaceholder(ColorScheme scheme) {
    final (shape, color, ink) = switch (rank % 3) {
      1 => (M3EShapeKind.cookie9Sided, scheme.primary, scheme.onPrimary),
      2 => (M3EShapeKind.clover4Leaf, scheme.tertiary, scheme.onTertiary),
      _ => (M3EShapeKind.gem, scheme.secondary, scheme.onSecondary),
    };
    return ColoredBox(
      color: color,
      child: Align(
        alignment: const Alignment(0, -.22),
        child: M3EShapeContainer(
          kind: shape,
          width: 80,
          height: 80,
          color: ink.withValues(alpha: .18),
          child: Center(
            child: Icon(homeKindIcon(item.kind), color: ink, size: 32),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final meta = _rankMeta(item);
    final tonal = HomePalette.of(context).useExpressiveLayout(context);
    final inset = tonal ? 12.0 : 19.0;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 16;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (item.cover.isEmpty && !needsBookCoverPipeline(context, item))
          _rankPlaceholder(scheme)
        else
          StoryCover(item: item, cacheWidth: 360),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: tonal
                ? LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: const [
                      Colors.transparent,
                      Color(0x8C000000),
                      Color(0xBF000000),
                      Color(0xD9000000),
                    ],
                    stops: largeText
                        ? const [.32, .56, .80, 1]
                        : const [.40, .64, .84, 1],
                  )
                : const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Color(0xB8000000),
                      Color(0xF5000000),
                    ],
                    stops: [.25, .55, 1],
                  ),
          ),
        ),
        PositionedDirectional(
          start: 18,
          top: 12,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: rank <= 3
                  ? scheme.primaryContainer
                  : const Color(0xB3000000),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              child: Text(
                '$rank',
                style: TextStyle(
                  color: rank <= 3 ? scheme.onPrimaryContainer : Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
        PositionedDirectional(
          start: inset,
          end: inset,
          bottom: 14,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: tonal ? 14 : 15,
                  height: tonal ? 1.22 : 1.3,
                  fontWeight: tonal ? FontWeight.w600 : FontWeight.w700,
                ),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tonal ? const Color(0xFFDADADA) : Colors.white,
                    fontSize: tonal ? 11 : 12,
                    height: 1.2,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

String _rankMeta(MediaItem item) {
  if (item.rankTags.isNotEmpty) return item.rankTags.first;
  if (item.author.isNotEmpty) return item.author;
  return item.score == null ? '' : homeScoreText(item.score!);
}

class _RankCard extends StatelessWidget {
  const _RankCard({
    super.key,
    required this.item,
    required this.rank,
    required this.onTap,
  });

  final MediaItem item;
  final int rank;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final meta = _rankMeta(item);
    return HomePressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      semanticLabel: '$rank ${item.title}',
      child: SizedBox(
        width: _rankCardWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _RankCover(item: item, rank: rank),
            const SizedBox(height: 8),
            SizedBox(
              height: scaler.scale(13) * 1.35 * 2,
              child: Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                ),
              ),
            ),
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.3,
                  color: palette.muted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RankCover extends StatelessWidget {
  const _RankCover({required this.item, required this.rank});

  final MediaItem item;
  final int rank;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: _rankCardWidth,
      height: _rankCoverHeight,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            StoryCover(item: item, cacheWidth: 200),
            if (rank <= 3)
              Positioned(
                left: 6,
                top: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xB3000000),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'TOP $rank',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      height: 1.1,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
