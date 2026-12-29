import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../app_motion.dart';
import '../home/home_design.dart';

/// Interaction availability is independent of animated presentation.
bool expressiveInteractions(BuildContext context) =>
    HomePalette.of(context).builtInExpressive;

/// Keep custom theme packages and motion-sensitive modes on their existing controls.
bool useExpressiveControls(BuildContext context, HomePalette palette) =>
    palette.builtInExpressive && expressiveMotionEnabled(context);

bool expressiveControls(BuildContext context) =>
    useExpressiveControls(context, HomePalette.of(context));

bool expressiveMotionEnabled(BuildContext context) =>
    AppMotion.enabled(context);

/// Only used for geometry. Opacity and color interpolation must stay in [0, 1].
class ExpressiveSpring extends Curve {
  const ExpressiveSpring();
  static const duration = Duration(milliseconds: 380);
  static final _spring = SpringSimulation(
    Springs.expressiveFastSpatial,
    0,
    1,
    0,
  );

  @override
  double transformInternal(double t) =>
      _spring.x(t * duration.inMilliseconds / 1000);
}
