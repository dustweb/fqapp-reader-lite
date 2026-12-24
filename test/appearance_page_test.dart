import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/pages/appearance_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/pages/theme_editor_page.dart';
import 'package:fqapp/pages/theme_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/appearance_preferences.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/theme_launcher_icon.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:fqapp/widgets/wenku/src/performance_preferences.dart';
import 'support/app_ui_host.dart';

void main() {
  late AppThemeStyleStore store;
  final preferences = AppearancePreferences.instance;
  late SharedPreferences sp;
  final calls = <String>[];
  Future<void> mount(
    WidgetTester tester, {
    bool package = false,
    bool settings = false,
    bool supported = true,
  }) async {
    SharedPreferences.setMockInitialValues({});
    sp = await SharedPreferences.getInstance();
    preferences.load(sp);
    store = AppThemeStyleStore(missingStyle: AppThemeStyle.classic);
    addTearDown(store.dispose);
    calls.clear();
    final old = PlatformChannels.invoke;
    ThemeLauncherIconService.resetCacheForTest();
    PlatformChannels.invoke = (channel, method, args) async {
      if (channel == 'fqapp/launcher_icon') {
        if (method == 'isSupported') return supported;
        if (method == 'getIcon') return calls.isEmpty ? 'default' : calls.last;
        if (method == 'setIcon') {
          calls.add(args as String);
          return supported;
        }
      }
      return null;
    };
    final mode = themeModeNotifier.value;
    final eink = einkModeNotifier.value;
    addTearDown(() {
      PlatformChannels.invoke = old;
      ThemeLauncherIconService.resetCacheForTest();
      themeModeNotifier.value = mode;
      einkModeNotifier.value = eink;
    });
    if (package) {
      final custom = ThemePackage(
        id: 'custom.test',
        name: '蓝墨',
        baseStyle: AppThemeStyle.classic,
        light: ThemeColors.fromTheme(AppTheme.createTheme(Brightness.light)),
        dark: ThemeColors.fromTheme(AppTheme.createTheme(Brightness.dark)),
        radius: 12,
      );
      expect(await store.savePackage(custom, select: true), isTrue);
    }
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      AppUiHost(
        store: store,
        home: settings ? const SettingsPage() : AppearancePage(store: store),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label).hitTestable().last;
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'appearance keeps the settings shell and follows all four layouts',
    (tester) async {
      await mount(tester);
      final page = tester.state(find.byType(AppearancePage));
      for (final style in AppThemeStyle.values) {
        await store.select(style);
        await tester.pumpAndSettle();
        final palette = HomePalette(false, style: style);
        expect(tester.state(find.byType(AppearancePage)), same(page));
        expect(find.byType(SettingsScaffold), findsOneWidget);
        expect(find.byType(SettingsGroupCard), findsNWidgets(3));
        expect(find.byType(BackdropFilter), findsNothing);
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          palette.canvas,
        );
        final summary = find.byType(CurrentThemeCard);
        expect(
          find.descendant(of: summary, matching: find.text(style.label)),
          findsOneWidget,
        );
        expect(tester.widget<CurrentThemeCard>(summary).compact, isTrue);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('settings opens appearance and the existing library', (
    tester,
  ) async {
    await mount(tester, settings: true);
    await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
    await tester.pumpAndSettle();
    await tap(tester, '外观定制');
    expect(find.byType(AppearancePage), findsOneWidget);
    await tap(tester, '主题管理');
    expect(find.byType(ThemePage), findsOneWidget);
  });
  testWidgets(
    'display choices persist independently and a package can be restored',
    (tester) async {
      await mount(tester, package: true);
      expect(find.text('已安装 1 项'), findsOneWidget);
      await tap(tester, '夜间');
      expect(sp.getString(themeModeKey), 'dark');
      await tap(tester, '内置');
      expect(store.selectedId, isNull);
      await tap(tester, '书斋主题');
      expect(store.value, AppThemeStyle.study);
      await tap(tester, '自定义');
      expect(store.selectedId, 'custom.test');
      expect(store.themes, hasLength(1));
      expect(themeModeNotifier.value, ThemeMode.dark);
      await tap(tester, '日间');
      expect(sp.getString(themeModeKey), 'light');
      await tap(tester, '跟随');
      expect(sp.getString(themeModeKey), 'system');
    },
  );
  testWidgets(
    'background expands and edits night without changing the active day mode',
    (tester) async {
      await mount(tester);
      await tap(tester, '日间');
      await tap(tester, '自定义背景');
      expect(find.text('日间背景'), findsOneWidget);
      await tap(tester, '夜间背景');
      expect(
        tester
            .widget<ThemeEditorPage>(find.byType(ThemeEditorPage))
            .backgroundMode,
        Brightness.dark,
      );
      expect(find.text('当前夜间未设置图片'), findsOneWidget);
      expect(themeModeNotifier.value, ThemeMode.light);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(tester, '自定义颜色');
      expect(find.byKey(const ValueKey('theme-seed-picker')), findsOneWidget);
      expect(store.themes, isEmpty);
    },
  );
  testWidgets('type, scale and material propagate and survive reload', (
    tester,
  ) async {
    await mount(tester);
    await tap(tester, '组件材质');
    await tap(tester, '纯色');
    expect(find.byType(BackdropFilter), findsNothing);
    await tap(tester, '字体大小');
    await tap(tester, '1.1 倍');
    await tap(tester, '界面字体');
    await tap(tester, '内置宋体');
    final next = AppearancePreferences()..load(sp);
    addTearDown(next.dispose);
    expect(next.material, ComponentMaterial.solid);
    expect(
      next.textScaler(const TextScaler.linear(2)).scale(15),
      closeTo(33, .001),
    );
    expect(
      next.applyFont(ThemeData()).textTheme.bodyMedium?.fontFamily,
      'Home Serif',
    );
    expect(appearanceEffects(false, next.material).blur, isFalse);
    expect(appearanceEffects(false, next.material).motion, isTrue);
    expect(appearanceEffects(false, ComponentMaterial.frosted).glass, isFalse);
    expect(appearanceEffects(false, ComponentMaterial.frosted).blur, isTrue);
    expect(appearanceEffects(true, ComponentMaterial.liquid).glass, isFalse);
  });
  testWidgets(
    'native icon override survives changing themes and can be reset',
    (tester) async {
      await mount(tester);
      await tap(tester, '切换图标');
      await tap(tester, '档案');
      expect(calls.last, 'archive');
      await store.select(AppThemeStyle.study);
      await tester.pumpAndSettle();
      expect(calls.last, 'archive');
      final fresh = AppThemeStyleStore();
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.iconOverride, 'archive');
      await tap(tester, '切换图标');
      await tap(tester, '跟随主题');
      expect(calls.last, 'default');
      expect(store.iconOverride, isNull);
    },
  );
  testWidgets('small screen supports large type and ink without blur', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester, supported: false);
    await tester.binding.setSurfaceSize(const Size(320, 568));
    await tester.pumpAndSettle();
    expect(find.text('当前设备不支持切换桌面图标'), findsOneWidget);
    expect(tester.takeException(), isNull);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.text('自定义颜色'), findsNothing);
    expect(find.text('墨水屏模式'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
