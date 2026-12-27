import 'dart:async';

import 'package:flutter/services.dart';

import 'android_update_release.dart';

typedef AndroidInstallation = ({String version, int code, bool official});

typedef AndroidReturnedInstall = ({AndroidApk apk, String path, bool preview});

abstract final class AndroidUpdatePlatform {
  static const _channel = MethodChannel('fqapp/android_update');

  static Future<AndroidInstallation>? _identity;

  // Package identity cannot change without restarting the process. Concurrent
  // checks share one native call; permission is queried separately on install.
  static Future<AndroidInstallation> identity() =>
      _identity ??= _readIdentity();

  static Future<AndroidInstallation> _readIdentity() async {
    try {
      final info = await _channel
          .invokeMapMethod<String, dynamic>('identity')
          .timeout(const Duration(seconds: 10));
      if (info == null) throw PlatformException(code: 'NO_IDENTITY');
      return (
        version: info['version'] as String? ?? '',
        code: info['code'] as int? ?? 0,
        official: info['official'] == true,
      );
    } catch (_) {
      _identity = null;
      rethrow;
    }
  }

  static int _nextId = DateTime.now().microsecondsSinceEpoch;
  static Future<int?> availableBytes() async {
    try {
      return await _channel
          .invokeMethod<int>('availableBytes')
          .timeout(const Duration(seconds: 2));
    } on Exception {
      // The check is advisory. Actual write errors are handled by the worker.
      return null;
    }
  }

  static int newOperationId() => ++_nextId;

  static Future<void> cancelInstall(int operationId) async {
    try {
      await _channel.invokeMethod<void>('cancelInstall', {
        'operationId': operationId,
      });
    } on Exception {
      // Engine detached. The native deadline still prevents a late launch.
    }
  }

  /// Only populated when Android recreated the activity while granting access.
  /// The native side consumes this once. The returned APK is reverified by install.
  static Future<AndroidReturnedInstall?> takeReturnedInstall() async {
    try {
      final saved = await _channel
          .invokeMapMethod<String, dynamic>('takeReturnedInstall')
          .timeout(const Duration(seconds: 2));
      if (saved == null) return null;
      final version = saved['version'];
      final digest = saved['sha256'];
      final abi = saved['abi'];
      final preview = saved['preview'];
      final path = saved['path'];
      final bytes = saved['bytes'];
      final code = saved['code'];
      if (version is! String ||
          !androidVersionPattern.hasMatch(version) ||
          digest is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
          abi is! String ||
          !{'arm64-v8a', 'armeabi-v7a'}.contains(abi) ||
          preview is! bool ||
          path is! String ||
          !path.endsWith('/$digest.apk') ||
          bytes is! int ||
          bytes <= 0 ||
          bytes > 512 * 1024 * 1024 ||
          code is! int ||
          code <= 0 ||
          code > 2100000000) {
        return null;
      }
      final tag = preview ? 'preview' : 'v$version';
      return (
        path: path,
        preview: preview,
        apk: AndroidApk(
          direct: '$androidReleases/download/$tag/app-$abi-release.apk',
          digest: digest,
          bytes: bytes,
          version: version,
          code: code,
          abi: abi,
        ),
      );
    } on Exception {
      return null;
    }
  }

  // Time spent by the user in Settings is separate from APK verification.
  static Future<bool> requestInstallPermission(int operationId) async =>
      await _channel.invokeMethod<bool>('requestInstallPermission', {
        'operationId': operationId,
      }) ??
      false;

  /// Returns false if the verified file still requires installer permission.
  static Future<bool> install(
    String path,
    String version,
    int code,
    String abi, {
    required int operationId,
    required String sha256,
    required int bytes,
    bool preview = false,
  }) async {
    try {
      return await _channel
              .invokeMethod<bool>('install', {
                'operationId': operationId,
                'path': path,
                'version': version,
                'code': code,
                'abi': abi,
                'sha256': sha256,
                'bytes': bytes,
                'preview': preview,
              })
              // Native allows 120s for hashing plus 15s for platform work.
              .timeout(const Duration(seconds: 136)) ??
          false;
    } on TimeoutException {
      unawaited(cancelInstall(operationId));
      rethrow;
    }
  }
}
