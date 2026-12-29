import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/home/home_hero.dart';
import 'package:fqapp/widgets/home/home_masthead.dart';

const _buttonKey = Key('home_theme_button');

Future<void> _pump(WidgetTester tester, Widget header) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.pumpWidget(
    ListenableBuilder(
      listenable: Listenable.merge([themeModeNotifier, einkModeNotifier]),
      builder: (context, _) => MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          einkMode: einkModeNotifier.value,
        ),
        darkTheme: AppTheme.createTheme(Brightness.dark),
        themeMode: einkModeNotifier.value
            ? ThemeMode.light
            : themeModeNotifier.value,
        themeAnimationDuration: Duration.zero,
        home: Scaffold(
          body: Column(
            children: [
              header,
              Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const SettingsPage(),
                    ),
                  ),
                  child: const Text('打开设置'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    themeModeNotifier.value = ThemeMode.light;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  tearDown(() {
    themeModeNotifier.value = ThemeMode.system;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeTransitionEnabledNotifier.value = true;
  });

  for (final (name, header) in [
    ('classic', HomeHero(onSearch: () {}, onCategory: () {})),
    ('archive', HomeMasthead(onSearch: () {}, onCategory: () {})),
  ]) {
    testWidgets('$name header does not render the theme shortcut', (
      tester,
    ) async {
      await _pump(tester, header);

      expect(find.byKey(_buttonKey), findsNothing);
      expect(find.byIcon(LucideIcons.moon), findsNothing);
      expect(find.bySemanticsLabel('切换深色模式'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final startInEink in [false, true]) {
    testWidgets('外观设置切换并持久化主题，初始墨水屏=$startInEink', (tester) async {
      einkModeNotifier.value = startInEink;
      themeTransitionEnabledNotifier.value = false;
      await _pump(tester, HomeMasthead(onSearch: () {}, onCategory: () {}));
      await tester.tap(find.text('打开设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      var current = startInEink ? '墨水屏' : '浅色';
      for (final (label, mode) in [
        ('深色', ThemeMode.dark),
        ('跟随系统', ThemeMode.system),
        ('浅色', ThemeMode.light),
      ]) {
        await tester.tap(find.text(current).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
        expect(themeModeNotifier.value, mode);
        expect(prefs.getString(themeModeKey), mode.name);
        expect(einkModeNotifier.value, isFalse);
        expect(prefs.getBool(einkModeKey), isFalse);
        expect(themeTransitionEnabledNotifier.value, isFalse);
        current = label;
      }
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .popUntil((r) => r.isFirst);
      await tester.pumpAndSettle();
      expect(find.byType(HomeMasthead), findsOneWidget);
      expect(find.byKey(_buttonKey), findsNothing);
    });
  }
}
