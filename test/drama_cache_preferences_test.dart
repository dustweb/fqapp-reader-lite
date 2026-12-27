import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/services/drama_cache_preferences.dart';

class _RejectFirstPreload extends InMemorySharedPreferencesStore {
  _RejectFirstPreload() : super.withData({});
  bool failed = false;
  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (!failed && key.endsWith('drama_preload_enabled')) {
      failed = true;
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DramaCachePreferences.instance.resetForTest();
  });

  test('默认往后缓存 5 集，且只在 Wi-Fi 下跑', () async {
    final prefs = DramaCachePreferences.instance;
    await prefs.load();
    expect(prefs.ahead.value, 5);
    expect(prefs.wifiOnly.value, isTrue);
  });

  test('短时预加载默认开启，开关与整集缓存的网络设置分别保存', () async {
    final prefs = DramaCachePreferences.instance;
    await prefs.load();
    expect(prefs.preload.value, isTrue);
    expect(prefs.preloadWifiOnly.value, isTrue);
    await prefs.setPreloadWifiOnly(false);
    await prefs.setPreload(false);
    prefs.resetForTest();
    await prefs.load();
    expect(prefs.preload.value, isFalse);
    expect(prefs.preloadWifiOnly.value, isFalse);
    expect(prefs.wifiOnly.value, isTrue);
    expect(prefs.ahead.value, 5);
  });

  test('关闭预加载保存失败时本次仍关闭，可用相同值重试并落盘', () async {
    SharedPreferencesStorePlatform.instance = _RejectFirstPreload();
    final prefs = DramaCachePreferences.instance;
    expect(await prefs.setPreload(false), isFalse);
    expect(prefs.preload.value, isFalse);
    expect(await prefs.setPreload(false), isTrue);
    await (await SharedPreferences.getInstance()).reload();
    prefs.resetForTest();
    await prefs.load();
    expect(prefs.preload.value, isFalse);
  });

  test('关掉后写回 0，重新加载仍是关', () async {
    final prefs = DramaCachePreferences.instance;
    await prefs.load();
    await prefs.setAhead(0);
    expect(prefs.ahead.value, 0);

    prefs.resetForTest();
    await prefs.load();
    expect(prefs.ahead.value, 0, reason: '关掉是持久化状态，不是会话态');
  });

  test('档位越界被夹住，脏数据不会让自动缓存失控', () async {
    final prefs = DramaCachePreferences.instance;
    await prefs.setAhead(999);
    expect(prefs.ahead.value, 50);
    await prefs.setAhead(-3);
    expect(prefs.ahead.value, 0);
  });

  test('下载画质选择持久化，默认最高', () async {
    final prefs = DramaCachePreferences.instance;
    await prefs.load();
    expect(prefs.downloadHeight.value, 0, reason: '默认不设上限');

    await prefs.setDownloadHeight(720);
    expect(prefs.downloadHeight.value, 720);

    prefs.resetForTest();
    await prefs.load();
    expect(prefs.downloadHeight.value, 720);
  });

  test('只读 Wi-Fi 开关也持久化', () async {
    final prefs = DramaCachePreferences.instance;
    await prefs.load();
    await prefs.setWifiOnly(false);
    expect(prefs.wifiOnly.value, isFalse);

    prefs.resetForTest();
    await prefs.load();
    expect(prefs.wifiOnly.value, isFalse);
  });
}
