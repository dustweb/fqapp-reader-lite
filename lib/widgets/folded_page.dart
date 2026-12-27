import 'package:material_ui/material_ui.dart';

/// Adjacent pages share the same vertical hinge. Only the far edges recede.
/// The existing page layers and the navigation controller do all the work.
class FoldedPage extends StatelessWidget {
  const FoldedPage({
    super.key,
    required this.position,
    required this.width,
    required this.child,
  });

  /// Signed distance from the viewport, in page widths.
  final double position;
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final distance = position.abs();
    final left = position < 0;
    final folding = distance > 0 && distance < 1 && width > 0;
    final matrix = Matrix4.translationValues(position * width, 0, 0);
    if (folding) {
      matrix.multiply(
        Matrix4.identity()
          ..setEntry(3, 2, -.32 / width)
          ..rotateY(.46 * position),
      );
    }
    return Transform(
      alignment: left ? Alignment.centerRight : Alignment.centerLeft,
      transform: matrix,
      child: CustomPaint(
        foregroundPainter: folding ? _FoldShade(position) : null,
        child: child,
      ),
    );
  }
}

class _FoldShade extends CustomPainter {
  const _FoldShade(this.position);

  final double position;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final gradient = LinearGradient(
      begin: position < 0 ? Alignment.centerRight : Alignment.centerLeft,
      end: position < 0 ? Alignment.centerLeft : Alignment.centerRight,
      colors: [
        Colors.black.withValues(alpha: .22 * position.abs()),
        Colors.transparent,
      ],
      stops: const [0, .36],
    );
    canvas.drawRect(rect, Paint()..shader = gradient.createShader(rect));
  }

  @override
  bool shouldRepaint(_FoldShade oldDelegate) =>
      position != oldDelegate.position;
}
