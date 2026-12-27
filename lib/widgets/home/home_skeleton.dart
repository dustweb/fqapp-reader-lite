import 'package:material_ui/material_ui.dart';

import '../app_motion.dart';
import 'home_archive.dart';
import 'home_design.dart';
import 'home_loading_indicator.dart';
import 'home_shelf.dart';

/// Single entrance for the placeholder grid. Only the small status indicator
/// needs to keep animating during a slow startup.
class HomeSkeletonFrame extends StatelessWidget {
  const HomeSkeletonFrame({
    super.key,
    required this.loadingStatus,
    this.showLoadingStatus = false,
    required this.continueRow,
    required this.sectionHeader,
    required this.card,
  });

  final String loadingStatus;
  final bool showLoadingStatus;
  final Widget continueRow;
  final Widget sectionHeader;
  final Widget card;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final animate = AppMotion.enabled(context);
    final grid = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        continueRow,
        Padding(
          padding: const EdgeInsets.fromLTRB(
            homeGutter,
            homeSectionGap,
            homeGutter,
            homeHeaderGap,
          ),
          child: sectionHeader,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: homeGutter),
          child: Column(
            children: [
              for (var row = 0; row < 2; row++) ...[
                if (row > 0) const SizedBox(height: 20),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var column = 0; column < 3; column++) ...[
                      if (column > 0) const SizedBox(width: homeGridGap),
                      Expanded(child: card),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showLoadingStatus)
            Padding(
              padding: const EdgeInsets.fromLTRB(homeGutter, 8, homeGutter, 4),
              child: Semantics(
                key: const ValueKey('home-loading-status'),
                liveRegion: true,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (animate)
                      HomeLoadingIndicator(
                        diameter: 16,
                        color: palette.accentText,
                        expressiveSize: 32,
                      )
                    else
                      Icon(Icons.hourglass_empty, size: 16, color: palette.ink),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        loadingStatus,
                        style: TextStyle(fontSize: 13, color: palette.muted),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (animate)
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 340),
              curve: Curves.easeOutCubic,
              builder: (context, t, child) => Transform.translate(
                offset: Offset(0, 6 * (1 - t)),
                child: Opacity(opacity: .72 + .28 * t, child: child),
              ),
              child: grid,
            )
          else
            grid,
        ],
      ),
    );
  }
}

class HomeSkeletonBar extends StatelessWidget {
  const HomeSkeletonBar({super.key, this.height, this.width, this.radius = 3});

  final double? height;
  final double? width;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

class HomeSkeleton extends StatelessWidget {
  const HomeSkeleton({
    super.key,
    this.loadingStatus = '正在加载内容…',
    this.showLoadingStatus = false,
  });

  final String loadingStatus;
  final bool showLoadingStatus;

  @override
  Widget build(BuildContext context) => HomeSkeletonFrame(
    loadingStatus: loadingStatus,
    showLoadingStatus: showLoadingStatus,
    continueRow: _ContinueSkeleton(),
    sectionHeader: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HomeSkeletonBar(width: 68, height: 8, radius: 2),
        SizedBox(height: 7),
        HomeSkeletonBar(width: 112, height: 20, radius: 3),
      ],
    ),
    card: _CardSkeleton(),
  );
}

class _ContinueSkeleton extends StatelessWidget {
  const _ContinueSkeleton();

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 10, homeGutter, 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: palette.soft,
          borderRadius: BorderRadius.circular(homePanelRadius),
        ),
        child: const Row(
          children: [
            HomeSkeletonBar(width: 52, height: 11, radius: 2),
            SizedBox(width: 8),
            Expanded(child: HomeSkeletonBar(height: 12, radius: 2)),
          ],
        ),
      ),
    );
  }
}

class _CardSkeleton extends StatelessWidget {
  const _CardSkeleton();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 5 / 7,
          child: HomeSkeletonBar(radius: homeCoverRadius),
        ),
        SizedBox(height: 8),
        HomeSkeletonBar(height: homeCardTitleSize, radius: 2),
        SizedBox(height: 5),
        FractionallySizedBox(
          widthFactor: 0.36,
          alignment: Alignment.centerLeft,
          child: HomeSkeletonBar(height: 8, radius: 1.5),
        ),
        SizedBox(height: 4),
        FractionallySizedBox(
          widthFactor: 0.5,
          alignment: Alignment.centerLeft,
          child: HomeSkeletonBar(height: homeCardMetaSize, radius: 2),
        ),
      ],
    );
  }
}
