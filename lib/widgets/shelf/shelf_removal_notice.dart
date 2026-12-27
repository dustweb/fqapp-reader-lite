import 'package:material_ui/material_ui.dart';

import '../app_motion.dart';

/// The success notice owns the effect. An optimistic removal, failed write,
/// or user navigating away never leaves a separate animation on the page.
class ShelfRemovalNotice extends StatelessWidget {
  const ShelfRemovalNotice(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    final body = Theme.of(context).textTheme.bodyMedium;
    final text = Text(
      message,
      style: TextStyle(
        fontFamily: style.fontFamily ?? body?.fontFamily,
        fontFamilyFallback:
            style.fontFamilyFallback ?? body?.fontFamilyFallback,
      ),
    );
    if (!AppMotion.enabled(context)) return text;
    final color = style.color ?? Theme.of(context).colorScheme.onInverseSurface;
    final minWidth = MediaQuery.textScalerOf(context).scale(14) * 11;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep the undo action and the entire message legible on small screens.
        if (constraints.maxWidth < minWidth) return text;
        return Row(
          children: [
            RepaintBoundary(
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 740),
                builder: (context, t, _) => CustomPaint(
                  key: const Key('shelf-bookmark-dissolve'),
                  size: const Size(32, 28),
                  painter: _BookmarkDissolve(color, t),
                ),
              ),
            ),
            Expanded(child: text),
          ],
        );
      },
    );
  }
}

/// A notched ribbon breaks into 2dp fragments and reveals a check. No
/// screenshots, random state, timers or scrolling content are retained.
class _BookmarkDissolve extends CustomPainter {
  const _BookmarkDissolve(this.color, this.progress);

  final Color color;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint();
    if (progress < .9) {
      for (var row = 0; row < 9; row++) {
        for (var col = 0; col < 6; col++) {
          if (row - 6 > (col - 2.5).abs()) continue;
          final seed = (row * 7 + col * 13) % 19;
          // Wait for the snackbar to rise, then peel from the top right.
          final start = .2 + row * .022 + (5 - col) * .014 + seed * .003;
          final t = ((progress - start) / .39).clamp(0.0, 1.0);
          if (t == 1) continue;
          final spread = Curves.easeOutQuad.transform(t);
          final center = Offset(
            6 + col * 2 + (4 + seed % 9) * spread,
            6 + row * 2 + (seed % 11 - 5) * spread,
          );
          final side = 2.05 - 1.6 * t;
          ink.color = color.withValues(alpha: color.a * (1 - t * t));
          canvas.drawRect(
            Rect.fromCenter(center: center, width: side, height: side),
            ink,
          );
        }
      }
    }
    if (progress <= .58) return;
    final t = const Interval(
      .58,
      1,
      curve: Curves.easeOutCubic,
    ).transform(progress);
    const start = Offset(4, 14);
    const corner = Offset(9, 19);
    const finish = Offset(20, 8);
    ink
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.3;
    canvas.drawLine(
      start,
      Offset.lerp(start, corner, (3 * t).clamp(0.0, 1.0))!,
      ink,
    );
    if (t > 1 / 3) {
      canvas.drawLine(
        corner,
        Offset.lerp(corner, finish, (3 * t - 1) / 2)!,
        ink,
      );
    }
  }

  @override
  bool shouldRepaint(_BookmarkDissolve oldDelegate) =>
      progress != oldDelegate.progress || color != oldDelegate.color;
}
