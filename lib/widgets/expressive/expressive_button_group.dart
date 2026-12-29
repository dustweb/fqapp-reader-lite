import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../home/home_design.dart';
import '../wenku/src/app_haptics.dart';
import 'expressive_motion.dart';

@immutable
class ExpressiveSegment {
  const ExpressiveSegment({
    required this.key,
    required this.label,
    required this.onTap,
    required this.selected,
    this.width,
    this.icon,
  });

  final Key? key;
  final String label;
  final VoidCallback onTap;
  final bool selected;
  final double? width;
  final IconData? icon;
}

/// The painted boundaries move in pairs. Labels, touch targets and scroll
/// offsets use the original geometry, including during a cancelled scroll.
class ExpressiveButtonGroup extends StatefulWidget {
  const ExpressiveButtonGroup({
    super.key,
    required this.segments,
    this.height = 48,
    this.background,
    this.lightPills = false,
  });

  final List<ExpressiveSegment> segments;
  final double height;
  final Color? background;
  final bool lightPills;

  @override
  State<ExpressiveButtonGroup> createState() => _ExpressiveButtonGroupState();
}

class _ExpressiveButtonGroupState extends State<ExpressiveButtonGroup> {
  int? _pressed;
  bool _held = false;
  Timer? _minimumPress;

  // InkWell may highlight and release in the same frame for a quick tap.
  // Keep that feedback visible without delaying selection or moving hit targets.
  void _highlight(int index, bool down) {
    if (!down && _pressed != index) return;
    _held = down;
    if (down) {
      _minimumPress?.cancel();
      setState(() => _pressed = index);
      _minimumPress = Timer(const Duration(milliseconds: 100), () {
        if (!_held) setState(() => _pressed = null);
      });
    } else if (_minimumPress?.isActive != true) {
      setState(() => _pressed = null);
    }
  }

  @override
  void dispose() {
    _minimumPress?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(ExpressiveButtonGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segments.length != widget.segments.length) _pressed = null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final motion = expressiveMotionEnabled(context);
    final contrast = palette.eink || MediaQuery.highContrastOf(context);
    final pills = widget.lightPills && palette.useExpressiveLayout(context);
    // Inset only the paint, preserving the full tab hit area and scroll geometry.
    final inset = pills ? 7.0 : 0.0;
    final items = widget.segments;
    const gap = 3.0;
    // Only measured, single-selection tab rows share a travelling background.
    // Flexible, multi-select and high contrast controls keep their own fills.
    final active = items.indexWhere((item) => item.selected);
    final travel =
        pills &&
        active >= 0 &&
        items.every((item) => item.width != null) &&
        items.lastIndexWhere((item) => item.selected) == active;
    // Each separator has exactly one displacement shared by its two sides.
    double displacement(int boundary) {
      if (!motion || boundary <= 0 || boundary >= items.length) return 0;
      if (_pressed == boundary - 1) return 7;
      if (_pressed == boundary) return -7;
      return 0;
    }

    Widget slot(int i) {
      final item = items[i];
      final pressed = _pressed == i && motion;
      final selected = item.selected;
      final (color, fill) = switch ((pills, selected)) {
        (true, true) => (
          scheme.onPrimaryContainer,
          travel ? Colors.transparent : scheme.primaryContainer,
        ),
        (true, false) => (palette.ink, Colors.transparent),
        (false, true) when contrast => (palette.surface, palette.ink),
        (false, true) => (palette.onAccent, palette.accentFill),
        (false, false) => (palette.ink, widget.background ?? palette.surface),
      };
      final outer = Radius.circular(pressed && !pills ? 16 : 24);
      final inner = Radius.circular(
        pressed && !pills
            ? 9
            : selected || pills
            ? 24
            : 6,
      );
      final corners = BorderRadiusDirectional.horizontal(
        start: i == 0 ? outer : inner,
        end: i == items.length - 1 ? outer : inner,
      ).resolve(Directionality.of(context));
      final duration = motion ? ExpressiveSpring.duration : Duration.zero;
      final child = SizedBox(
        key: item.key,
        width: item.width,
        height: widget.height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedPositionedDirectional(
              duration: duration,
              curve: const ExpressiveSpring(),
              start: displacement(i),
              end: -displacement(i + 1),
              top: inset,
              bottom: inset,
              child: AnimatedContainer(
                duration: motion
                    ? const Duration(milliseconds: 160)
                    : Duration.zero,
                curve: Curves.easeOutCubic,
                decoration: BoxDecoration(
                  color: pressed
                      ? Color.alphaBlend(color.withValues(alpha: .11), fill)
                      : fill,
                  borderRadius: corners,
                  border: contrast ? Border.all(color: palette.ink) : null,
                ),
              ),
            ),
            Positioned.fill(
              child: Semantics(
                selected: selected,
                button: true,
                inMutuallyExclusiveGroup: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () {
                      if (pills && !selected) {
                        AppHaptics.play(context, HapticCue.selection);
                      }
                      item.onTap();
                    },
                    borderRadius: corners,
                    highlightColor: motion ? Colors.transparent : null,
                    splashFactory: motion ? NoSplash.splashFactory : null,
                    onHighlightChanged: motion
                        ? (down) => _highlight(i, down)
                        : null,
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (item.icon != null) ...[
                            Icon(item.icon, size: 17, color: color),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: Text(
                              item.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: color,
                                fontSize: item.icon == null ? 15 : 14,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      return item.width == null ? Expanded(child: child) : child;
    }

    final row = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      children: [for (var i = 0; i < items.length; i++) slot(i)],
    );
    if (!travel) return row;
    final start = items
        .take(active)
        .fold<double>(0, (sum, item) => sum + item.width! + gap);
    return Stack(
      children: [
        AnimatedPositionedDirectional(
          key: ValueKey(('pill', motion)),
          duration: motion ? const Duration(milliseconds: 220) : Duration.zero,
          curve: Curves.easeOutCubic,
          start: start,
          width: items[active].width!,
          top: inset,
          bottom: inset,
          child: DecoratedBox(
            key: const ValueKey('expressive-tab-indicator'),
            decoration: ShapeDecoration(
              shape: const StadiumBorder(),
              color: scheme.primaryContainer,
            ),
          ),
        ),
        row,
      ],
    );
  }
}
