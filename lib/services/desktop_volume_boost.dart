import 'package:flutter/foundation.dart';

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
  static const gainDb = 6;
  bool _enabled = false;
  bool get enabled => _enabled;
  bool _busy = false;
  bool get busy => _busy;
  bool _disposed = false;

  Future<bool> toggle() async {
    if (_busy || _disposed) return false;
    _busy = true;
    notifyListeners();
    final target = _enabled ? 0 : gainDb;
    final enabling = !_enabled;
    try {
      await setProperty(_property, '$target');
      if (_disposed) return false;
      // media_kit does not propagate mpv_set_property_string's return code.
      // Missing properties read back as an empty string.
      final actual = double.tryParse(await getProperty(_property));
      if (_disposed) return false;
      if (actual != target) return false;
      _enabled = target != 0;
      onChanged?.call();
      return true;
    } catch (_) {
      return false;
    } finally {
      if (!_disposed && enabling && !_enabled) {
        try {
          await setProperty(_property, '0');
        } catch (_) {
          // The player may already be tearing down.
        }
      }
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
