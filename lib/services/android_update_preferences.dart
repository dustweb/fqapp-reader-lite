import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'android_update_check.dart';
import 'app_update_models.dart';

/// Startup and ignore decisions belong to the selected feed. The same preview
/// version can be rebuilt with a different APK, so only the digest suppresses it.
class AndroidUpdatePreferences {
  AndroidUpdatePreferences(this._prefs, bool preview)
    : _channel = preview ? 'preview' : 'release',
      interval = Duration(hours: preview ? 6 : 24);

  static const previewKey = 'android_update_preview';
  static const startupKey = 'android_update_on_start';

  static bool selectedPreview(
    SharedPreferences prefs,
    AndroidUpdateCheck check,
  ) => prefs.getBool(previewKey) ?? (check.channel == 'preview');

  final SharedPreferences _prefs;
  final String _channel;
  final Duration interval;
  String get _scheduleKey => 'android_update_schedule_$_channel';
  String get _ignoredKey => 'android_update_ignored_$_channel';

  String get _lastKey => 'android_update_last_$_channel';

  DateTime? get lastCheck {
    final raw =
        _prefs.getString(_lastKey) ??
        _prefs.getStringList(_scheduleKey)?.firstOrNull;
    final ms = int.tryParse(raw ?? '');
    if (ms == null || ms < 1 || ms > 8640000000000000) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  bool isDue(DateTime now) {
    final schedule = _prefs.getStringList(_scheduleKey);
    if (schedule == null || schedule.length < 2) return true;
    final last = int.tryParse(schedule.first);
    final next = int.tryParse(schedule[1]);
    // Don't lock out updates if the device clock was corrected backwards.
    final time = now.millisecondsSinceEpoch;
    return last == null || next == null || time < last || time >= next;
  }

  Future<void> recordCheck(
    DateTime now,
    AndroidUpdateResult result, {
    bool manual = false,
  }) async {
    if (result.status == UpdateStatus.unsupported) return;
    final backoff = switch (result.status) {
      UpdateStatus.unavailable ||
      UpdateStatus.unverified ||
      UpdateStatus.rateLimited => true,
      _ => false,
    };
    var next = now.add(backoff ? const Duration(minutes: 30) : interval);
    final retry = result.retryAt;
    if (retry != null && retry.isAfter(next)) next = retry;
    await _commit(_prefs, () {
      final time = now.millisecondsSinceEpoch;
      final previous = _prefs.getStringList(_scheduleKey);
      final remaining = previous != null && previous.length >= 3
          ? int.tryParse(previous[1])
          : null;
      final preserve =
          remaining != null &&
          remaining > next.millisecondsSinceEpoch &&
          time >= (int.tryParse(previous!.first) ?? time);
      return {
        _lastKey: time.toString(),
        if (!preserve &&
            !(manual && backoff && result.status != UpdateStatus.rateLimited))
          _scheduleKey: [
            time.toString(),
            next.millisecondsSinceEpoch.toString(),
            if (backoff || retry != null) 'backoff',
          ],
      };
    });
  }

  static Future<void> recordManual(
    bool preview,
    AndroidUpdateResult result,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await AndroidUpdatePreferences(
        prefs,
        preview,
      ).recordCheck(DateTime.now(), result, manual: true);
    } on Exception {
      // Persistence must not suppress an already verified offer.
    }
  }

  // Earlier builds stored just the digest. Keep those choices restorable.
  ({String digest, String? version})? get ignored {
    final saved = _prefs.getString(_ignoredKey);
    if (saved == null || saved.isEmpty) return null;
    final fields = saved.split('|');
    return (
      digest: fields.first,
      version: fields.length == 2 ? fields.last : null,
    );
  }

  // The Dart cache and Android's native map both change *before* commit()
  // reports a disk error. reload() can therefore read the failed value back.
  // Serialize writes so compensating edits cannot overwrite a newer choice.
  static Future<void>? _pending;

  static Future<void> settle() async {
    while (_pending != null) {
      await _pending;
    }
  }

  static Future<bool> _write(
    SharedPreferences prefs,
    String key,
    Object? value,
  ) => switch (value) {
    null => prefs.remove(key),
    bool flag => prefs.setBool(key, flag),
    String text => prefs.setString(key, text),
    List values => prefs.setStringList(key, values.cast<String>()),
    _ => throw ArgumentError.value(value, key),
  };

  static Future<bool> _commit(
    SharedPreferences prefs,
    Map<String, Object?> Function() changes,
  ) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    try {
      if (previous != null) await previous;
      final undo = <String, Object?>{};
      for (final entry in changes().entries) {
        undo[entry.key] = prefs.get(entry.key);
        try {
          if (await _write(prefs, entry.key, entry.value)) continue;
        } on Exception {
          // A platform exception also leaves the in-memory map modified.
        }
        for (final key in undo.keys.toList().reversed) {
          try {
            await _write(prefs, key, undo[key]);
          } on Exception {
            // Keep restoring other keys even if storage is still unavailable.
          }
        }
        return false;
      }
      return true;
    } finally {
      if (_pending == done.future) _pending = null;
      done.complete();
    }
  }

  static Future<bool> saveBool(
    SharedPreferences prefs,
    String key,
    bool value,
  ) => _commit(prefs, () => {key: value});

  Future<bool> ignore(AndroidApk apk) =>
      _commit(_prefs, () => {_ignoredKey: '${apk.digest}|${apk.version}'});

  Future<bool> restore() => _commit(_prefs, () {
    final schedule = _prefs.getStringList(_scheduleKey);
    // Only reset a regular reminder. Older two-field schedules lacked a
    // backoff marker, so preserve deadlines other than the normal interval.
    final last = schedule != null && schedule.length == 2
        ? int.tryParse(schedule.first)
        : null;
    final regular =
        schedule != null &&
        last != null &&
        int.tryParse(schedule.last) == last + interval.inMilliseconds;
    return {if (regular) _scheduleKey: null, _ignoredKey: null};
  });
}
