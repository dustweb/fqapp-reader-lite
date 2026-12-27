import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/appearance_preferences.dart';
import 'package:fqapp/services/appearance_prewarm.dart';
import 'package:fqapp/services/platform_channel.dart';

/// `primeWithBudget` 的契约：平台通道挂起时必须有上限，超时按默认值放行。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    themeModeNotifier.value = ThemeMode.system;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  testWidgets('Android 取色与偏好共用预算，超时后仍应用迟到的颜色', (tester) async {
    SharedPreferences.setMockInitialValues({
      themeModeKey: 'dark',
      AppThemeStyleStore.storageKey: AppThemeStyle.expressive.name,
    });
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    final original = PlatformChannels.invoke;
    final preferences = AppearancePreferences.instance;
    final initial = preferences.systemAccent;
    var accent = Completer<int?>();
    PlatformChannels.invoke = (channel, method, args) async {
      if (channel == 'fqapp/appearance' && method == 'systemAccent') {
        return accent.future;
      }
      return original?.call(channel, method, args);
    };
    addTearDown(() async {
      accent = Completer<int?>()..complete(initial?.toARGB32());
      await preferences.refreshSystemAccent();
      PlatformChannels.invoke = original;
    });

    Future<void> prime() => primeWithBudget(
      const Duration(milliseconds: 300),
      styleStore: store,
      probeRenderer: () async {},
    );
    var ready = false;
    final first = prime().then((_) => ready = true);
    await tester.pump();
    expect(themeModeNotifier.value, ThemeMode.dark);
    expect(ready, isFalse);
    accent.complete(0xff325ecc);
    await tester.pump();
    expect(ready, isTrue);
    await first;
    expect(preferences.systemAccent, const Color(0xff325ecc));

    accent = Completer<int?>();
    ready = false;
    final second = prime().then((_) => ready = true);
    await tester.pump(const Duration(milliseconds: 300));
    expect(ready, isTrue);
    await second;
    accent.complete(0xff009988);
    await tester.pump();
    expect(preferences.systemAccent, const Color(0xff009988));
  });

  test('样式读取挂起时，等待预算到点就返回，不阻塞 runApp', () async {
    final hang = Completer<SharedPreferences>();
    final store = AppThemeStyleStore(preferences: () => hang.future);

    final clock = Stopwatch()..start();
    await primeWithBudget(const Duration(milliseconds: 30), styleStore: store);
    clock.stop();

    expect(
      clock.elapsed,
      lessThan(const Duration(seconds: 2)),
      reason: '超时后必须立刻放行',
    );
    // 超时前什么都没读到：沿用初值。
    expect(themeModeNotifier.value, ThemeMode.system);
    expect(einkModeNotifier.value, isFalse);
    expect(oledModeNotifier.value, isFalse);
  });

  test('正常路径下预算不改变结果：偏好照常写入', () async {
    SharedPreferences.setMockInitialValues({
      themeModeKey: 'dark',
      einkModeKey: true,
      oledModeKey: false,
    });

    await primeWithBudget(const Duration(seconds: 2));

    expect(themeModeNotifier.value, ThemeMode.dark);
    expect(einkModeNotifier.value, isTrue);
    expect(oledModeNotifier.value, isFalse);
  });
}
