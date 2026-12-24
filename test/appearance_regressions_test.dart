import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/pages/appearance_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/appearance_preferences.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/theme_launcher_icon.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/classic_shell_dock.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';

import 'support/app_ui_host.dart';

ThemePackage sample({String icon = 'default'}) => ThemePackage(
  id: 'custom.ink',
  name: '墨色',
  baseStyle: AppThemeStyle.classic,
  light: ThemeColors.fromTheme(AppTheme.createTheme(Brightness.light)),
  dark: ThemeColors.fromTheme(AppTheme.createTheme(Brightness.dark)),
  radius: 12,
  extensions: {
    'presentation': ThemePresentation(
      navigation: ThemeNavigationSpec(launcherIcon: icon),
    ).toJson(),
  },
);

void main() {
  late String actual;
  late bool reject;
  late List<String> attempts;
  final originalInvoke = PlatformChannels.invoke;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeLauncherIconService.resetCacheForTest();
    actual = 'default';
    reject = false;
    attempts = [];
    PlatformChannels.invoke = (channel, method, args) async {
      if (channel != 'fqapp/launcher_icon') return null;
      if (method == 'isSupported') return true;
      if (method == 'getIcon') return actual;
      if (method == 'setIcon') {
        attempts.add(args as String);
        if (reject) return false;
        actual = args;
        return true;
      }
      return null;
    };
  });
  tearDown(() {
    PlatformChannels.invoke = originalInvoke;
    ThemeLauncherIconService.resetCacheForTest();
  });
  Future<void> mount(WidgetTester t, AppThemeStyleStore store) async {
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      AppUiHost(
        store: store,
        home: AppearancePage(store: store),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f.hitTestable().last);
    await t.pumpAndSettle();
  }

  testWidgets('library switch retains the previous custom id', (t) async {
    final store = AppThemeStyleStore();
    expect(await store.savePackage(sample(), select: true), isTrue);
    await mount(t, store);
    await tap(t, find.text('主题管理'));
    await tap(t, find.byKey(const ValueKey('theme-choice-study')));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(store.value, AppThemeStyle.study);
    expect(store.selectedId, isNull);
    await tap(t, find.text('自定义'));
    expect(store.themes, hasLength(1));
    expect(store.selectedId, 'custom.ink');
  });

  test(
    'a deleted package cannot be restored from a remembered selection',
    () async {
      final store = AppThemeStyleStore();
      expect(await store.savePackage(sample(), select: true), isTrue);
      expect(await store.select(AppThemeStyle.study), isTrue);
      final fresh = AppThemeStyleStore();
      await fresh.load();
      expect(fresh.lastPackageId, 'custom.ink');
      expect(await fresh.deletePackage('custom.ink'), isTrue);
      expect(fresh.lastPackageId, isNull);
      await store.reloadFromPreferences(await SharedPreferences.getInstance());
      expect(store.lastPackageId, isNull);
      expect(store.value, AppThemeStyle.study);
    },
  );

  testWidgets(
    'nested pages update manual fonts and restore package typography',
    (t) async {
      final prefs = AppearancePreferences();
      const presentation = ThemePresentation(
        typography: ThemeTypographySpec(fontFamily: 'serif'),
      );
      final base = AppTheme.createTheme(
        Brightness.light,
        style: AppThemeStyle.archive,
      );
      final theme = presentation.typography
          .apply(base)
          .copyWith(extensions: [...base.extensions.values, presentation]);
      Future<void> checkFont(String setting, String expected) async {
        await prefs.setFont(setting);
        final outer = prefs.applyFont(theme);
        expect(outer.textTheme.bodyMedium!.fontFamily, expected);
        await t.pumpWidget(
          MaterialApp(
            theme: outer,
            home: const WenkuScope(entrance: false, child: Text('嵌套')),
          ),
        );
        await t.pumpAndSettle();
        expect(
          Theme.of(t.element(find.text('嵌套'))).textTheme.bodyMedium!.fontFamily,
          expected,
        );
      }

      await checkFont('Home Serif', 'Home Serif');
      final state = t.state(find.byType(WenkuScope));
      await checkFont('monospace', 'monospace');
      await checkFont('theme', 'serif');
      expect(t.state(find.byType(WenkuScope)), same(state));
    },
  );

  test('slow launcher reads finish before later icon changes', () async {
    final delayed = Completer<String>();
    final native = PlatformChannels.invoke!;
    PlatformChannels.invoke = (channel, method, args) =>
        method == 'getIcon' ? delayed.future : native(channel, method, args);
    final read = ThemeLauncherIconService.currentIcon();
    final write = ThemeLauncherIconService.syncIcon('archive');
    expect(attempts, isEmpty);
    delayed.complete('default');
    expect(await read, 'default');
    expect(await write, isTrue);
    expect(ThemeLauncherIconService.activeIcon.value, 'archive');
    expect(actual, 'archive');
  });

  testWidgets(
    'failed native icon follow does not report success and supports retry',
    (t) async {
      final store = AppThemeStyleStore();
      reject = true;
      expect(
        await store.savePackage(sample(icon: 'study'), select: true),
        isTrue,
      );
      await mount(t, store);
      expect(attempts, contains('study'));
      expect(actual, 'default');
      expect(find.text('书斋'), findsNothing);
      expect(find.text('图标未同步，点按可重试'), findsOneWidget);
      reject = false;
      await tap(t, find.text('切换图标'));
      await tap(t, find.text('跟随主题'));
      expect(actual, 'study');
      expect(attempts, ['study', 'study']);
      expect(find.text('图标未同步，点按可重试'), findsNothing);
      expect(find.text('书斋'), findsOneWidget);
      expect(store.iconOverride, isNull);
    },
  );
  testWidgets(
    'custom to built-in by main switch is reversible after reopening',
    (t) async {
      final store = AppThemeStyleStore();
      expect(await store.savePackage(sample(), select: true), isTrue);
      await mount(t, store);
      await tap(t, find.text('内置'));
      await t.pumpWidget(const SizedBox());
      final restored = AppThemeStyleStore();
      await mount(t, restored);
      await tap(t, find.text('自定义'));
      expect(restored.selectedId, 'custom.ink');
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('classic dock switches from solid to frosted in $brightness', (
      t,
    ) async {
      Future<double> show(ComponentMaterial material) async {
        await t.pumpWidget(
          MaterialApp(
            theme: AppTheme.createTheme(
              brightness,
              style: AppThemeStyle.classic,
            ),
            home: Scaffold(
              bottomNavigationBar: PerformanceScope(
                preferences: appearanceEffects(false, material),
                child: ClassicShellDock(
                  selectedIndex: 0,
                  onSelected: (_) {},
                  overVideo: false,
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final dock = t.widget<Container>(
          find.byKey(const ValueKey('classic-dock-surface')),
        );
        return (dock.decoration as ShapeDecoration).color!.a;
      }

      expect(await show(ComponentMaterial.solid), 1.0);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(await show(ComponentMaterial.frosted), lessThan(1.0));
      expect(find.byType(BackdropFilter), findsOneWidget);
    });
  }

  testWidgets('no stale theme picked after changing style from library', (
    t,
  ) async {
    final store = AppThemeStyleStore();
    expect(await store.savePackage(sample(), select: true), isTrue);
    await mount(t, store);
    await tap(t, find.text('内置'));
    await tap(t, find.text('自定义'));
    final first = sample();
    final next = ThemePackage(
      id: 'custom.b',
      name: '第二个',
      baseStyle: AppThemeStyle.study,
      light: first.light,
      dark: first.dark,
      radius: 12,
    );
    expect(await store.savePackage(next, select: true), isTrue);
    await t.pumpAndSettle();
    expect(store.selectedId, 'custom.b');
    await tap(t, find.text('主题管理'));
    await tap(t, find.byKey(const ValueKey('theme-choice-minimal')));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(store.value, AppThemeStyle.minimal);
    await tap(t, find.text('自定义'));
    expect(store.selectedId, 'custom.b');
  });
}
