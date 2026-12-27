import 'package:material_ui/material_ui.dart';

import '../../models/media_item.dart';
import '../../models/shelf_identity.dart';
import '../../services/app_locale_service.dart';
import '../home/home_archive.dart';
import '../wenku/wenku_theme.dart' show WenkuTheme;

/// A missing book keeps its cloth colour across discovery, search and shelf.
/// Tint is composited over the archive's charcoal stock. The shelf supplies
/// its own title and author, so the ornament moves above the type.
class BookBinding extends CustomPainter {
  BookBinding(MediaItem item, {required this.monochrome, bool shelf = false})
    : cloth = colorFor(item),
      title = shelf ? null : item.title.trim(),
      _traditional = AppLocaleService.instance.isTraditionalChinese;

  final Color cloth;
  final bool monochrome;
  final String? title;
  final bool _traditional;

  static const stock = WenkuTheme.accent;
  static const _colors = [
    Color(0xff476c64),
    Color(0xff945547),
    Color(0xff496484),
    Color(0xff86683f),
    Color(0xff6f597b),
    Color(0xff326f79),
    Color(0xff86546a),
    Color(0xff696e4e),
  ];

  static Color colorFor(MediaItem item) {
    final seed = (item.seriesId ?? item.id).trim().isEmpty
        ? item.title.trim()
        : ShelfIdentity.contentKeyOf(item);
    // Same stable character fold as theme albums; no randomised hashCode.
    final index = seed.codeUnits.fold<int>(
      0,
      (value, unit) => (value * 31 + unit) & 0x7fffffff,
    );
    return _colors[index % _colors.length];
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final w = size.width;
    final h = size.height;
    if (!monochrome) {
      canvas.drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [cloth, cloth.withValues(alpha: .48)],
          ).createShader(rect),
      );
    }
    if (size.shortestSide < 18) return;
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w < 70 ? .6 : .85
      ..color = monochrome ? Colors.white : const Color(0x82ffedcb);
    // The spine and hairline frame remain visible against a near-black shelf.
    final spine = w * .055;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, spine, h),
      Paint()..color = const Color(0x30000000),
    );
    canvas.drawLine(Offset(spine, 0), Offset(spine, h), ink);
    final frame = Rect.fromLTRB(w * .09, h * .055, w * .95, h * .945);
    canvas.drawRect(frame, ink);
    if (!monochrome) {
      // A small sun and a few contour lines, away from the title and badge.
      final shelf = title == null;
      final center = Offset(w * (shelf ? .27 : .71), h * (shelf ? .18 : .55));
      canvas.drawCircle(
        center,
        size.shortestSide * .076,
        Paint()..color = const Color(0xd0ffdfaa),
      );
      for (var i = 0; i < (shelf ? 2 : 4); i++) {
        final y = center.dy + h * ((shelf ? .01 : .08) + i * .035);
        final ridge = Path()
          ..moveTo(shelf ? frame.left : w * .38, y + h * .1)
          ..cubicTo(w * .56, y + h * .1, w * .59, y, frame.right, y);
        canvas.drawPath(ridge, ink);
      }
    }
    if (title != null) _paintTitle(canvas, size);
  }

  void _paintTitle(Canvas canvas, Size size) {
    final text = AppLocaleService.instance.convert(
      title!.isEmpty ? '未命名作品' : title!,
    );
    final vertical = size.height > size.width && text.runes.first > 0x2e80;
    final fontSize = (size.shortestSide * .135).clamp(8.0, 24.0);
    final lineCount = (size.height * .76 / (fontSize * 1.22)).floor().clamp(
      1,
      8,
    );
    final painter = TextPainter(
      text: TextSpan(
        text: vertical ? text.characters.take(lineCount).join('\n') : text,
        style: homeSerifStyle(
          size: fontSize,
          color: Colors.white,
          height: 1.22,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: vertical ? lineCount : (lineCount / 2).ceil(),
      ellipsis: vertical ? null : '…',
    )..layout(maxWidth: size.width * .69);
    painter.paint(canvas, Offset(size.width * .17, size.height * .115));
    painter.dispose();
  }

  @override
  bool shouldRepaint(BookBinding oldDelegate) =>
      oldDelegate.cloth != cloth ||
      oldDelegate.title != title ||
      oldDelegate.monochrome != monochrome ||
      oldDelegate._traditional != _traditional;
}
