import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum Score {
  off('关闭'),
  dawn('晨光'),
  night('静夜'),
  mist('迷雾');

  const Score(this.label);
  final String label;
}

enum Ambience {
  off('关闭'),
  rain('细雨'),
  surf('海浪'),
  grove('林鸟');

  const Ambience(this.label);
  final String label;
}

/// Only built-in identifiers cross the native boundary, including AI selections.
class NarrationMix {
  const NarrationMix({
    this.score = Score.off,
    this.effect = Ambience.off,
    this.musicVolume = .22,
    this.effectVolume = .16,
  });
  final Score score;
  final Ambience effect;
  final double musicVolume, effectVolume;
  bool get enabled => score != Score.off || effect != Ambience.off;

  NarrationMix copyWith({
    Score? score,
    Ambience? effect,
    double? musicVolume,
    double? effectVolume,
  }) => NarrationMix(
    score: score ?? this.score,
    effect: effect ?? this.effect,
    musicVolume: musicVolume ?? this.musicVolume,
    effectVolume: effectVolume ?? this.effectVolume,
  );

  Map<String, Object> levels(double gain) => {
    'score': score.name,
    'effect': effect.name,
    'musicVolume': musicVolume * gain,
    'effectVolume': effectVolume * gain,
  };

  NarrationMix match(String raw) {
    final obj = jsonDecode(
      raw
          .trim()
          .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
          .replaceFirst(RegExp(r'\s*```$'), ''),
    );
    if (obj is! Map) throw const FormatException();
    final music = Score.values.where((s) => s.name == obj['score']).firstOrNull;
    final sound = Ambience.values
        .where((s) => s.name == obj['effect'])
        .firstOrNull;
    if (music == null || sound == null) throw const FormatException();
    return copyWith(score: music, effect: sound);
  }

  static String excerpt(String text, int end) {
    final prefix = text.substring(0, end.clamp(0, text.length));
    final from = (prefix.length - 320).clamp(0, prefix.length);
    final skip = from > 0 && (prefix.codeUnitAt(from) & 0xfc00) == 0xdc00;
    return prefix.substring(from + (skip ? 1 : 0)).trim();
  }

  static Future<NarrationMix> load(String book) async {
    const defaults = NarrationMix();
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('narration_mix_v1_$book');
      if (raw == null) return defaults;
      final data = jsonDecode(raw) as Map;
      double gain(String key, double fallback) {
        final n = data[key];
        return n is num && n.isFinite ? n.clamp(0, .6).toDouble() : fallback;
      }

      return defaults
          .match(raw)
          .copyWith(
            musicVolume: gain('musicVolume', defaults.musicVolume),
            effectVolume: gain('effectVolume', defaults.effectVolume),
          );
    } catch (_) {
      return defaults;
    }
  }

  Future<bool> save(String book) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.setString('narration_mix_v1_$book', jsonEncode(levels(1)));
  }
}
