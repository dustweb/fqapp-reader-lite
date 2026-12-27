import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../services/audio_time_format.dart';
import 'expressive_motion.dart';

/// The stock Slider owns gestures, keyboard input, focus and accessibility.
/// Only the background painter listens to the wave animation.
class ExpressiveWavySlider extends StatefulWidget {
  const ExpressiveWavySlider({
    super.key,
    required this.value,
    required this.max,
    required this.playing,
    required this.accent,
    required this.line,
    required this.onChanged,
    required this.onChangeEnd,
    this.timeColor,
  });

  final double value;
  final double max;
  final bool playing;
  final Color accent;
  final Color line;
  final Color? timeColor;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  State<ExpressiveWavySlider> createState() => _ExpressiveWavySliderState();
}

class _ExpressiveWavySliderState extends State<ExpressiveWavySlider>
    with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(ExpressiveWavySlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
  }

  void _syncMotion() {
    final run =
        expressiveMotionEnabled(context) &&
        widget.playing &&
        widget.onChanged != null &&
        widget.value > 0 &&
        widget.value < widget.max;
    if (run == _phase.isAnimating) return;
    if (run) {
      _phase.repeat();
    } else {
      _phase.stop();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  String _format(double value) => formatAudioProgress(
    Duration(milliseconds: value.round()),
    Duration(milliseconds: widget.max.round()),
  );

  @override
  Widget build(BuildContext context) {
    final compact = widget.timeColor != null;
    final enabled = widget.onChanged != null;
    final label = _format(widget.value);
    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Stack(
          alignment: Alignment.center,
          children: [
            CustomPaint(
              painter: _WavePainter(
                phase: _phase,
                ratio: widget.value / widget.max,
                rtl: Directionality.of(context) == TextDirection.rtl,
                accent: enabled ? widget.accent : widget.line,
                line: widget.line,
              ),
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  // With zero internal padding the painter and track share endpoints.
                  padding: EdgeInsets.zero,
                  trackShape: const RoundedRectSliderTrackShape(),
                  activeTrackColor: Colors.transparent,
                  inactiveTrackColor: Colors.transparent,
                  disabledActiveTrackColor: Colors.transparent,
                  disabledInactiveTrackColor: Colors.transparent,
                  thumbColor: widget.accent,
                  disabledThumbColor: widget.line,
                  thumbShape: const HandleThumbShape(),
                  thumbSize: WidgetStatePropertyAll(Size(4, compact ? 16 : 24)),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 14,
                  ),
                  showValueIndicator: compact
                      ? ShowValueIndicator.never
                      : ShowValueIndicator.onDrag,
                ),
                child: Slider(
                  key: const ValueKey('audio-seek'),
                  value: widget.value,
                  max: widget.max,
                  label: label,
                  semanticFormatterCallback: _format,
                  onChanged: widget.onChanged,
                  onChangeEnd: widget.onChangeEnd,
                ),
              ),
            ),
            if (compact)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 13,
                child: IgnorePointer(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.1,
                        color: widget.timeColor,
                        fontWeight: FontWeight.w600,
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
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.phase,
    required this.ratio,
    required this.rtl,
    required this.accent,
    required this.line,
  }) : super(repaint: phase);

  final Animation<double> phase;
  final double ratio;
  final bool rtl;
  final Color accent;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(rtl ? size.width : 0, size.height / 2);
    if (rtl) canvas.scale(-1, 1);
    final thumb = size.width * ratio;
    const gap = 7.0;
    final paint = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    if (thumb + gap < size.width) {
      canvas.drawLine(Offset(thumb + gap, 0), Offset(size.width, 0), paint);
    }
    final end = thumb - gap;
    if (end > 0) {
      final path = Path();
      for (var x = 2.0; x < end; x += 2) {
        final taper = math.min(1.0, math.min(x, end - x) / 10);
        path.lineTo(
          x,
          3.5 * taper * math.sin((x / 26 - phase.value) * 2 * math.pi),
        );
      }
      path.lineTo(end, 0);
      canvas.drawPath(path, paint..color = accent);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      ratio != old.ratio ||
      rtl != old.rtl ||
      accent != old.accent ||
      line != old.line ||
      phase != old.phase;
}
