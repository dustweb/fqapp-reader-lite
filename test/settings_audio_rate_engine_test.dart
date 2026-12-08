import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/widgets/wenku/wenku_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
  });

  tearDown(() {
    AudioPreferences.instance.resetForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  Finder menuOption(String label) => find.descendant(
    of: find.byType(GlassMenuItem),
    matching: find.text(label),
  );

  test(
    'default listening rate persists and rejects invalid saved values',
    () async {
      final prefs = AudioPreferences.instance;
      await prefs.load();
      expect(prefs.defaultRate.value, 1);
      await prefs.setDefaultRate(1.75);
      prefs.resetForTest();
      await prefs.load();
      expect(prefs.defaultRate.value, 1.75);
      for (final corrupt in <Object>[
        0,
        -1,
        99,
        'fast',
        double.nan,
        double.infinity,
      ]) {
        SharedPreferences.setMockInitialValues({
          AudioPreferences.defaultRateKey: corrupt,
        });
        prefs.resetForTest();
        await prefs.load();
        expect(prefs.defaultRate.value, 1);
      }
      await expectLater(prefs.setDefaultRate(9), throwsArgumentError);
    },
  );

  testWidgets(
    'Windows listening settings place default rate beside default voice',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
        await tester.pumpAndSettle();
        await tester.tap(find.text('听书设置'));
        await tester.pumpAndSettle();
        expect(find.text('默认音色'), findsOneWidget);
        expect(find.text('默认倍速'), findsOneWidget);
        expect(find.text('听书变速引擎'), findsNothing);
        expect(find.textContaining('系统朗读'), findsNothing);
        expect(
          tester.getTopLeft(find.text('默认倍速')).dy,
          greaterThan(tester.getTopLeft(find.text('默认音色')).dy),
        );
        await tester.tap(find.text('默认倍速'));
        await tester.pumpAndSettle();
        await tester.tap(menuOption('1.75x'));
        await tester.pumpAndSettle();
        expect(AudioPreferences.instance.defaultRate.value, 1.75);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getDouble(AudioPreferences.defaultRateKey), 1.75);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  // issue #129 / #170：听书高倍速的电音/金属感来自 Media3 内建的 Sonic 时伸缩，
  // 但 1.0.133 把默认换成 WSOLA 后部分设备一直「缓冲中」没有任何声音，所以默认
  // 退回内建 Sonic，WSOLA 仍可在设置里手动选择并落盘。
  testWidgets('听书变速引擎默认内建 Sonic，可切到 WSOLA 并持久化', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('听书设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('听书设置'));
      await tester.pumpAndSettle();

      expect(find.text('听书变速引擎'), findsOneWidget);
      expect(find.text(AudioRateEngine.builtIn.label), findsOneWidget);

      await tester.ensureVisible(find.text('听书变速引擎'));
      await tester.tap(find.text('听书变速引擎'));
      await tester.pumpAndSettle();
      expect(menuOption(AudioRateEngine.wsola.label), findsOneWidget);
      expect(menuOption(AudioRateEngine.builtIn.label), findsOneWidget);

      await tester.tap(menuOption(AudioRateEngine.wsola.label));
      await tester.pumpAndSettle();

      expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.wsola);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('audio_rate_engine'), 'wsola');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
