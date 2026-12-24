import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_channel.dart';
import 'theme_package.dart';

/// Synchronizes the active theme's [ThemeNavigationSpec.launcherIcon] with the
/// native Android (`<activity-alias>`) or iOS (`setAlternateIconName`) app icon.
/// Safely no-ops on desktop platforms or unit tests where the channel is absent.
class ThemeLauncherIconService {
  static const _channel = AppMethodChannel('fqapp/launcher_icon');
  static final _active = ValueNotifier<String?>(null);
  static ValueListenable<String?> get activeIcon => _active;
  static Future<void>? _pending;

  // A slow native read must not overwrite a subsequent icon change.
  static Future<T> _serialize<T>(Future<T> Function() run) async {
    final previous = _pending;
    final gate = Completer<void>();
    _pending = gate.future;
    try {
      if (previous != null) await previous;
      return await run();
    } finally {
      if (identical(_pending, gate.future)) _pending = null;
      gate.complete();
    }
  }

  static Future<bool> isSupported() async {
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String> currentIcon() => _serialize(() async {
    _active.value = await _readNative();
    return _active.value ?? 'default';
  });

  static Future<String?> _readNative() async {
    try {
      final raw = await _channel.invokeMethod<String>('getIcon');
      return raw != null && ThemeNavigationSpec.launcherIcons.contains(raw)
          ? raw
          : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Applies [icon] on supported mobile platforms. Skips redundant native calls
  /// if [icon] was already applied in this process.
  static Future<bool> syncIcon(String icon) => _serialize(() async {
    final normalized = ThemeNavigationSpec.launcherIcons.contains(icon)
        ? icon
        : 'default';
    if (_active.value == normalized) return true;
    try {
      final applied =
          await _channel.invokeMethod<bool>('setIcon', normalized) ?? false;
      if (applied) {
        _active.value = normalized;
        return true;
      }
    } on MissingPluginException {
      _active.value = null;
      return false;
    } on PlatformException {
      // The platform can still report which icon remains active.
    }
    _active.value = await _readNative();
    return false;
  });

  /// Test helper to clear cached state between unit tests.
  static void resetCacheForTest() {
    _active.value = null;
  }
}
