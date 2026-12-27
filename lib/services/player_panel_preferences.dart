import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/video_fit.dart';
import 'desktop_platform.dart' show isMediaDesktop;

/// 短剧播放器的全局偏好。
///
/// - 画幅保存用户选择，横屏或小窗的临时适配不会改写它。
/// - **默认静音**：官方**不落盘**，只有 `tm3.b` 的静态字段
///   （`tm3/b.java:17-21`：`b/c/d/e/f` 均无初始化器，JVM 缺省全 false；
///   `m()` 开静音、`a()` 关静音、`g()` 启动时设置检查），
///   跨进程靠本地广播 `action_on_default_mute_play_status_changed` + extra
///   `key_default_mute_play`（`jq3/d0.java:390` 读 extra 缺省 false）。
///   **出厂 = 有声**；此前注释「e = true」是误读，已更正。
///
/// 弹幕开关的落盘在 `DanmakuPreference`（另一个文件，另一套键）。
class PlayerPanelPreferences {
  const PlayerPanelPreferences._();

  static const videoFitKey = 'short_series_video_fit';
  static final videoFit = ValueNotifier(VideoFit.adaptive);

  /// 首帧前从启动时已打开的偏好读取。只有显式设置过旧开关才沿用旧值。
  static void loadVideoFit(SharedPreferences preferences) {
    final saved = preferences.get(videoFitKey);
    videoFit.value = VideoFit.values.firstWhere(
      (fit) => fit.storageName == saved,
      orElse: () => switch (preferences.get('is_fill_screen')) {
        true => VideoFit.fillFrame,
        false => VideoFit.contain,
        _ => VideoFit.adaptive,
      },
    );
  }

  static Future<bool> saveVideoFit(VideoFit fit) async {
    videoFit.value = fit;
    try {
      final preferences = await SharedPreferences.getInstance();
      return await preferences.setString(videoFitKey, fit.storageName);
    } catch (_) {
      // 本次会话继续用选中的画幅，由调用方提示未保存。
      return false;
    }
  }

  /// 默认静音的官方初始值：`tm3/b.java` 的 `e` 静态缺省 **false（有声）**。
  ///
  /// 官方**不落盘**，所以这里也只在进程内保存，重启回到 false——
  /// 这不是偷懒，是与官方一致的行为（官方全屏进页音量取 `e()`，
  /// `fullscreen/a.java` 持有者经广播同步）。
  static final _defaultMute = ValueNotifier(false);

  static ValueListenable<bool> get defaultMuteListenable => _defaultMute;
  static bool get defaultMute => _defaultMute.value;

  static void setDefaultMute(bool enabled) => _defaultMute.value = enabled;

  /// 播放器自己的音量档位（0..1），与静音分开记。
  ///
  /// 桌面端初始档位为 100%，首次静音再恢复也应保持这一档。
  /// mpv 的 50% 会衰减约 18 dB，不能把它当作用户的选择写回。
  static const volumeLevelKey = 'player_volume_level';

  /// 移动端从未选过档位时，解除静音落到的音量。
  static const firstUnmuteLevel = .5;

  /// 低于它的档位仅用于本次会话，避免把拖到 0 途中经过的极小值存到下次启动。
  static const _minRememberedLevel = .05;

  static double _volumeLevel = 1;
  static bool _levelChosen = false;

  // 旧桌面版首次解除静音自动保存的 50% 与用户选择无法区分，只提示，不自动调高。
  static const _halfLevelReviewedKey = 'player_desktop_half_level_reviewed';
  static bool _legacyHalfLevel = false;

  static bool get needsVolumeHint => _legacyHalfLevel && playbackVolume == .5;

  /// 同一帧可能有多个播放控件，只有当前有声的第一个能显示提示。
  static bool claimVolumeHint() {
    if (!needsVolumeHint) return false;
    _legacyHalfLevel = false;
    unawaited(_markReviewed());
    return true;
  }

  static Future<void> _markReviewed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_halfLevelReviewedKey, true);
    } catch (_) {
      // 写入失败时本次会话也不会重复提示。
    }
  }

  static Timer? _saveVolumeTimer;

  // 控件重建、换集和解除静音都必须保留用户在本次会话选中的极低音量。
  static double? _quietLevel;
  static double get sessionVolumeLevel => _quietLevel ?? _volumeLevel;

  /// 可持久化的非静音档位。
  static double get volumeLevel => _volumeLevel;

  /// 新播放器或换集时应下发的音量：静音为 0，否则是记住的档位。
  static double get playbackVolume => defaultMute ? 0 : sessionVolumeLevel;

  /// 启动时读入内存：起播路径直接读 [sessionVolumeLevel]，不在那里 await 读盘。
  static Future<void> loadVolumeLevel() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = preferences.getDouble(volumeLevelKey);
      if (_levelChosen || _quietLevel != null) return;
      if (saved != null && saved.isFinite && saved >= _minRememberedLevel) {
        _volumeLevel = saved.clamp(_minRememberedLevel, 1.0).toDouble();
        _levelChosen = true;
        _legacyHalfLevel =
            isMediaDesktop &&
            saved == .5 &&
            preferences.get(_halfLevelReviewedKey) != true;
      }
    } catch (_) {
      // 读不到就保持 1.0：音量只是表现层，不能拖住启动。
    }
  }

  /// 用户在音量条/快捷键上选了 [value]：0 表示静音（保留原档位，方便恢复），
  /// 其余值解除静音并记成新档位。拖动时会连续调用，落盘做了合并。
  static void selectVolume(double value) {
    final level = value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0.0;
    if (level == 0) {
      setDefaultMute(true);
      return;
    }
    // 解除静音会同步通知其他播放页，先更新它们将读取的档位。
    if (level != .5) _legacyHalfLevel = false;
    _quietLevel = level < _minRememberedLevel ? level : null;
    if (_quietLevel == null) _remember(level);
    setDefaultMute(false);
  }

  /// 解除静音（喇叭图标、静音药丸、关闭「默认静音」）时应恢复的音量。
  ///
  /// 桌面沿用静音前的非零档位。移动端保留首次解除静音的保护档。
  static double takeUnmuteLevel() {
    if (isMediaDesktop || _quietLevel != null) return sessionVolumeLevel;
    if (!_levelChosen) _remember(firstUnmuteLevel);
    return _volumeLevel;
  }

  static void _remember(double level) {
    _volumeLevel = level;
    _levelChosen = true;
    _saveVolumeTimer?.cancel();
    _saveVolumeTimer = Timer(const Duration(milliseconds: 400), () async {
      _saveVolumeTimer = null;
      try {
        final preferences = await SharedPreferences.getInstance();
        // 新版本主动调到 50% 的用户，下次启动无需再提示。
        if (isMediaDesktop &&
            level == .5 &&
            !_legacyHalfLevel &&
            preferences.get(_halfLevelReviewedKey) != true) {
          await preferences.setBool(_halfLevelReviewedKey, true);
        }
        await preferences.setDouble(volumeLevelKey, _volumeLevel);
      } catch (_) {
        // 落盘失败只影响下次启动，本次会话内存值照常生效。
      }
    });
  }

  @visibleForTesting
  static void resetVolumeForTesting() {
    _saveVolumeTimer?.cancel();
    _saveVolumeTimer = null;
    _quietLevel = null;
    _volumeLevel = 1;
    _levelChosen = false;
    _legacyHalfLevel = false;
  }
}
