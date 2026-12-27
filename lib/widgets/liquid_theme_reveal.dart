import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// Keeps one live page tree. Only the previous Flutter-composited frame is
/// frozen; the target theme is painted by the original Navigator underneath.
class LiquidThemeReveal extends StatefulWidget {
  const LiquidThemeReveal({
    super.key,
    required this.brightness,
    required this.child,
    this.enabled = true,
    this.eink = false,
    this.duration = const Duration(milliseconds: 980),
  }) : assert(duration > Duration.zero);

  final Brightness brightness;
  final Widget child;
  final bool enabled;
  final bool eink;
  final Duration duration;

  /// Anchor the next reveal to the appearance row, after its menu is closed.
  /// System changes have no control and use the top centre of the viewport.
  static void setOrigin(BuildContext context) {
    final state = context.findAncestorStateOfType<_LiquidThemeRevealState>();
    final box = context.findRenderObject();
    final viewport = state?._boundary.currentContext?.findRenderObject();
    if (state == null || box is! RenderBox || viewport is! RenderBox) return;
    state._origin = viewport.globalToLocal(
      box.localToGlobal(Offset(box.size.width / 2, box.size.height)),
    );
  }

  @override
  State<LiquidThemeReveal> createState() => _LiquidThemeRevealState();
}

class _LiquidThemeRevealState extends State<LiquidThemeReveal>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _boundary = GlobalKey();
  late final _animation = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) _finish();
    });
  ui.Image? _previous;
  ui.ImageShader? _reflection;
  Size? _snapshotSize;
  Offset? _origin;
  Offset _activeOrigin = Offset.zero;
  bool _reduceMotion = false;
  bool _slowDevice = false;
  bool _monitoring = false;
  int _slowFrames = 0;
  int _firstFrameMicros = 0;

  bool get _allowed => widget.enabled && !widget.eink && !_reduceMotion;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.highContrastOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    if (!_allowed) _release();
  }

  @override
  void didUpdateWidget(LiquidThemeReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pendingOrigin = _origin;
    _origin = null;
    if (!_allowed || oldWidget.eink != widget.eink) {
      _release();
      return;
    }
    if (oldWidget.brightness == widget.brightness) return;
    if (_previous != null) {
      // A newer theme is already in the live tree. Drop the obsolete frame;
      // never write a stale theme back or queue another transition.
      _release();
      return;
    }
    if (_slowDevice) return;
    final boundary = _boundary.currentContext?.findRenderObject();
    if (boundary is! _ThemeBoundaryRenderObject ||
        !boundary.hasSize ||
        boundary.size.isEmpty) {
      return;
    }
    try {
      final size = boundary.size;
      // Bound the transient GPU allocation to ~8 MB, even on a 4K desktop.
      final ratio = math.min(
        math.min(MediaQuery.devicePixelRatioOf(context), 1.5),
        math.sqrt(2000000 / (size.width * size.height)),
      );
      // Deliberately capture the *previous composited layer*, before this
      // build paints the new inherited theme. No idle or per-frame capture.
      _previous = boundary.previousFrame(ratio);
      if (_previous == null) return;
      _reflection = ui.ImageShader(
        _previous!,
        TileMode.clamp,
        TileMode.clamp,
        Matrix4.identity().storage,
        filterQuality: FilterQuality.low,
      );
      _snapshotSize = size;
      final origin = pendingOrigin ?? Offset(size.width / 2, 0);
      _activeOrigin = Offset(
        origin.dx.clamp(8.0, math.max(8, size.width - 8)),
        origin.dy.clamp(0.0, size.height * .8),
      );
      _slowFrames = 0;
      _firstFrameMicros =
          SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds;
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
      _monitoring = true;
      _animation.duration = widget.duration;
      _animation.forward(from: 0);
    } catch (_) {
      // Platform views or GPU readback failures must not block a theme change.
      _release();
    }
  }

  void _onTimings(List<ui.FrameTiming> timings) {
    if (_previous == null) return;
    for (final timing in timings) {
      if (timing.timestampInMicroseconds(ui.FramePhase.buildStart) <
          _firstFrameMicros) {
        continue;
      }
      final worst = math.max(
        timing.buildDuration.inMicroseconds,
        timing.rasterDuration.inMicroseconds,
      );
      _slowFrames = worst > 50000 ? _slowFrames + 1 : 0;
      if (worst > 120000 || _slowFrames >= 3) {
        _slowDevice = true;
        _finish();
        return;
      }
    }
  }

  void _release() {
    _animation.stop();
    if (_monitoring) {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      _monitoring = false;
    }
    _reflection?.dispose();
    _reflection = null;
    _previous?.dispose();
    _previous = null;
    _snapshotSize = null;
  }

  void _finish() {
    if (_previous == null) return;
    setState(_release);
  }

  @override
  void didChangeMetrics() => _finish();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _finish();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _release();
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, _) {
      _finish();
      return KeyEventResult.ignored;
    },
    child: Listener(
      // A frozen old frame cannot follow live scrolling/editing. Any input
      // settles first, then reaches the original controls normally.
      onPointerDown: (_) => _finish(),
      onPointerSignal: (_) => _finish(),
      onPointerPanZoomStart: (_) => _finish(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          _ThemeBoundary(key: _boundary, child: widget.child),
          if (_previous case final previous?)
            Positioned.fill(
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: CustomPaint(
                    key: const ValueKey('liquid-theme-snapshot'),
                    painter: _LiquidPainter(
                      animation: _animation,
                      image: previous,
                      reflection: _reflection!,
                      imageSize: _snapshotSize!,
                      origin: _activeOrigin,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _ThemeBoundary extends SingleChildRenderObjectWidget {
  const _ThemeBoundary({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ThemeBoundaryRenderObject();
}

class _ThemeBoundaryRenderObject extends RenderRepaintBoundary {
  ui.Image? previousFrame(double ratio) {
    final previous = layer;
    if (previous is! OffsetLayer || !previous.supportsRasterization()) {
      return null;
    }
    return previous.toImageSync(Offset.zero & size, pixelRatio: ratio);
  }
}

class _LiquidPainter extends CustomPainter {
  _LiquidPainter({
    required this.animation,
    required this.image,
    required this.reflection,
    required this.imageSize,
    required this.origin,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final ui.Image image;
  final ui.ImageShader reflection;
  final Size imageSize;
  final Offset origin;

  @override
  void paint(Canvas canvas, Size size) {
    if (size != imageSize) return;
    final edge = <Offset>[];
    final progress = animation.value;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.save();
    canvas.clipPath(_unrevealedArea(size, origin, progress, edge));
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.low,
    );
    canvas.restore();
    if (edge.isNotEmpty) _mirror(canvas, size, edge, progress);
    canvas.restore();
  }

  // Reflect a shallow strip of the same snapshot across the moving waterline.
  // One mesh follows the exact wave samples. Alpha falls to zero at its foot,
  // so the new theme and the original controls remain visible beneath it.
  void _mirror(Canvas canvas, Size size, List<Offset> edge, double progress) {
    final fade =
        _smooth((progress - .22) / .17) * (1 - _smooth((progress - .78) / .17));
    if (fade == 0) return;
    final depth = (size.height * .075).clamp(28.0, 64.0);
    final sx = image.width / size.width;
    final sy = image.height / size.height;
    final positions = <Offset>[];
    final texture = <Offset>[];
    final colors = <Color>[];
    final crest = Colors.white.withValues(alpha: .46 * fade);
    const clear = Color(0x00FFFFFF);
    for (final point in edge) {
      positions.add(point);
      positions.add(point.translate(0, depth));
      texture.add(point.scale(sx, sy));
      texture.add(point.translate(0, -depth * 1.3).scale(sx, sy));
      colors.add(crest);
      colors.add(clear);
    }
    final strip = ui.Vertices(
      ui.VertexMode.triangleStrip,
      positions,
      textureCoordinates: texture,
      colors: colors,
    );
    try {
      canvas.drawVertices(
        strip,
        BlendMode.modulate,
        Paint()..shader = reflection,
      );
    } finally {
      strip.dispose();
    }
    canvas.drawPath(
      Path()..addPolygon(edge, false),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = Colors.white.withValues(alpha: .64 * fade),
    );
  }

  @override
  bool shouldRepaint(_LiquidPainter oldDelegate) =>
      image != oldDelegate.image || origin != oldDelegate.origin;
}

double _smooth(double value) {
  final t = value.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

Path _unrevealedArea(Size size, Offset origin, double p, List<Offset> edge) {
  final w = size.width, h = size.height, x = origin.dx, y = origin.dy;
  final path = Path();
  final fill = _smooth((p - .24) / .76);
  final surface = h - 4 - fill * (h + 36);
  final end = math.min(
    y + (h - y + 8) * math.pow((p / .2).clamp(0, 1), 1.7),
    surface + 16,
  );
  final taper = 1 - _smooth((p - .76) / .15);
  final scale = (w / 800).clamp(.65, 1.3);
  void drop(double dx, double dy, double rx, double ry) {
    path.addOval(
      Rect.fromCenter(center: Offset(dx, dy), width: rx * 2, height: ry * 2),
    );
  }

  final hasStream = end > y && taper > .001;
  if (hasStream) {
    final left = <Offset>[], right = <Offset>[];
    for (var i = 0; i <= 24; i++) {
      final t = i / 24;
      final sway =
          math.sin(t * 9 - p * 19) *
          (2 + 9 * t) *
          scale *
          math.sin(t * math.pi / 2);
      final half =
          (4.2 + math.sin(t * 16 + p * 30) * 1.8 + t * 2) * scale * taper;
      left.add(Offset(x + sway - half, y + (end - y) * t));
      right.add(Offset(x + sway + half, y + (end - y) * t));
    }
    // Clockwise subpaths keep overlapping liquid shapes filled (nonzero rule).
    path.moveTo(right.first.dx, right.first.dy);
    for (final point in [...right.skip(1), ...left.reversed]) {
      path.lineTo(point.dx, point.dy);
    }
    path.close();
    drop(
      right.last.dx - (right.last.dx - left.last.dx) / 2,
      end,
      (right.last.dx - left.last.dx) / 2,
      6 * scale * taper,
    );
    for (var i = 0; i < 5; i++) {
      final t = (p * 2.1 + i * .21) % 1;
      final dy = y + 14 + t * (h - y);
      if (dy < math.min(end + 30, surface - 5)) {
        drop(
          x + math.sin(i * 4 + p * 17) * (12 + 9 * t),
          dy,
          (2.5 + i % 3) * taper * scale,
          (4 + i % 3) * taper * scale,
        );
      }
    }
  }
  if (p >= .2) {
    final spread = 32 + (p - .2) * w * 5.2;
    final l = math.max(-24.0, x - spread), r = math.min(w + 24, x + spread);
    final amp = (7 + math.sin(p * 5) * 4) * (1 - _smooth((p - .9) / .1));
    path.moveTo(l, h + 30);
    for (var i = 0; i <= 64; i++) {
      final px = l + (r - l) * i / 64;
      final distance = (px - x).abs();
      final ripple =
          math.sin(distance * .055 - (p - .2) * 55) *
          13 *
          math.exp(-distance / 190) *
          (1 - _smooth((p - .3) / .22));
      final point = Offset(
        px,
        surface +
            math.sin(px / 105 + p * 21) * amp +
            math.sin(px / 51 - p * 13) * amp * .38 +
            ripple,
      );
      path.lineTo(point.dx, point.dy);
      edge.add(point);
    }
    path.lineTo(r, h + 30);
    path.close();
    final age = ((p - .2) / .22).clamp(0.0, 1.0);
    if (age < 1) {
      final strength = math.sin(age * math.pi);
      final impact = _smooth((p - .2) / .1);
      path.moveTo(x - 29 * impact, surface + 12);
      path.quadraticBezierTo(
        x - 20,
        surface - 48 * strength,
        x - 9,
        surface - 10,
      );
      path.quadraticBezierTo(x, surface - 66 * strength, x + 9, surface - 10);
      path.quadraticBezierTo(
        x + 25,
        surface - 40 * strength,
        x + 33 * impact,
        surface + 12,
      );
      path.close();
      for (var i = 0; i < 10; i++) {
        final vx = (i.isOdd ? 1 : -1) * (30 + i * 13) * scale;
        drop(
          x + vx * age * 2,
          h - (55 + i % 4 * 24) * math.sin(age * math.pi),
          (2.5 + i % 3) * (1 - age),
          (3.5 + i % 3) * (1 - age),
        );
      }
    }
  }
  final bounds = Offset.zero & size;
  // After the splash and stream vanish the wave is one simple contour.
  // Inside the existing viewport clip its inverse needs no boolean operation.
  if (!hasStream && p >= .42) {
    return path
      ..fillType = PathFillType.evenOdd
      ..addRect(bounds);
  }
  // Droplets overlap during impact. Even-odd would open holes in the water.
  return Path.combine(PathOperation.difference, Path()..addRect(bounds), path);
}
