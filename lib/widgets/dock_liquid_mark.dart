import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'app_motion.dart';

/// A single continuous outline. The two rounded ends separate between lanes
/// and merge at each stop, with zero slope there to avoid flicker on rebound.
double _stretch(double position) {
  final wave = math.sin(math.pi * position);
  return wave * wave;
}

Path _liquidPath(Rect bounds, double depth, {bool roundEnds = true}) {
  // The selection plate already has its own continuous corners. The clip
  // must leave those untouched even on the first and last animation frames.
  final r = roundEnds ? math.min(bounds.width, bounds.height) / 2 : 0.0;
  final left = bounds.left + r;
  final right = bounds.right - r;
  final mid = bounds.center.dx;
  final top = bounds.top;
  final bottom = bounds.bottom;
  final inset = roundEnds ? 0.0 : bounds.width * .23;
  final start = left + inset;
  final end = right - inset;
  final shoulder = (end - start) * .24;
  return Path()
    ..moveTo(left, top)
    ..lineTo(start, top)
    ..cubicTo(
      start + shoulder,
      top,
      mid - shoulder,
      top + depth,
      mid,
      top + depth,
    )
    ..cubicTo(mid + shoulder, top + depth, end - shoulder, top, end, top)
    ..lineTo(right, top)
    ..arcToPoint(Offset(right, bottom), radius: Radius.circular(r))
    ..lineTo(end, bottom)
    ..cubicTo(
      end - shoulder,
      bottom,
      mid + shoulder,
      bottom - depth,
      mid,
      bottom - depth,
    )
    ..cubicTo(
      mid - shoulder,
      bottom - depth,
      start + shoulder,
      bottom,
      start,
      bottom,
    )
    ..lineTo(left, bottom)
    ..arcToPoint(Offset(left, top), radius: Radius.circular(r))
    ..close();
}

/// The classic dock already has a full-height selection plate. Pinch its
/// waist without resizing destinations or changing the spring's hit geometry.
class DockLiquidClipper extends CustomClipper<Path> {
  const DockLiquidClipper(this.position);

  final double position;

  @override
  Path getClip(Size size) => _liquidPath(
    Offset.zero & size,
    size.height * .10 * _stretch(position),
    roundEnds: false,
  );

  @override
  bool shouldReclip(DockLiquidClipper oldClipper) =>
      position != oldClipper.position;
}

/// Flat docks use a narrow ink mark. GlassDock supplies its drag position
/// directly, while discrete tap-only docks borrow one short tween for the row.
class DockLiquidMark extends StatelessWidget {
  const DockLiquidMark({
    super.key,
    required this.position,
    required this.count,
    required this.color,
    required this.child,
    this.followDrag = false,
  });

  final double position;
  final int count;
  final Color color;
  final Widget child;
  final bool followDrag;

  @override
  Widget build(BuildContext context) {
    if (count < 1) return child;
    final motion = AppMotion.enabled(context);
    final rtl = !followDrag && Directionality.of(context) == TextDirection.rtl;
    final target = position.clamp(0.0, (count - 1).toDouble());
    _LiquidPainter painter(double value) => _LiquidPainter(
      position: rtl ? count - 1 - value : value,
      count: count,
      color: color,
      stretch: motion ? _stretch(value) : 0,
      inset: followDrag ? 2.5 : 4,
    );
    if (followDrag) {
      return CustomPaint(foregroundPainter: painter(target), child: child);
    }
    // Changing accessibility settings can cancel a tween mid-flight. Keep
    // the focused buttons mounted while replacing just the painted overlay.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (position >= 0)
          Positioned.fill(
            child: IgnorePointer(
              child: motion
                  ? TweenAnimationBuilder<double>(
                      key: ValueKey(count),
                      tween: Tween(end: target),
                      curve: Curves.easeOutCubic,
                      duration: const Duration(milliseconds: 250),
                      builder: (_, value, _) =>
                          CustomPaint(painter: painter(value)),
                    )
                  : CustomPaint(painter: painter(target)),
            ),
          ),
      ],
    );
  }
}

class _LiquidPainter extends CustomPainter {
  const _LiquidPainter({
    required this.position,
    required this.count,
    required this.color,
    required this.stretch,
    required this.inset,
  });

  final double position, stretch, inset;
  final int count;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final lane = size.width / count;
    if (lane < 16) return;
    final bounds = Rect.fromCenter(
      center: Offset((position + .5) * lane, size.height - inset),
      width: 16 + math.min(lane * .38, 28) * stretch,
      height: 3 + stretch,
    );
    canvas.drawPath(
      _liquidPath(bounds, stretch * 1.35),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_LiquidPainter oldDelegate) =>
      oldDelegate.position != position ||
      oldDelegate.count != count ||
      oldDelegate.stretch != stretch ||
      oldDelegate.inset != inset ||
      oldDelegate.color != color;
}
