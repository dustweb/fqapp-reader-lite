import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Saved video default, independent of mute and the volume slider.
class DesktopVideoGain extends ChangeNotifier implements ValueListenable<int> {
  DesktopVideoGain({int initialDb = 0}) : _value = _validated(initialDb);

  static final instance = DesktopVideoGain();
  static const key = 'desktop_video_gain_db';
  static const maxDb = 12;
  static const quickDb = 6;

  static int _validated(Object? db) =>
      db is int && db >= 0 && db <= maxDb ? db : 0;

  int _value;
  @override
  int get value => _value;
  final _players = <DesktopVolumeBoost>{};
  Future<void>? _writing;
  Future<bool> _applied = Future.value(true);

  /// Playback confirmation is separate from persistence. A player still
  /// opening a file must not hold up the next write (especially a disable).
  Future<bool> get playersApplied => _applied;

  void loadFrom(SharedPreferences prefs) =>
      _publish(_validated(prefs.get(key)));

  void _publish(int db) {
    _value = db;
    // Reapplying the same default also clears temporary player overrides.
    _applied = Future.wait([
      for (final player in _players.toList()) player._sync(),
    ]).then((results) => results.every((ok) => ok));
    notifyListeners();
  }

  Future<bool> save(int db) async {
    if (db < 0 || db > maxDb) return false;
    final previous = _writing;
    final done = Completer<void>();
    _writing = done.future;
    try {
      if (previous != null) await previous;
      return await _save(db);
    } finally {
      if (_writing == done.future) _writing = null;
      done.complete();
    }
  }

  Future<bool> _save(int db) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final old = prefs.get(key);
      var saved = false;
      try {
        saved = await prefs.setInt(key, db);
      } finally {
        if (!saved) {
          // Both SharedPreferences and its Windows backend mutate their
          // caches before writing. Restore both before another save can run.
          if (old is int) {
            await prefs.setInt(key, old);
          } else {
            await prefs.remove(key);
          }
        }
      }
      if (!saved) return false;
    } catch (_) {
      return false;
    }
    _publish(db);
    return true;
  }
}

/// Per-player gain. The bundled Windows libmpv omits most FFmpeg filters,
/// including alimiter. With mpv's default ReplayGain mode (off), the fallback
/// is an independent dB gain, after the ordinary volume curve. It also works
/// before the audio device is ready and never changes mute or saved volume.
class DesktopVolumeBoost extends ChangeNotifier {
  DesktopVolumeBoost({
    required this.setProperty,
    required this.getProperty,
    this.onChanged,
  });

  final Future<void> Function(String, String) setProperty;
  final Future<String> Function(String) getProperty;
  final VoidCallback? onChanged;

  static const _property = 'replaygain-fallback';
  int _gainDb = 0;

  /// A missing readback is not evidence that the previous gain is still on.
  int? get gainDb => _verified ? _gainDb : null;
  bool get enabled => _gainDb > 0;
  bool _verified = true;
  Completer<void>? _active;
  bool get busy => _active != null;
  bool _disposed = false;
  DesktopVideoGain? _preference;
  int? _pending;

  int get quickDb {
    if (enabled) return _gainDb;
    final db = _preference?.value ?? 0;
    return db > 0 ? db : DesktopVideoGain.quickDb;
  }

  Future<void> bind(DesktopVideoGain preference) async {
    if (_disposed) return;
    _preference?._players.remove(this);
    _preference = preference;
    preference._players.add(this);
    await _sync();
  }

  Future<bool> _sync() async {
    final source = _preference;
    if (_disposed || source == null) return true;
    final target = source.value;
    final active = _active;
    if (active != null) {
      _pending = target;
      await active.future;
    } else {
      await _apply(target);
    }
    // Only the latest request and players still bound to it count.
    return _disposed ||
        source != _preference ||
        source.value != target ||
        (_verified && _gainDb == target);
  }

  Future<bool> toggle() => _apply(!_verified || enabled ? 0 : quickDb);

  Future<bool> _apply(int target) async {
    if (busy || _disposed) return false;
    if (_verified && target == _gainDb) return true;
    final before = gainDb;
    final active = _active = Completer<void>();
    notifyListeners();
    try {
      while (true) {
        final ok = await _write(target);
        if (_disposed || _pending == null) return ok;
        target = _pending!;
        _pending = null;
        if (_verified && target == _gainDb) return true;
      }
    } finally {
      _active = null;
      active.complete();
      if (!_disposed) {
        if (before != gainDb) onChanged?.call();
        notifyListeners();
      }
    }
  }

  Future<bool> _write(int target) async {
    final previous = _verified ? _gainDb : 0;
    if (await _setAndVerify(target)) return true;
    if (_disposed) return false;
    // Never turn the volume back up when disabling or reducing gain. Retry
    // that lower target once. Only failed increases may roll back.
    final fallback = target <= previous ? target : previous;
    final confirmed = await _setAndVerify(fallback);
    return confirmed && fallback == target;
  }

  Future<bool> _setAndVerify(int target) async {
    if (_disposed) return false;
    _verified = false;
    try {
      await setProperty(_property, '$target');
      if (_disposed) return false;
      // media_kit does not propagate mpv_set_property_string's return code.
      final actual = double.tryParse(await getProperty(_property));
      if (_disposed || actual != target) return false;
    } catch (_) {
      return false;
    }
    _verified = true;
    _gainDb = target;
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _preference?._players.remove(this);
    super.dispose();
  }
}
