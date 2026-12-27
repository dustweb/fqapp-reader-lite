import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kTouchSlop, kPrimaryButton;
import 'package:material_ui/material_ui.dart';

import '../services/app_theme.dart';
import '../services/renderer_capabilities.dart';
import 'wenku/src/performance_preferences.dart';

/// Also used above EffectMediaQuery (notably the application lock).
abstract final class AppMotion {
  static bool enabled(BuildContext context) =>
      !MediaQuery.disableAnimationsOf(context) &&
      !MediaQuery.accessibleNavigationOf(context) &&
      !MediaQuery.highContrastOf(context) &&
      PerformanceScope.of(context).motion &&
      !einkModeNotifier.value &&
      !useLightEffects;
}

/// Briefly compress the surface under a finger. The actual control keeps its
/// gesture recognizer, focus, semantics, and unscaled hit target.
class JellyPress extends StatefulWidget {
  const JellyPress({super.key, required this.child, this.enabled = true});

  final Widget child;
  final bool enabled;

  @override
  State<JellyPress> createState() => _JellyPressState();
}

class _JellyPressState extends State<JellyPress>
    with SingleTickerProviderStateMixin {
  late final _pressure = AnimationController.unbounded(vsync: this);
  int? _pointer;
  Offset _down = Offset.zero;
  bool _enabled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(JellyPress oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    _enabled = widget.enabled && AppMotion.enabled(context);
    if (!_enabled) {
      _pointer = null;
      _pressure.value = 0;
    }
  }

  void _press(PointerDownEvent event) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event.pointer;
    _down = event.position;
    _pressure
        .animateTo(
          1,
          duration: const Duration(milliseconds: 80),
          curve: Curves.easeOut,
        )
        .then((_) {
          // A quick tap still gets one full contact before rebounding.
          if (_pointer == null && mounted && _enabled) _release();
        });
  }

  void _release({bool cancel = false}) {
    _pressure.animateTo(
      0,
      duration: Duration(milliseconds: cancel ? 90 : 260),
      curve: cancel ? Curves.easeOut : Curves.easeOutBack,
    );
  }

  void _cancel(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _release(cancel: true);
  }

  @override
  void dispose() {
    // The original hit path can still receive move, up and cancel events.
    _pointer = null;
    _pressure.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _enabled ? _press : null,
    onPointerMove: (event) {
      if ((event.position - _down).distanceSquared > kTouchSlop * kTouchSlop) {
        _cancel(event);
      }
    },
    onPointerUp: (event) {
      if (_pointer != event.pointer) return;
      _pointer = null;
      if (!_pressure.isAnimating) _release();
    },
    onPointerCancel: _cancel,
    child: AnimatedBuilder(
      animation: _pressure,
      builder: (context, child) => Transform.scale(
        scaleX: 1 - .032 * _pressure.value,
        scaleY: 1 - .065 * _pressure.value,
        transformHitTests: false,
        child: child,
      ),
      child: widget.child,
    ),
  );
}

/// One travelling highlight on activation. No idle ticker or blur layer.
class FlowBorder extends StatefulWidget {
  const FlowBorder({
    super.key,
    required this.child,
    required this.active,
    this.radius = 16,
    this.color,
  });

  final Widget child;
  final bool active;
  final double radius;
  final Color? color;

  @override
  State<FlowBorder> createState() => _FlowBorderState();
}

class _FlowBorderState extends State<FlowBorder>
    with SingleTickerProviderStateMixin {
  late final _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 880),
  );
  bool _active = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(FlowBorder oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final active = widget.active && AppMotion.enabled(context);
    if (active == _active) return;
    _active = active;
    if (active) {
      _sweep.forward(from: 0);
    } else {
      _sweep.reset();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: _active
        ? _FlowPainter(
            _sweep,
            widget.color ?? Theme.of(context).colorScheme.primary,
            widget.radius,
          )
        : null,
    child: widget.child,
  );
}

class _FlowPainter extends CustomPainter {
  _FlowPainter(this.sweep, this.color, this.radius) : super(repaint: sweep);

  final Animation<double> sweep;
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final t = sweep.value;
    if (t <= 0 || t >= 1 || size.shortestSide < 3) return;
    final rect = (Offset.zero & size).deflate(.9);
    final clear = color.withAlpha(0);
    final strength = math.sin(math.pi * t);
    final light = Color.lerp(color, Colors.white, .45)!;
    final shader = SweepGradient(
      colors: [
        clear,
        color.withValues(alpha: strength * .82),
        light.withValues(alpha: strength),
        clear,
      ],
      stops: const [0, .21, .25, .3],
      transform: GradientRotation(math.pi * (2 * t - 1)),
    ).createShader(rect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(radius)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..shader = shader,
    );
  }

  @override
  bool shouldRepaint(_FlowPainter oldDelegate) =>
      sweep != oldDelegate.sweep ||
      color != oldDelegate.color ||
      radius != oldDelegate.radius;
}
