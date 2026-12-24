import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/audio_extra.dart';
import 'audio_download_store.dart';
import 'desktop_platform.dart';
import 'platform_channel.dart';

class RecognizedTranscript extends SubtitleTrack {
  const RecognizedTranscript(super.cues);

  /// 识别器逐词计时。静音间隔、长句或长时间跨度会开始新的一行。
  static SubtitleTrack parse(String? data) {
    if (data == null) return SubtitleTrack.empty;
    final words = jsonDecode(data);
    if (words is! List) return SubtitleTrack.empty;
    final cues = <SubtitleCue>[];
    var line = '', start = 0, last = -1;
    void flush() {
      if (line.isNotEmpty) cues.add(SubtitleCue(startMs: start, text: line));
      line = '';
    }

    for (final raw in words) {
      if (raw case [final int ms, final String value]) {
        final word = value.trim();
        if (ms < 0 || ms < last || word.isEmpty) continue;
        if (ms - last > 950 ||
            ms - start >= 5500 ||
            line.length + word.length > 24) {
          flush();
        }
        if (line.isEmpty) start = ms;
        line += word;
        last = ms;
      }
    }
    flush();
    return cues.isEmpty
        ? SubtitleTrack.empty
        : RecognizedTranscript(List.unmodifiable(cues));
  }
}

class OfflineTranscript {
  // Match the packaged native library, including 32-bit apps on 64-bit devices.
  static bool isSupported({Abi? abi}) =>
      isAndroidPlatform && (abi ?? Abi.current()) != Abi.androidArm;

  static const _channel = AppMethodChannel('fqapp/offline_transcript');
  static const _autoKey = 'audio_auto_transcript_v1';
  static int _serial = 0;
  String? _job;
  String? _automaticJob;

  void cancelAutomatic() {
    if (_job != null && _job == _automaticJob) cancel();
  }

  bool get busy => _job != null;
  final status = ValueNotifier<String>('');
  final installed = ValueNotifier(false);
  final automatic = ValueNotifier(false);

  Future<void> refresh() async {
    try {
      installed.value = await _channel.invokeMethod<bool>('installed') ?? false;
      automatic.value =
          (await SharedPreferences.getInstance()).getBool(_autoKey) ?? false;
    } catch (_) {
      installed.value = false;
    }
  }

  Future<void> setAutomatic(bool enabled) async {
    try {
      if (!await (await SharedPreferences.getInstance()).setBool(
        _autoKey,
        enabled,
      )) {
        throw StateError('未保存');
      }
      automatic.value = enabled;
      if (!enabled) cancelAutomatic();
    } catch (_) {
      status.value = '自动识别设置保存失败';
    }
  }

  Future<void> install() async {
    if (busy) return;
    final id = _job = '${++_serial}';
    status.value = '正在下载并安装中文模型…';
    try {
      await _channel.invokeMethod<void>('install', {'id': id});
      if (_job != id) return;
      installed.value = true;
      _job = null;
      status.value = '中文模型已安装';
    } catch (_) {
      if (_job != id) return;
      _job = null;
      status.value = '模型安装失败，请检查网络与存储空间';
    }
  }

  void cancel() {
    final id = _job;
    if (id == null) return;
    _job = null;
    status.value = '已停止';
    unawaited(
      _channel
          .invokeMethod<void>('cancel', {'id': id})
          .catchError((Object _) {}),
    );
  }

  Future<SubtitleTrack> read(
    CachedAudioChapter chapter, {
    required bool cached,
    bool automatic = false,
  }) async {
    if (chapter.keyHex.isNotEmpty || chapter.filePath.isEmpty || busy) {
      return SubtitleTrack.empty;
    }
    final id = '${++_serial}';
    if (!cached) {
      _job = id;
      _automaticJob = automatic ? id : null;
      status.value = '正在本机识别，请保持应用在前台…';
    }
    try {
      final data = await _channel.invokeMethod<String>(
        cached ? 'cached' : 'recognize',
        {
          'id': id,
          'path': chapter.filePath,
          'bytes': chapter.bytes,
          'stamp': jsonEncode([
            chapter.bookId,
            chapter.itemId,
            chapter.toneId,
            chapter.cachedAt,
          ]),
        },
      );
      if (!cached && _job != id) return SubtitleTrack.empty;
      final track = RecognizedTranscript.parse(data);
      if (!cached) {
        _job = null;
        status.value = track.isEmpty
            ? '没有识别到语音'
            : '已生成 ${track.cues.length} 行字幕';
      }
      return track;
    } catch (_) {
      if (!cached && _job == id) {
        _job = null;
        status.value = '无法识别，请检查模型和已下载的音频文件';
      }
      return SubtitleTrack.empty;
    }
  }
}
