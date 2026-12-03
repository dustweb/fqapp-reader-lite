import 'dart:async';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'app_log.dart';
import 'desktop_platform.dart';
import 'platform_channel.dart';

bool get isLinuxDesktop =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

/// Linux media uses the shared desktop player; other channels remain explicit.
class LinuxPlatform with WindowListener {
  static final _instance = LinuxPlatform();
  static Future<void> Function()? beforeClose;
  static Future<void>? localDataInitialization;

  /// How long an accepted exit request is trusted before a later close attempt
  /// retries it. A request the engine reports as accepted must not be able to
  /// leave the window permanently unclosable when the process keeps running.
  @visibleForTesting
  static Duration exitRetryDelay = const Duration(seconds: 2);

  bool _closing = false;
  bool _cleanedUp = false;
  DateTime? _exitRequestedAt;
  StreamSubscription<dynamic>? _sessionEvents;

  static Future<void> install() async {
    await windowManager.ensureInitialized();
    windowManager.addListener(_instance);
    await windowManager.setPreventClose(true);
    PlatformChannels.events = (name) {
      if (name == 'fqapp/native_player/events' ||
          name == 'fqapp/reader/events') {
        return DesktopPlatform.instance.events(name);
      }
      if (name == 'fqapp/system_tts_events' ||
          name == 'fqapp/desktop_session_events') {
        return EventChannel(name).receiveBroadcastStream();
      }
      return const Stream.empty();
    };
    const MethodChannel('fqapp/native_player').setMethodCallHandler(
      (call) => PlatformChannels.notify(
        'fqapp/native_player',
        call.method,
        call.arguments,
      ),
    );
    await _instance._sessionEvents?.cancel();
    _instance._sessionEvents =
        const EventChannel(
          'fqapp/desktop_session_events',
        ).receiveBroadcastStream().listen(
          DesktopSystemSession.instance.accept,
          onError: (Object error) =>
              AppLog.w('session', 'Linux session unavailable: $error'),
        );
    try {
      final caps = await const MethodChannel(
        'fqapp/desktop_session',
      ).invokeMapMethod<String, dynamic>('capabilities');
      if (caps?['locked'] is bool) {
        DesktopSystemSession.instance.accept({
          'type': 'locked',
          'value': caps!['locked'],
        });
      }
      AppLog.w('session', 'Lock reliability unverified; subscriptions: $caps');
    } on PlatformException catch (error) {
      AppLog.w('session', 'Session unavailable: ${error.code}');
    } on MissingPluginException {
      AppLog.w('session', 'Native session bridge missing');
    }
    PlatformChannels.invoke = (channel, method, arguments) async {
      if (channel == 'fqapp/system_tts' ||
          (channel == 'fqapp/native_player' &&
              (method == 'startListenForeground' ||
                  method == 'stopListenForeground'))) {
        return MethodChannel(channel).invokeMethod<dynamic>(method, arguments);
      }
      if (channel == 'fqapp/native_player' || channel == 'fqapp/reader') {
        return DesktopPlatform.instance.invoke(channel, method, arguments);
      }
      if (channel == 'fqapp/library_backup' &&
          (method == 'saveBackup' || method == 'openBackup')) {
        return DesktopPlatform.instance.invoke(channel, method, arguments);
      }
      if (channel == 'fqapp/downloads' && method == 'saveText') {
        return DesktopPlatform.instance.invoke(channel, method, arguments);
      }
      if (channel == 'fqapp/local_books' && method == 'pickBookFile') {
        return DesktopPlatform.instance.pickBook();
      }
      throw PlatformException(
        code: 'unsupported_platform',
        message: 'Linux 实验版暂不支持此平台功能',
      );
    };
  }

  @override
  Future<void> onWindowClose() async {
    _retryStaleExitRequest();
    if (_closing) return;
    _closing = true;

    try {
      try {
        // A stuck bootstrap (for example an unanswered keyring prompt) must not
        // leave the window unclosable.
        await localDataInitialization?.timeout(const Duration(seconds: 5));
      } catch (_) {
        // A failed or stuck bootstrap still permits closing.
      }
      await _cleanUpOnce();
    } finally {
      await _requestExit();
    }
  }

  /// Falls back out of a close that reported success but did not end the
  /// process: cleanup already ran, so the retry only repeats the exit request.
  void _retryStaleExitRequest() {
    if (!_closing) return;
    final requestedAt = _exitRequestedAt;
    if (requestedAt == null) return;
    if (DateTime.now().difference(requestedAt) < exitRetryDelay) return;
    AppLog.w('exit', '上次应用退出请求未生效，重试退出');
    _closing = false;
    _exitRequestedAt = null;
  }

  /// Storage is closed by the last step here, so a retried close must not run
  /// the whole sequence again while the process is still alive.
  Future<void> _cleanUpOnce() async {
    if (_cleanedUp) return;

    Future<void> cleanUp(Future<void> Function() action) async {
      try {
        await action();
      } catch (error, stack) {
        AppLog.w('exit', 'Linux 关窗清理失败', error: error, stack: stack);
      }
    }

    final flushLocalData = beforeClose;
    if (flushLocalData != null) await cleanUp(flushLocalData);
    await cleanUp(DesktopPlatform.instance.disposeMedia);
    await cleanUp(
      () => const MethodChannel(
        'fqapp/system_tts',
      ).invokeMethod<void>('shutdown'),
    );
    await cleanUp(
      () => const MethodChannel(
        'fqapp/native_player',
      ).invokeMethod<void>('stopListenForeground'),
    );
    await cleanUp(
      () => const MethodChannel(
        'fqapp/desktop_session',
      ).invokeMethod<void>('setKeepScreenOn', {'on': false}),
    );
    await cleanUp(() async {
      await _sessionEvents?.cancel();
      _sessionEvents = null;
    });
    await cleanUp(AppLog.instance.flush);
    _cleanedUp = true;
  }

  Future<void> _requestExit() async {
    try {
      // Re-closing the GTK window can abort during Flutter view disposal.
      final response = await ServicesBinding.instance.exitApplication(
        AppExitType.required,
      );
      if (response == AppExitResponse.cancel) {
        throw StateError('Engine did not accept the required exit request');
      }
      _exitRequestedAt = DateTime.now();
    } catch (error, stack) {
      _closing = false;
      _exitRequestedAt = null;
      AppLog.w('exit', 'Linux 应用退出失败', error: error, stack: stack);
    }
  }
}
