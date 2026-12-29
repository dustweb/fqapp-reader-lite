import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:material_ui/material_ui.dart';
import 'expressive_motion.dart';

typedef SlideCommand = ({String label, IconData icon, VoidCallback run});

/// Sliding only reveals actions. The original callbacks still own confirmation.
class ExpressiveSlide extends StatelessWidget {
  const ExpressiveSlide({
    super.key,
    required this.child,
    required this.commands,
    this.destructiveLast = false,
    this.enabled = true,
    this.inPager = false,
  });
  final Widget child;
  final List<SlideCommand> commands;
  final bool destructiveLast;
  final bool enabled;
  final bool inPager;

  @override
  Widget build(BuildContext context) {
    if (!enabled || !expressiveInteractions(context)) return child;
    final c = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        return ClipRect(
          child: Slidable(
            enabled: !inPager,
            endActionPane: ActionPane(
              extentRatio: (commands.length * 76 / box.maxWidth).clamp(
                .12,
                .82,
              ),
              motion: const DrawerMotion(),
              children: [
                for (final (index, action) in commands.indexed)
                  CustomSlidableAction(
                    padding: EdgeInsets.zero,
                    borderRadius: BorderRadius.circular(18),
                    backgroundColor:
                        destructiveLast && index == commands.length - 1
                        ? c.errorContainer
                        : index.isEven
                        ? c.secondaryContainer
                        : c.tertiaryContainer,
                    foregroundColor:
                        destructiveLast && index == commands.length - 1
                        ? c.onErrorContainer
                        : index.isEven
                        ? c.onSecondaryContainer
                        : c.onTertiaryContainer,
                    onPressed: (_) => action.run(),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(action.icon, size: 21),
                          const SizedBox(height: 4),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(action.label, maxLines: 1),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            child: inPager
                ? Builder(
                    builder: (context) {
                      final controller = Slidable.of(context)!;
                      return RawGestureDetector(
                        behavior: HitTestBehavior.opaque,
                        gestures: {
                          _EndPaneDrag:
                              GestureRecognizerFactoryWithHandlers<
                                _EndPaneDrag
                              >(
                                _EndPaneDrag.new,
                                (drag) => drag
                                  ..gestureSettings =
                                      MediaQuery.gestureSettingsOf(context)
                                  ..configure(controller, box.maxWidth),
                              ),
                        },
                        child: child,
                      );
                    },
                  )
                : child,
          ),
        );
      },
    );
  }
}

/// A closed row only competes for drags toward the end actions. Let the
/// surrounding PageView own the opposite direction from the first movement.
class _EndPaneDrag extends HorizontalDragGestureRecognizer {
  late SlidableController _controller;
  late double _startY;
  bool _dragging = false;

  double get _sign => _controller.isLeftToRight ? -1.0 : 1.0;

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind kind,
    double? slop,
  ) =>
      (_controller.ratio != 0 || globalDistanceMoved * _sign > 0) &&
      globalDistanceMoved.abs() > (lastPosition.global.dy - _startY).abs() &&
      super.hasSufficientGlobalDistanceToAccept(kind, slop);

  void configure(SlidableController controller, double width) {
    _controller = controller;
    dragStartBehavior = DragStartBehavior.down;
    onDown = (details) => _startY = details.globalPosition.dy;
    onStart = (_) => _dragging = true;
    onUpdate = (details) {
      final next = controller.ratio + details.delta.dx / width;
      controller.ratio =
          _sign *
          (next * _sign).clamp(0.0, controller.endActionPaneExtentRatio);
    };
    onEnd = (details) {
      _dragging = false;
      final velocity = details.velocity.pixelsPerSecond.dx * _sign;
      final open = velocity == 0
          ? controller.ratio.abs() >= controller.endActionPaneExtentRatio / 2
          : velocity > 0;
      if (open) {
        unawaited(controller.openCurrentActionPane());
      } else {
        unawaited(controller.close());
      }
    };
    onCancel = () {
      if (_dragging) unawaited(controller.close());
      _dragging = false;
    };
  }
}
