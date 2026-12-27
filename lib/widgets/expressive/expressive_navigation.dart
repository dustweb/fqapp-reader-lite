import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'expressive_motion.dart';

/// Keep Material's destinations, tooltips, focus and tab semantics. Only the
/// selection background travels between destinations.
class ExpressiveNavigation extends StatelessWidget {
  const ExpressiveNavigation({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.color,
    required this.child,
  });

  final List<int> tabs;
  final int selectedIndex;
  final Color color;
  final NavigationBar child;

  @override
  Widget build(BuildContext context) {
    final motion = expressiveMotionEnabled(context);
    return SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final slot = constraints.maxWidth / tabs.length;
          return Stack(
            alignment: Alignment.center,
            children: [
              TweenAnimationBuilder<double>(
                // A layout change is not a page transition.
                key: ValueKey((tabs.join(','), motion)),
                tween: Tween(end: selectedIndex.toDouble()),
                duration: motion ? ExpressiveSpring.duration : Duration.zero,
                curve: const ExpressiveSpring(),
                builder: (context, position, _) {
                  final stretch = math.sin(position * math.pi).abs();
                  final width = math.min(64 + 18 * stretch, slot * .95);
                  final start = ((position + .5) * slot - width / 2).clamp(
                    0.0,
                    constraints.maxWidth - width,
                  );
                  // 68 high with a 16 high label and 4 gap below the icon.
                  return PositionedDirectional(
                    top: 8,
                    start: start,
                    width: width,
                    height: 32,
                    child: DecoratedBox(
                      key: const ValueKey('expressive-nav-indicator'),
                      decoration: ShapeDecoration(
                        shape: const StadiumBorder(),
                        color: color,
                      ),
                    ),
                  );
                },
              ),
              child,
            ],
          );
        },
      ),
    );
  }
}

class ExpressiveNavIcon extends StatelessWidget {
  const ExpressiveNavIcon({
    super.key,
    required this.selected,
    required this.icon,
  });

  final bool selected;
  final Icon icon;

  @override
  Widget build(BuildContext context) {
    if (!expressiveMotionEnabled(context)) return icon;
    return AnimatedScale(
      scale: selected ? 1.14 : 1,
      duration: ExpressiveSpring.duration,
      curve: const ExpressiveSpring(),
      child: icon,
    );
  }
}
