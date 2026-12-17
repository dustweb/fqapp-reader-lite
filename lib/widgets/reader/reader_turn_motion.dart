import 'package:flutter/widgets.dart';

import '../../services/reader_preferences.dart';
import '../wenku/src/performance_preferences.dart';

/// Resolve display policy without rewriting the user's saved animation.
ReaderPageTurnStyle effectiveReaderTurnStyle(
  BuildContext context, {
  required ReaderPageTurnStyle style,
  bool eink = false,
  bool instantSwipe = false,
}) =>
    eink ||
        instantSwipe ||
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context) ||
        PerformanceScope.reduceMotionOf(context) ||
        !PerformanceScope.of(context).motion
    ? ReaderPageTurnStyle.none
    : style;
