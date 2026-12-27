import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../app_build_info.dart';
import '../desktop_platform.dart';
import '../player_preferences.dart';

/// Collected on explicit combined export only. Never serialize an entire
/// native device, media_kit state, platform version string or thrown error.
abstract final class WindowsLogEnvironment {
  static const _unknown = '未获取';

  static Future<String> collect({
    Future<List<String>> Function()? readAdapters,
    Map<String, String?> Function()? readVideo,
    String? osVersion,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    Map<String, String?> video = const {};
    try {
      video = (readVideo ?? DesktopPlatform.instance.windowsVideoDiagnostics)();
    } catch (_) {
      // A disposed player must not prevent exporting the logs.
    }
    final models = <String>{};
    try {
      final adapters = await (readAdapters ?? _readAdapters)().timeout(timeout);
      for (final name in adapters) {
        final model = name.trim();
        if (_model.hasMatch(model)) models.add(model);
        if (models.length == 4) break;
      }
    } catch (_) {
      // The display driver may be unavailable, particularly after a crash.
    }
    final version =
        osVersion ??
        (Platform.isWindows ? Platform.operatingSystemVersion : '');
    // Windows 11 still reports NT 10.0. Preserve the marketed version
    // separately when Dart supplies it, without exporting the whole string.
    final release = _release.firstMatch(version)?[1];
    final build = _build.firstMatch(version)?[1];
    final number = _version.firstMatch(version)?[0];
    final system = [
      'Windows',
      ?release,
      if (number != null) 'NT $number',
      if (build != null) 'Build $build',
      if (release == null && number == null && build == null) _unknown,
    ].join(' ');
    final decoder = video['hwdec'];
    final hwdec = video.isEmpty
        ? 'auto（默认值，无活动视频数据）'
        : _decoders.contains(decoder)
        ? decoder
        : _unknown;
    String pixel(String key) {
      final value = video[key];
      return value != null && _pixelFormat.hasMatch(value) ? value : _unknown;
    }

    return [
      '应用版本：${AppBuildInfo.label}',
      '系统：$system',
      '显卡型号：${models.isEmpty ? _unknown : models.join('、')}',
      '应用解码偏好：${DecoderPreferenceCache.current.label}',
      // Windows uses media_kit's default, independent of Android preferences.
      '播放器：libmpv，hwdec=$hwdec',
      if (video.isNotEmpty)
        '视频输出：pixelformat=${pixel('pixelformat')}，hw-pixelformat=${pixel('hw-pixelformat')}',
    ].join('\n');
  }

  static final _release = RegExp(
    r'\bWindows (10|11)(?![.\d])',
    caseSensitive: false,
  );
  static final _version = RegExp(r'\b\d{1,2}\.\d{1,2}(?:\.\d{4,6})?\b');
  static final _build = RegExp(r'\bBuild (\d{4,6})\b', caseSensitive: false);
  static final _model = RegExp(
    r'^(?:NVIDIA|AMD|Intel|Radeon|Microsoft|Qualcomm|ARM|VMware|Parallels)\b[ A-Za-z0-9().+_-]{1,80}$',
    caseSensitive: false,
  );
  static const _decoders = {
    'auto',
    'auto-safe',
    'no',
    'd3d11va',
    'dxva2',
    'nvdec',
  };
  static final _pixelFormat = RegExp(
    r'^(?:d3d11(?:va_vld)?|dxva2_vld|cuda|vulkan|nv12|p0(?:10|16)(?:le)?|yuv(?:420|422|444)p(?:10le|12le)?|bgra|rgba)$',
  );
}

Future<List<String>> _readAdapters() async =>
    Platform.isWindows ? Isolate.run(_displayModels) : const <String>[];

// DISPLAY_DEVICEW. A null lpDevice enumerates adapters, not monitors. Read
// DeviceString (driver model) only, never DeviceName, DeviceID or DeviceKey.
final class _DisplayDevice extends Struct {
  @Uint32()
  external int size;
  @Array(32)
  external Array<Uint16> name;
  @Array(128)
  external Array<Uint16> model;
  @Uint32()
  external int flags;
  @Array(128)
  external Array<Uint16> id;
  @Array(128)
  external Array<Uint16> key;
}

List<String> _displayModels() {
  final enumerate = DynamicLibrary.open('user32.dll')
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32, Pointer<_DisplayDevice>, Uint32),
        int Function(Pointer<Utf16>, int, Pointer<_DisplayDevice>, int)
      >('EnumDisplayDevicesW');
  final device = calloc<_DisplayDevice>();
  try {
    final result = <String>[];
    for (var i = 0; i < 32; i++) {
      device.ref.size = sizeOf<_DisplayDevice>();
      if (enumerate(nullptr, i, device, 0) == 0) break;
      final model = device.ref.model;
      result.add(
        String.fromCharCodes([
          for (var j = 0; j < 128 && model[j] != 0; j++) model[j],
        ]),
      );
    }
    return result;
  } finally {
    calloc.free(device);
  }
}
