import 'package:flutter/widgets.dart';

import '../services/app_log.dart';

/// Coordinates root-route system Back presses between [RootShell] and kept-alive
/// root tab children (such as [LibraryPage] edit mode) that share the same
/// [ModalRoute].
class RootBackCoordinatorController extends NavigatorObserver {
  VoidCallback? onResetExit;
  int _depth = 0;
  int _leaving = 0;

  bool get isLeaving => _leaving > 0;

  void resetExit() => onResetExit?.call();

  void _changed(String event, Route<dynamic>? route) {
    resetExit();
    // Route names and arguments may contain URLs, queries or book titles.
    AppLog.i('navigation', '$event route=${route.runtimeType} depth=$_depth');
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _depth++;
    _changed('push', route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _depth--;
    _changed('pop', route);
    // A popped page or popup may still be visible. The root's secondary
    // animation alone doesn't track dialog and bottom sheet transitions.
    if (route is TransitionRoute<dynamic>) {
      _leaving++;
      route.completed.then<void>((_) => _leaving--);
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _depth--;
    _changed('remove', route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _changed('replace', newRoute);
  }

  final Set<bool Function()> _blockers = <bool Function()>{};

  void addBlocker(bool Function() blocker) => _blockers.add(blocker);

  void removeBlocker(bool Function() blocker) => _blockers.remove(blocker);

  /// Returns `true` when an active child tab will handle the Back press itself,
  /// so the root shell must NOT trigger double-back exit confirmation.
  bool shouldYield() {
    for (final blocker in _blockers) {
      if (blocker()) return true;
    }
    return false;
  }
}

class RootBackCoordinator extends InheritedWidget {
  const RootBackCoordinator({
    super.key,
    required this.controller,
    required super.child,
  });

  final RootBackCoordinatorController controller;

  static RootBackCoordinatorController? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<RootBackCoordinator>()?.controller;

  @override
  bool updateShouldNotify(RootBackCoordinator oldWidget) =>
      controller != oldWidget.controller;
}
