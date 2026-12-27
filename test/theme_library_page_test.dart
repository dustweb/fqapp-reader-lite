import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/theme_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_ui_host.dart';

void main() {
  late AppThemeStyleStore store;
  Future<void> mount(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    store = AppThemeStyleStore(missingStyle: AppThemeStyle.classic);
    addTearDown(store.dispose);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      AppUiHost(
        store: store,
        home: ThemePage(store: store),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder key(String name) => find.byKey(ValueKey(name));

  testWidgets(
    'all built-in thumbnails visible by default and local preview preserves appearance',
    (tester) async {
      final originalMode = themeModeNotifier.value;
      await mount(tester);
      for (final style in AppThemeStyle.values) {
        expect(key('theme-choice-${style.name}').hitTestable(), findsOneWidget);
      }
      final card = key('theme-choice-classic');
      final before = tester.getSize(card);
      await tester.tap(key('theme-preview-dark'));
      await tester.pumpAndSettle();
      final mini = find
          .descendant(of: card, matching: find.byType(Theme))
          .first;
      expect(tester.widget<Theme>(mini).data.brightness, Brightness.dark);
      expect(Theme.of(tester.element(card)).brightness, Brightness.light);
      await tester.tap(key('theme-builtin-preview-toggle'));
      await tester.pumpAndSettle();
      expect(tester.getSize(card).height, greaterThan(before.height));
      expect(themeModeNotifier.value, originalMode);
      expect(store.value, AppThemeStyle.classic);
      expect(
        (await SharedPreferences.getInstance()).containsKey(themeModeKey),
        isFalse,
      );
      await tester.tap(key('theme-preview-light'));
      await tester.pumpAndSettle();
      expect(tester.widget<Theme>(mini).data.brightness, Brightness.light);
    },
  );

  testWidgets(
    'ink mode keeps built-in layouts without editing or color previews',
    (tester) async {
      final previous = einkModeNotifier.value;
      addTearDown(() => einkModeNotifier.value = previous);
      einkModeNotifier.value = true;
      await mount(tester);
      expect(key('theme-preview-dark'), findsNothing);
      expect(key('theme-create'), findsNothing);
      expect(key('theme-import'), findsNothing);
      expect(find.textContaining('退出墨水屏'), findsOneWidget);
      await tester.tap(key('theme-choice-minimal'));
      await tester.pumpAndSettle();
      expect(store.value, AppThemeStyle.minimal);
    },
  );

  testWidgets(
    'large text on narrow screens keeps both library actions reachable',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await mount(tester);
      await tester.binding.setSurfaceSize(const Size(320, 560));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        key('theme-import'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(key('theme-import')).dy,
        greaterThan(tester.getTopLeft(key('theme-create')).dy),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(key('theme-create'));
      await tester.pumpAndSettle();
      expect(find.text('选择继承的内置主题'), findsOneWidget);
    },
  );

  for (final action in ['取消', '仅保存', '保存并应用']) {
    testWidgets('import preview respects $action', (tester) async {
      final package = ThemePackage(
        id: 'custom.fixture',
        name: '松间',
        baseStyle: AppThemeStyle.study,
        light: ThemeColors.fromTheme(
          AppTheme.createTheme(Brightness.light, style: AppThemeStyle.study),
        ),
        dark: ThemeColors.fromTheme(
          AppTheme.createTheme(Brightness.dark, style: AppThemeStyle.study),
        ),
        radius: 14,
      );
      final oldHandler = PlatformChannels.invoke;
      addTearDown(() => PlatformChannels.invoke = oldHandler);
      PlatformChannels.invoke = (channel, method, args) async {
        if (channel == 'fqapp/library_backup' && method == 'openBackup') {
          return Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'format': 'fqapp-theme',
                'version': 1,
                'package': package.toJson(),
              }),
            ),
          );
        }
        return null;
      };
      await mount(tester);
      await tester.ensureVisible(key('theme-import'));
      await tester.tap(key('theme-import'));
      await tester.pumpAndSettle();
      expect(find.text('浅色'), findsOneWidget);
      expect(find.text('深色'), findsOneWidget);
      expect(store.themes, isEmpty);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(store.themes, hasLength(action == '取消' ? 0 : 1));
      expect(store.selectedPackage != null, action == '保存并应用');
      expect(
        store.value,
        action == '保存并应用' ? AppThemeStyle.study : AppThemeStyle.classic,
      );
      if (action == '保存并应用') expect(key('theme-current-edit'), findsOneWidget);
      final restored = AppThemeStyleStore(missingStyle: AppThemeStyle.classic);
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.selectedId, store.selectedId);
      expect(restored.themes.length, store.themes.length);
    });
  }
}
