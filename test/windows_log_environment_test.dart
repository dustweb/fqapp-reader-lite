import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_build_info.dart';
import 'package:fqapp/services/logging/windows_log_environment.dart';
import 'package:fqapp/services/player_preferences.dart';

void main() {
  test(
    'exports adapter models and cached decoder data separately from preferences',
    () async {
      final previous = DecoderPreferenceCache.current;
      addTearDown(() => DecoderPreferenceCache.current = previous);
      DecoderPreferenceCache.current = VideoDecoderPreference.software;
      final text = await WindowsLogEnvironment.collect(
        osVersion: 'Windows 11 Pro 10.0 (Build 22631) private-host',
        readAdapters: () async => [
          'Intel(R) Iris(R) Xe Graphics',
          'NVIDIA GeForce RTX 4060',
          'NVIDIA GeForce RTX 4060',
        ],
        readVideo: () => {
          'hwdec': 'auto',
          'pixelformat': 'd3d11',
          'hw-pixelformat': 'nv12',
          'title': 'private-title',
        },
      );
      expect(text, contains(AppBuildInfo.label));
      expect(text, contains('Windows 11 NT 10.0 Build 22631'));
      expect(
        text,
        contains('显卡型号：Intel(R) Iris(R) Xe Graphics、NVIDIA GeForce RTX 4060\n'),
      );
      expect(text, contains('应用解码偏好：软解'));
      expect(text, contains('hwdec=auto'));
      expect(text, contains('pixelformat=d3d11，hw-pixelformat=nv12'));
      expect(text, isNot(contains('private')));
    },
  );

  test('does not expose arbitrary display, OS or media metadata', () async {
    final text = await WindowsLogEnvironment.collect(
      osVersion: 'Windows private-username',
      readAdapters: () async => [
        r'\\.\DISPLAY1',
        r'PCI\VEN_1234&DEV_1234',
        'private-name',
        'NVIDIA\nprivate-line',
        r'AMD C:\Users\private-user',
        'Intel http://private-host/',
      ],
      readVideo: () => {
        'hwdec': 'auto\nprivate-value',
        'pixelformat': 'private-name',
        'hw-pixelformat': 'nv12?token=private-token',
      },
    );
    expect(text, contains('显卡型号：未获取'));
    expect(text, contains('hwdec=未获取'));
    expect(text, isNot(contains('private')));
  });

  test(
    'unavailable or stalled driver and disposed video do not block export',
    () async {
      for (final read in [
        () async => throw StateError('private path'),
        () => Completer<List<String>>().future,
      ]) {
        final text = await WindowsLogEnvironment.collect(
          osVersion: '10.0.19045',
          readAdapters: read,
          readVideo: () => throw StateError('private player'),
          timeout: Duration.zero,
        );
        expect(text, contains('Windows NT 10.0.19045'));
        expect(text, contains('显卡型号：未获取'));
        expect(text, contains('默认值'));
        expect(text, isNot(contains('private')));
        expect(text, isNot(contains('视频输出')));
      }
    },
  );

  test('native adapter probe falls back safely without active video', () async {
    final text = await WindowsLogEnvironment.collect();
    expect(text, contains('应用版本'));
    expect(text, contains('显卡型号'));
    if (!Platform.isWindows) expect(text, contains('显卡型号：未获取'));
  });
}
