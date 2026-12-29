import 'package:material_3_expressive/material_3_expressive.dart'
    show M3EBadge, M3EBadgeAlignment;
import 'package:material_ui/material_ui.dart';
import 'expressive_motion.dart';

/// Shared corners for long, lazily built lists of complex rows (e.g. sources).
ShapeBorder groupedRowShape(int index, int length) => RoundedRectangleBorder(
  borderRadius: BorderRadius.vertical(
    top: Radius.circular(index == 0 ? 24 : 5),
    bottom: Radius.circular(index == length - 1 ? 24 : 5),
  ),
);

/// A stand-alone badge reserves space for the label instead of overflowing
/// the cover or the section title like an icon-attached badge.
class ExpressiveStatus extends StatelessWidget {
  const ExpressiveStatus({
    super.key,
    this.count,
    this.label,
    required this.description,
    this.muted = false,
  }) : assert((count == null) != (label == null));
  final int? count;
  final String? label;
  final String description;
  final bool muted;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return AnimatedSwitcher(
      duration: expressiveMotionEnabled(context)
          ? const Duration(milliseconds: 180)
          : Duration.zero,
      child: M3EBadge(
        key: ValueKey((count, label)),
        count: count,
        label: label,
        maxCount: 99,
        semanticLabel: description,
        alignment: M3EBadgeAlignment.topCenter,
        offset: const Offset(0, 17),
        backgroundColor: muted ? c.secondaryContainer : c.primary,
        foregroundColor: muted ? c.onSecondaryContainer : c.onPrimary,
        child: SizedBox(
          width: label == null && (count ?? 0) < 10 ? 22 : 36,
          height: 18,
        ),
      ),
    );
  }
}
