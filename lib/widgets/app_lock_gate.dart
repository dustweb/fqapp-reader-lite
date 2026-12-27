import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/app_lock_service.dart';
import '../services/app_style_tokens.dart';
import 'app_motion.dart';
import 'android_back_guard.dart';

// A covered Navigator stays mounted and its top route is still current.
class _CoveredByLock extends InheritedWidget {
  const _CoveredByLock({required super.child});
  @override
  bool updateShouldNotify(_CoveredByLock oldWidget) => false;
}

/// Covers the whole application above the root Navigator so a locked route is
/// not painted into the first frame or a recent-task snapshot.
class AppLockGate extends StatefulWidget {
  const AppLockGate({required this.child, this.service, super.key});

  static bool covers(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CoveredByLock>() != null;

  final Widget child;
  final AppLockService? service;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  late AppLockService _service;
  final _passcode = TextEditingController();
  bool _ready = false;
  bool _locked = true;
  bool _wasAway = false;
  bool _verifying = false;
  int _unlockGeneration = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? AppLockService.instance;
    _service.addListener(_onServiceChanged);
    WidgetsBinding.instance.addObserver(this);
    if (_service.status == AppLockStatus.loading) {
      unawaited(_service.load());
    } else {
      _ready = true;
      _locked = _service.status != AppLockStatus.disabled;
    }
  }

  @override
  void didUpdateWidget(covariant AppLockGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.service ?? AppLockService.instance;
    if (identical(next, _service)) return;
    _service.removeListener(_onServiceChanged);
    _service = next;
    _service.addListener(_onServiceChanged);
    _ready = _service.status != AppLockStatus.loading;
    _locked = _service.status != AppLockStatus.disabled;
    if (!_ready) unawaited(_service.load());
  }

  void _onServiceChanged() {
    if (!mounted) return;
    setState(() {
      final status = _service.status;
      if (!_ready && status != AppLockStatus.loading) {
        _ready = true;
        _locked = status != AppLockStatus.disabled;
      } else if (status == AppLockStatus.unavailable) {
        _locked = true;
      } else if (status == AppLockStatus.disabled) {
        _locked = false;
      } else if (status == AppLockStatus.enabled && _wasAway) {
        // Enabling may finish while the app is already in the background.
        _locked = true;
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` includes brief system interruptions and desktop focus changes.
    // Only a completed visibility/background transition arms the next unlock.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _wasAway = true;
      if (_service.isEnabled || _service.status == AppLockStatus.unavailable) {
        _lock();
      }
    } else if (state == AppLifecycleState.resumed && _wasAway) {
      _wasAway = false;
      if (_service.isEnabled) _lock();
    }
  }

  void _lock() {
    _unlockGeneration++;
    _passcode.clear();
    if (!mounted) return;
    setState(() {
      _locked = true;
      _verifying = false;
      _error = null;
    });
  }

  Future<void> _unlock() async {
    if (_verifying || _service.status != AppLockStatus.enabled) return;
    final generation = ++_unlockGeneration;
    final entered = _passcode.text;
    _passcode.clear();
    setState(() {
      _verifying = true;
      _error = null;
    });
    final valid = await _service.verify(entered);
    if (!mounted || generation != _unlockGeneration) return;
    setState(() {
      _verifying = false;
      if (valid) {
        _locked = false;
        _error = null;
      } else {
        _error = '密码错误，请重试';
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.removeListener(_onServiceChanged);
    _passcode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loading = !_ready || _service.status == AppLockStatus.loading;
    if (loading || _service.status == AppLockStatus.unavailable) {
      final status = _statusSurface(
        context,
        loading ? '正在检查应用锁…' : '安全存储暂时不可用，应用内容已锁定。',
        showRetry: !loading,
      );
      if (ModalRoute.of(context) != null) return status;
      return AndroidBackGuard.beforeNavigation(
        key: ValueKey(_service.status),
        child: status,
      );
    }
    if (!_locked) return widget.child;

    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: true,
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: Focus(
                canRequestFocus: false,
                descendantsAreFocusable: false,
                child: _CoveredByLock(child: widget.child),
              ),
            ),
          ),
        ),
        // The private Navigator's overlay is offstage and is a sibling of
        // the PIN field. Text selection needs its own overlay above the lock.
        Overlay.wrap(child: _lockSurface(context)),
      ],
    );
  }

  // Only the emblem animates. The opaque gate must cover the route from the
  // very first frame, including when returning from the background.
  Widget _surface(
    BuildContext context, {
    Key? key,
    required String title,
    required List<Widget> children,
    bool error = false,
    bool ready = false,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radius = AppStyleTokens.of(context).panelRadius;
    final accent = error ? scheme.error : scheme.primary;
    final plain = !AppMotion.enabled(context);
    return Scaffold(
      key: key,
      backgroundColor: theme.scaffoldBackgroundColor.withAlpha(255),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 344),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: FlowBorder(
                      active: ready && !error,
                      radius: radius,
                      child: AnimatedContainer(
                        duration: plain
                            ? Duration.zero
                            : const Duration(milliseconds: 160),
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(radius),
                          border: Border.all(
                            color: plain
                                ? scheme.outline
                                : accent.withValues(alpha: .18),
                          ),
                          color: plain
                              ? scheme.surface
                              : accent.withValues(alpha: .09),
                        ),
                        child: Icon(
                          error
                              ? Icons.error_outline_rounded
                              : Icons.lock_outline_rounded,
                          size: 30,
                          color: accent,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Semantics(
                    header: true,
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _statusSurface(
    BuildContext context,
    String message, {
    required bool showRetry,
  }) => _surface(
    context,
    title: message,
    error: showRetry,
    children: [
      if (showRetry) ...[
        const SizedBox(height: 12),
        const Text(
          '读取失败时会保持锁定；验证通过后可在设置中安全停用应用锁。',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: () => unawaited(_service.load(retry: true)),
          child: const Text('重试'),
        ),
      ],
    ],
  );

  Widget _lockSurface(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _surface(
      context,
      key: const ValueKey('app-lock-surface'),
      title: '应用已锁定',
      ready: true,
      error: _error != null,
      children: [
        const SizedBox(height: 8),
        Text(
          '请输入 6 位数字密码以继续',
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 28),
        TextField(
          key: const ValueKey('app-lock-pin-input'),
          controller: _passcode,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          textInputAction: TextInputAction.done,
          enableSuggestions: false,
          autocorrect: false,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, letterSpacing: 6),
          decoration: InputDecoration(
            labelText: '应用锁密码',
            errorText: _error,
            errorMaxLines: 3,
            counterText: '',
            filled: true,
            fillColor: scheme.surface,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(
                AppStyleTokens.of(context).panelRadius,
              ),
            ),
          ),
          onSubmitted: (_) => unawaited(_unlock()),
        ),
        const SizedBox(height: 16),
        JellyPress(
          enabled: !_verifying,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: FilledButton(
              key: const ValueKey('app-lock-unlock'),
              onPressed: _verifying ? null : _unlock,
              child: Text(_verifying ? '正在验证…' : '解锁'),
            ),
          ),
        ),
      ],
    );
  }
}
