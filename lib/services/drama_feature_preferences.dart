import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DramaFeaturePreferences {
  DramaFeaturePreferences._();

  static final instance = DramaFeaturePreferences._();
  static const _key = 'drama_feature_enabled';

  // Keep Android Reader Lite filtered even when a saved setting enables drama.
  static bool get _isAndroidLite =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool get visible => instance.enabled.value;

  static bool allowsKind(String? kind) =>
      (!_isAndroidLite || kind != 'manga') &&
      (visible || (kind != 'video' && kind != 'manju'));

  static bool allowsLabel(String label) =>
      (!_isAndroidLite || label.trim() != '漫画') &&
      (visible || !const {'短剧', '漫剧', '视频', '有声漫画'}.contains(label.trim()));

  final ValueNotifier<bool> enabled = ValueNotifier(!_isAndroidLite);

  void load(SharedPreferences preferences) {
    enabled.value = !_isAndroidLite && preferences.get(_key) != false;
  }

  Future<void> setEnabled(bool value) async {
    if (_isAndroidLite) return;
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setBool(_key, value)) {
      throw StateError('Could not save short drama preference');
    }
    enabled.value = value;
  }
}
