import 'package:shared_preferences/shared_preferences.dart';
import '../models/audio_extra.dart';

class ListeningOptions {
  int rewind = 0;
  bool snap = true;
  int bedtime = 30;
  bool fade = false;
  bool shake = false;
  bool preload = true;
  bool wifiOnly = false;
  bool backupTone = false;

  /// Never keep a second decoder for more than the source freshness window.
  int preloadLeadSeconds(int stalls) => !preload
      ? 0
      : stalls >= 2
      ? 240
      : 120;

  Set<String> alternatives(
    Iterable<String> voices,
    Set<String> failed, {
    required bool automatic,
    required bool fixed,
  }) {
    if (!backupTone || !automatic || fixed) return {};
    return voices
        .where((id) => id.isNotEmpty && id != '0' && !failed.contains(id))
        .toSet();
  }

  Duration chapterRemaining(
    Duration duration,
    Duration position,
    int outroSeconds,
    double rate,
  ) {
    final remaining = duration - Duration(seconds: outroSeconds) - position;
    final speed = rate.isFinite && rate > 0 ? rate : 1.0;
    return remaining.isNegative
        ? Duration.zero
        : Duration(microseconds: (remaining.inMicroseconds / speed).round());
  }

  double fadeFactor(Duration? remaining) => !fade || remaining == null
      ? 1
      : (remaining.inMilliseconds / 30000).clamp(0.02, 1.0);
  String _key(String book, String name) => 'listen_v2_${book}_$name';
  Future<void> load(String book) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      rewind = (prefs.getInt(_key(book, 'rewind')) ?? 0).clamp(0, 60);
      snap = prefs.getBool(_key(book, 'snap')) ?? true;
      bedtime = (prefs.getInt(_key(book, 'bedtime')) ?? 30).clamp(5, 120);
      fade = prefs.getBool(_key(book, 'fade')) ?? false;
      shake = prefs.getBool(_key(book, 'shake')) ?? false;
      preload = prefs.getBool(_key(book, 'preload')) ?? true;
      wifiOnly = prefs.getBool(_key(book, 'wifiOnly')) ?? false;
      backupTone = prefs.getBool(_key(book, 'backupTone')) ?? false;
    } catch (_) {
      /* Unavailable optional preferences never block playback. */
    }
  }

  Future<bool> save(String book) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setInt(_key(book, 'rewind'), rewind) &&
          await prefs.setBool(_key(book, 'snap'), snap) &&
          await prefs.setInt(_key(book, 'bedtime'), bedtime) &&
          await prefs.setBool(_key(book, 'fade'), fade) &&
          await prefs.setBool(_key(book, 'shake'), shake) &&
          await prefs.setBool(_key(book, 'preload'), preload) &&
          await prefs.setBool(_key(book, 'wifiOnly'), wifiOnly) &&
          await prefs.setBool(_key(book, 'backupTone'), backupTone);
    } catch (_) {
      return false;
    }
  }

  Duration resume(
    Duration position,
    int? pausedAt,
    SubtitleTrack track, {
    int? now,
  }) {
    if (rewind == 0 ||
        pausedAt == null ||
        pausedAt <= 0 ||
        (now ?? DateTime.now().millisecondsSinceEpoch) - pausedAt < 300000) {
      return position;
    }
    final ms = (position.inMilliseconds - rewind * 1000).clamp(
      0,
      position.inMilliseconds,
    );
    final target = Duration(milliseconds: ms);
    return sentenceStart(target, track);
  }

  Duration sentenceStart(Duration target, SubtitleTrack track) {
    final ms = target.inMilliseconds;
    final cue = snap ? track.cueAt(target) : null;
    if (cue == null ||
        cue.startMs < 0 ||
        cue.startMs > ms ||
        ms - cue.startMs > 8000) {
      return target;
    }
    return Duration(milliseconds: cue.startMs);
  }
}
