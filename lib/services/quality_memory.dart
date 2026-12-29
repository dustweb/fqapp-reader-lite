import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'episode_source_cache.dart';

enum DramaPlaybackQuality {
  automatic('自动'),
  highest('始终最高'),
  p1080('1080P', 1080),
  p720('720P', 720),
  p540('540P', 540),
  p480('480P', 480),
  p360('360P', 360);

  const DramaPlaybackQuality(this.label, [this.height]);

  final String label;
  final int? height;
}

typedef DramaQualityChoice = ({
  DramaPlaybackQuality preference,
  String? name,
  int? height,
});

/// 默认画质保存在本机，单部剧的手动选择只在本次运行有效。
/// 跨集只传档名和短边，始终从新一集取地址和对应的密钥。
class QualityMemory {
  static const _key = 'drama_playback_quality';
  static final _preference = ValueNotifier(DramaPlaybackQuality.automatic);
  static ValueListenable<DramaPlaybackQuality> get preference => _preference;
  static final _manual = <String, ({String name, int? height})>{};
  static Future<void>? _pending;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.get(_key);
    _apply(
      DramaPlaybackQuality.values.where((q) => q.name == stored).firstOrNull ??
          DramaPlaybackQuality.automatic,
    );
  }

  static void _apply(DramaPlaybackQuality value) {
    if (_preference.value == value) return;
    _manual.clear();
    _preference.value = value;
  }

  static Future<void> setPreference(DramaPlaybackQuality value) {
    final write = (_pending ?? Future<void>.value()).then((_) async {
      if (_preference.value == value) return;
      final prefs = await SharedPreferences.getInstance();
      try {
        if (!await prefs.setString(_key, value.name)) {
          throw StateError('默认播放清晰度保存失败');
        }
      } catch (_) {
        // SharedPreferences 在平台写入完成前就已更新内存缓存。
        await prefs.reload();
        rethrow;
      }
      _apply(value);
    });
    // 失败返回给发起保存的控件，后续操作仍按点击顺序执行。
    _pending = write.catchError((Object _) {});
    return write;
  }

  static String? nameFor(String seriesKey) => _manual[seriesKey]?.name;

  static void remember(String seriesKey, String name, {int? qualityHeight}) {
    _manual[seriesKey] = (
      name: name,
      height: qualityHeight != null && qualityHeight > 0
          ? qualityHeight
          : legacyDramaQualityHeight(rawHeight: 0, variantName: name),
    );
  }

  static DramaQualityChoice choiceFor(String seriesKey) {
    final manual = _manual[seriesKey];
    return (
      preference: preference.value,
      name: manual?.name,
      height: manual?.height,
    );
  }

  static EpisodeVariant? select(
    String seriesKey,
    EpisodeSource source, {
    bool applyDefault = true,
  }) {
    final variants = source.variants;
    if (variants.isEmpty) return null;
    final choice = choiceFor(seriesKey);
    if (choice.name != null) {
      final exact = variants.where((v) => v.name == choice.name).firstOrNull;
      if (exact != null) return exact;
    }
    if (!applyDefault) return null;
    final target = choice.height ?? choice.preference.height;
    if (target == null && choice.preference == DramaPlaybackQuality.automatic) {
      return null;
    }
    return pickDramaVariant(variants, maxHeight: target, inferLegacy: true) ??
        (target == null ? variants.first : null);
  }

  @visibleForTesting
  static void clearForTesting() {
    _pending = null;
    _manual.clear();
    _preference.value = DramaPlaybackQuality.automatic;
  }
}
