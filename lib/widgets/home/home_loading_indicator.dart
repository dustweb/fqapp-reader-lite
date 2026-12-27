import 'package:material_3_expressive/material_3_expressive.dart'
    show M3ELoadingIndicator;
import 'package:material_ui/material_ui.dart';

import '../expressive/expressive_motion.dart';
import 'home_design.dart';

/// Full-page loading keeps the platform spinner for existing themes.
class PageLoadingIndicator extends StatelessWidget {
  const PageLoadingIndicator({super.key, this.color});
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    if (!p.isExpressive || p.custom != null) {
      return CircularProgressIndicator(color: color);
    }
    return Semantics(
      label: '正在加载',
      child: HomeLoadingIndicator(
        diameter: 36,
        expressiveSize: 44,
        color: color ?? p.ink,
      ),
    );
  }
}

/// Each host supplies its own visible loading message.
class HomeLoadingIndicator extends StatelessWidget {
  const HomeLoadingIndicator({
    super.key,
    required this.diameter,
    required this.color,
    this.expressiveSize = 26,
  });

  final double diameter;
  final double expressiveSize;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    if (palette.isExpressive && palette.custom == null) {
      if (!expressiveMotionEnabled(context)) {
        return Icon(
          Icons.hourglass_empty_rounded,
          size: expressiveSize,
          color: palette.ink,
        );
      }
      final scheme = Theme.of(context).colorScheme;
      return RepaintBoundary(
        child: M3ELoadingIndicator(
          size: expressiveSize,
          indicatorColors: [scheme.primary, scheme.tertiary, scheme.secondary],
        ),
      );
    }
    return SizedBox.square(
      dimension: diameter,
      child: CircularProgressIndicator(strokeWidth: 2, color: color),
    );
  }
}
