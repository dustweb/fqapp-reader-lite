import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Shared by the book grids and drama channels. In an extended Scaffold the
/// bottom padding already includes the navigation bar.
abstract final class PosterGrid {
  static double availableHeight(BuildContext context) =>
      MediaQuery.sizeOf(context).height -
      MediaQuery.paddingOf(context).vertical;

  static bool landscape(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width >= 480 && size.width > size.height;
  }

  static bool horizontal(BuildContext context) =>
      landscape(context) &&
      (MediaQuery.sizeOf(context).height < 560 ||
          availableHeight(context) < 440);

  // After the search bar and filters there may be space for only one
  // enlarged title line and the progress line above the dock.
  static bool shortWithLargeText(BuildContext context) =>
      horizontal(context) &&
      availableHeight(context) < 320 &&
      MediaQuery.textScalerOf(context).scale(14) > 21;

  static double coverWidth(BuildContext context) =>
      (MediaQuery.textScalerOf(context).scale(15) * 4.6).clamp(68, 96);

  static int horizontalColumns(BuildContext context, double width, double gap) {
    // Give the text at least eight full-width characters beside the cover.
    final title = MediaQuery.textScalerOf(context).scale(15);
    final target = coverWidth(context) + 24 + math.max(132, title * 8);
    return ((width + gap) / (target + gap)).floor().clamp(1, 9);
  }

  static double horizontalHeight(BuildContext context, double textHeight) =>
      math.max(coverWidth(context) * 1.4, textHeight).ceilToDouble();

  static SliverGridDelegateWithFixedCrossAxisCount dramaDelegate(
    BuildContext context, {
    required int columns,
    required double side,
    required double gap,
    required double rowGap,
    required double aspect,
    bool history = false,
  }) {
    final width = MediaQuery.sizeOf(context).width - 2 * side;
    double? height;
    if (horizontal(context)) {
      columns = horizontalColumns(context, width, gap);
      final scaler = MediaQuery.textScalerOf(context);
      final compactHistory = history && shortWithLargeText(context);
      final lines = compactHistory ? 1 : 2;
      final textHeight =
          26 + scaler.scale(14) * 1.25 * lines + scaler.scale(12) * 1.2;
      height = compactHistory
          ? math.max(90, textHeight.ceilToDouble())
          : horizontalHeight(context, textHeight);
    } else if (landscape(context)) {
      // Reserve the search bar, tabs and filters above the first row.
      final maxWidth = math.max(140.0, (availableHeight(context) - 148) * .58);
      columns = ((width + gap) / (maxWidth + gap)).ceil().clamp(columns, 9);
      aspect = .58;
    }
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: gap,
      mainAxisSpacing: rowGap,
      childAspectRatio: aspect,
      mainAxisExtent: height,
    );
  }
}

/// Reuse the same cover (including overlays) and text in both orientations.
class PosterCard extends StatelessWidget {
  const PosterCard({
    super.key,
    required this.cover,
    required this.details,
    this.gap = 7,
    this.expandCover = true,
  });

  final Widget cover;
  final List<Widget> details;
  final double gap;
  final bool expandCover;

  @override
  Widget build(BuildContext context) {
    if (PosterGrid.horizontal(context)) {
      final width = PosterGrid.coverWidth(context);
      return Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width),
            child: AspectRatio(
              aspectRatio: 5 / 7,
              child: ClipRect(child: cover),
            ),
          ),
          if (gap > 0) const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: details,
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (expandCover) Expanded(child: cover) else cover,
        if (gap > 0) SizedBox(height: gap),
        ...details,
      ],
    );
  }
}
