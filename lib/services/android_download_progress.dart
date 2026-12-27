import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'android_update_platform.dart';

/// A single visible transfer. Notifications are best effort. A system denial
/// never changes the selected route or permits a background installation.
class AndroidDownloadProgress {
  AndroidDownloadProgress({bool? enabled})
    : enabled = enabled ?? Platform.isAndroid;
  final bool enabled;
  static const _channel = MethodChannel('fqapp/update_progress');
  final _id = AndroidUpdatePlatform.newOperationId();
  final _clock = Stopwatch();
  bool _started = false;

  Future<bool> _call(String method, [int? percent]) async {
    if (!enabled) return false;
    try {
      return await _channel
              .invokeMethod<bool>(method, {'id': _id, 'percent': ?percent})
              .timeout(const Duration(seconds: 2)) ??
          false;
    } on Exception {
      return method == 'metered';
    }
  }

  Future<bool> metered() => _call('metered');
  Future<void> start() async {
    if (!enabled) return;
    _started = true;
    await _call('start');
  }

  void report(double fraction) {
    if (!_started ||
        (_clock.isRunning &&
            _clock.elapsedMilliseconds < 500 &&
            fraction < 1)) {
      return;
    }
    _clock
      ..reset()
      ..start();
    unawaited(_call('progress', (fraction * 100).floor()));
  }

  void end() {
    if (_started) unawaited(_call('end'));
    _started = false;
  }
}
