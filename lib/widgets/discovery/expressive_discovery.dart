import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../expressive/expressive_button_group.dart';
import '../home/home_shelf.dart';
import '../home/home_skeleton.dart';

/// Shared with the search scope bar, but these labels can exceed two glyphs.
class DiscoveryTabs extends StatelessWidget {
  const DiscoveryTabs({super.key, required this.segments, this.inset = 0});
  final List<ExpressiveSegment> segments;
  final double inset;

  static double heightOf(BuildContext context) =>
      math.max(48, MediaQuery.textScalerOf(context).scale(15) * 1.4 + 24);

  @override
  Widget build(BuildContext context) {
    final font = MediaQuery.textScalerOf(context).scale(15);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: ExpressiveButtonGroup(
        lightPills: true,
        height: heightOf(context),
        segments: [
          for (final tab in segments)
            ExpressiveSegment(
              key: tab.key,
              selected: tab.selected,
              label: tab.label,
              width: math.max(48, font * tab.label.characters.length + 24),
              onTap: tab.onTap,
            ),
        ],
      ),
    );
  }
}

/// Static bars avoid a stack of animated placeholders on slow connections.
class DiscoveryLoading extends StatelessWidget {
  const DiscoveryLoading({super.key, this.author = false});
  final bool author;

  @override
  Widget build(BuildContext context) {
    final compact =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    final width = compact ? 72.0 : 90.0;
    return Semantics(
      liveRegion: true,
      label: author ? '正在加载作者作品' : '正在加载排行榜',
      excludeSemantics: true,
      child: ListView(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: homeGutter),
        children: [
          for (var i = 0; i < 7; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  if (author && i == 0)
                    const HomeSkeletonBar(width: 58, height: 58, radius: 29)
                  else
                    HomeSkeletonBar(
                      width: width,
                      height: width * 1.35,
                      radius: 10,
                    ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FractionallySizedBox(
                          widthFactor: .65,
                          child: HomeSkeletonBar(height: 17),
                        ),
                        SizedBox(height: 12),
                        HomeSkeletonBar(height: 12),
                        SizedBox(height: 8),
                        FractionallySizedBox(
                          widthFactor: .85,
                          child: HomeSkeletonBar(height: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
