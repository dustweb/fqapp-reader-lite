part of '../../pages/tts_player_page.dart';

/// Draw a local jacket for books without a cover. All coordinates are in
/// the 210 × 280 reference frame, including the double ruled border.
class _JacketArt extends CustomPainter {
  const _JacketArt(this.paper, this.ink, this.eink);
  final Color paper, ink;
  final bool eink;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 210, size.height / 280);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 210, 280),
      Paint()..color = paper,
    );
    final brush = Paint()..color = ink.withValues(alpha: .09);
    if (!eink) {
      canvas.drawCircle(const Offset(160, 55), 21, brush);
      for (var layer = 0; layer < 3; layer++) {
        final path = Path()..moveTo(0, 280);
        for (var x = 0; x <= 210; x++) {
          final height =
              216 +
              17 * layer +
              11 * math.sin(x * .044 + layer * 2.3) +
              4 * math.cos(x * .1 + layer) +
              1.2 * math.cos(x * .41);
          path.lineTo(x.toDouble(), height);
        }
        canvas.drawPath(
          path
            ..lineTo(210, 280)
            ..close(),
          brush,
        );
      }
    }
    brush
      ..color = ink.withValues(alpha: eink ? 1 : .53)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .7;
    canvas.drawRect(const Rect.fromLTRB(7, 7, 203, 273), brush);
    brush.strokeWidth = .4;
    canvas.drawRect(const Rect.fromLTRB(10, 10, 200, 270), brush);
    for (final x in [10.0, 200.0]) {
      for (final y in [10.0, 270.0]) {
        canvas.save();
        canvas.translate(x, y);
        canvas.scale(x < 105 ? 1 : -1, y < 140 ? 1 : -1);
        canvas.drawPath(
          Path()
            ..moveTo(0, 18)
            ..lineTo(6, 18)
            ..lineTo(6, 6)
            ..lineTo(18, 6)
            ..lineTo(18, 0)
            ..moveTo(0, 11)
            ..lineTo(11, 11)
            ..lineTo(11, 0),
          brush,
        );
        canvas.restore();
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_JacketArt old) =>
      paper != old.paper || ink != old.ink || eink != old.eink;
}

/// Keep the blurred jacket separate from the animated wash, so that a frame
/// of the gradient never decodes or blurs the image again.
class _Atmosphere extends StatefulWidget {
  const _Atmosphere({
    required this.tint,
    required this.moving,
    required this.cover,
  });
  final Color? tint;
  final bool moving;
  final MediaItem? cover;

  @override
  State<_Atmosphere> createState() => _AtmosphereState();
}

class _AtmosphereState extends State<_Atmosphere>
    with SingleTickerProviderStateMixin {
  late final AnimationController _flow = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 18),
  );

  @override
  void initState() {
    super.initState();
    if (widget.moving) _flow.repeat();
  }

  @override
  void didUpdateWidget(_Atmosphere oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.moving == oldWidget.moving) return;
    if (widget.moving) {
      _flow.repeat();
    } else {
      _flow.stop();
    }
  }

  @override
  void dispose() {
    _flow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final tone = widget.tint ?? p.custom?.accent ?? const Color(0xffc28380);
    final base = p.dark ? p.canvas : const Color(0xfffaf8f7);
    return ExcludeSemantics(
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.lerp(base, tone, p.dark ? .24 : .32)!,
                  Color.lerp(base, tone, .11)!,
                  base,
                ],
              ),
            ),
          ),
          if (widget.cover case final item?)
            RepaintBoundary(
              child: Opacity(
                opacity: p.dark ? .15 : .10,
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 36, sigmaY: 36),
                  child: ShelfCoverImage(
                    item: item,
                    width: 180,
                    height: 240,
                    radius: 0,
                    fallback: const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          RepaintBoundary(
            child: AnimatedBuilder(
              animation: _flow,
              builder: (context, child) {
                final angle = _flow.value * math.pi * 2;
                return DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(
                        math.cos(angle) * .72,
                        -.65 + math.sin(angle) * .25,
                      ),
                      radius: 1.1,
                      colors: [
                        _accent(p).withValues(alpha: p.dark ? .12 : .06),
                        tone.withValues(alpha: 0),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
