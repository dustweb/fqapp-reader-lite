import 'package:material_ui/material_ui.dart';

/// Reflow an equal-height shelf by book rather than by pixel offset. Each
/// tab/layout owns a controller so an offstage tab cannot move its neighbour.
class ShelfGridController extends ScrollController {
  late _Rows _rows;

  ShelfGridController configure({
    required int columns,
    required double stride,
    required int count,
    required Object Function(int) keyAt,
  }) {
    _rows = _Rows(columns, stride, count, keyAt);
    return this;
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ShelfPosition(
    this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _Rows {
  const _Rows(this.columns, this.stride, this.count, this.keyAt);

  final int columns;
  final double stride;
  final int count;
  final Object Function(int) keyAt;

  int indexOf(Object key, int fallback) {
    final index = fallback.clamp(0, count - 1);
    if (keyAt(index) == key) return index;
    // Only search when items moved during the resize. A removed item leaves
    // its successor at the same index (or the last item at the end).
    for (int i = 0; i < count; i++) {
      if (keyAt(i) == key) return i;
    }
    return index;
  }
}

class _ShelfPosition extends ScrollPositionWithSingleContext {
  _ShelfPosition(
    this.controller, {
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  final ShelfGridController controller;
  _Rows? _previous;
  ({Object key, int index, double fraction})? _anchor;

  @override
  void didUpdateScrollPositionBy(double delta) {
    // Keep the original book through consecutive resizes, even if it moved
    // to the middle of a row. A real scroll establishes a new anchor.
    _anchor = null;
    super.didUpdateScrollPositionBy(delta);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final old = _previous;
    final next = _previous = controller._rows;
    if (old != null &&
        old.count > 0 &&
        next.count > 0 &&
        (old.columns != next.columns || old.stride != next.stride) &&
        pixels >= 0 &&
        old.stride > 0) {
      final row = pixels / old.stride;
      final index = (row.round() * old.columns).clamp(0, old.count - 1);
      final anchor =
          _anchor ??
          (key: old.keyAt(index), index: index, fraction: row - row.round());
      final current = next.indexOf(anchor.key, anchor.index);
      _anchor = (
        key: next.keyAt(current),
        index: current,
        fraction: anchor.fraction,
      );
      final target = ((current ~/ next.columns + anchor.fraction) * next.stride)
          .clamp(minScrollExtent, maxScrollExtent);
      if ((target - pixels).abs() > .01) {
        // Re-layout before paint, including width-only resizes where the
        // viewport height and the total extent both happen to stay the same.
        correctPixels(target);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
