import 'dart:async';

import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_log.dart';
import '../services/desktop_platform.dart';
import 'root_back_coordinator.dart';

/// Confirms exits on the home route or while the app lock is still checking.
class AndroidBackGuard extends StatefulWidget {
  const AndroidBackGuard({
    super.key,
    required RootBackCoordinatorController this.controller,
    required this.child,
    this.now,
    this.onExitApp,
  });

  const AndroidBackGuard.beforeNavigation({super.key, required this.child})
    : controller = null,
      now = null,
      onExitApp = null;

  final RootBackCoordinatorController? controller;
  final Widget child;
  final DateTime Function()? now;
  final VoidCallback? onExitApp;

  @override
  State<AndroidBackGuard> createState() => _AndroidBackGuardState();
}

class _AndroidBackGuardState extends State<AndroidBackGuard>
    with WidgetsBindingObserver {
  static const _window = Duration(seconds: 2);
  DateTime? _firstBack;
  Object? _prompt;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.controller?.onResetExit = _reset;
    WidgetsBinding.instance.addObserver(this);
    if (widget.controller == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _notifyBeforeNavigation(),
      );
    }
  }

  // AppLockGate temporarily replaces the Navigator in MaterialApp.builder.
  // WidgetsApp ignores navigation notifications while detached.
  void _notifyBeforeNavigation() {
    if (mounted && isAndroidPlatform && widget.controller == null) {
      NavigationNotification(canHandlePop: true).dispatch(context);
    }
  }

  @override
  void didUpdateWidget(AndroidBackGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.onResetExit = null;
      _reset();
      widget.controller?.onResetExit = _reset;
    }
  }

  @override
  Future<bool> didPopRoute() async {
    if (!isAndroidPlatform || widget.controller != null || !mounted) {
      return false;
    }
    _confirmExit();
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _reset();
    if (state == AppLifecycleState.resumed) _notifyBeforeNavigation();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller?.onResetExit = null;
    _timer?.cancel();
    super.dispose();
  }

  void _reset() {
    if (_prompt == null) return;
    _firstBack = null;
    _prompt = null;
    _timer?.cancel();
    // Navigation and startup changes can occur during build.
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _onBack(bool didPop, Object? result) {
    if (didPop) return;
    final route = ModalRoute.of(context);
    final coordinator = widget.controller!;
    if (route == null ||
        !route.isCurrent ||
        !route.isFirst ||
        coordinator.isLeaving ||
        (route.secondaryAnimation?.isDismissed == false)) {
      _reset();
      AppLog.i('navigation', 'back ignored during route transition');
      return;
    }
    if (coordinator.shouldYield()) {
      _reset();
      AppLog.i('navigation', 'back handled by active tab');
      return;
    }
    _confirmExit();
  }

  void _confirmExit() {
    // Ignore repeated events until the first frame containing the prompt.
    if (_prompt != null && _firstBack == null) return;
    final now = widget.now ?? DateTime.now;
    final elapsed = _firstBack == null ? null : now().difference(_firstBack!);
    if (elapsed != null && !elapsed.isNegative && elapsed < _window) {
      _reset();
      AppLog.i(
        'navigation',
        'exit double_back elapsedMs=${elapsed.inMilliseconds}',
      );
      (widget.onExitApp ?? SystemNavigator.pop)();
      return;
    }

    AppLog.i('navigation', 'back root confirmation');
    _timer?.cancel();
    final prompt = Object();
    setState(() {
      _prompt = prompt;
      _firstBack = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _prompt != prompt) return;
      _firstBack = now();
      _timer = Timer(_window, _reset);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!isAndroidPlatform) return widget.child;
    final content = Stack(
      fit: StackFit.expand,
      children: [widget.child, if (_prompt != null) const _ExitPrompt()],
    );
    final controller = widget.controller;
    if (controller == null) return content;
    return RootBackCoordinator(
      controller: controller,
      child: PopScope<Object?>(
        canPop: false,
        onPopInvokedWithResult: _onBack,
        child: content,
      ),
    );
  }
}

/// Independent of the ScaffoldMessenger queue and the Navigator's route stack.
class _ExitPrompt extends StatelessWidget {
  const _ExitPrompt();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: SafeArea(
        child: Align(
          alignment: const Alignment(0, 0.55),
          child: Semantics(
            liveRegion: true,
            child: Material(
              color: colors.inverseSurface,
              borderRadius: BorderRadius.circular(20),
              elevation: 4,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                child: Text(
                  '再按一次退出应用',
                  style: TextStyle(color: colors.onInverseSurface),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
