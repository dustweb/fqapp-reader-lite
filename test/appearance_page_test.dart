import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart'
    show M3ESwitch;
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

  testWidgets('expressive setting toggles once and respects reduced motion', (
    tester,
  ) async {
    var enabled = false;
    var changes = 0;
    const key = ValueKey('expressive-switch');
    Future<void> show({bool reduce = false, bool disabled = false}) =>
        tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.createTheme(
              Brightness.light,
              style: AppThemeStyle.expressive,
            ),
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduce),
              child: Scaffold(
                body: StatefulBuilder(
                  builder: (context, update) => SettingsSwitch(
                    switchKey: key,
                    semanticLabel: '系统动态取色',
                    value: enabled,
                    onChanged: disabled
                        ? null
                        : (next) => update(() {
                            enabled = next;
                            changes++;
                          }),
                  ),
                ),
              ),
            ),
          ),
        );
    await show();
    expect(find.byType(M3ESwitch), findsOneWidget);
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    expect(changes, 1);
    expect(tester.widget<M3ESwitch>(find.byKey(key)).value, isTrue);
    await show(disabled: true);
    await tester.tap(find.byKey(key), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(changes, 1);
    await show(reduce: true);
    expect(find.byType(M3ESwitch), findsNothing);
    expect(tester.widget<Switch>(find.byKey(key)).value, isTrue);
  });

  testWidgets('expressive switch restores its thumb after a cancelled drag', (
    tester,
  ) async {
    var shared = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.expressive,
        ),
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (context, update) => SettingsSwitch(
                value: shared,
                semanticLabel: '局域网共享',
                onChanged: (next) async {
                  if (await showSettingsConfirmDialog(
                    context: context,
                    title: '关闭局域网共享',
                  )) {
                    update(() => shared = next);
                  }
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final toggle = find.byType(M3ESwitch);
    final thumb = find.descendant(
      of: toggle,
      matching: find.byIcon(Icons.check_rounded),
    );
    final original = tester.getCenter(thumb);
    Future<void> dragOff() async {
      final gesture = await tester.startGesture(tester.getCenter(toggle));
      await gesture.moveBy(const Offset(-24, 0));
      await gesture.moveBy(const Offset(-28, 0));
      await tester.pump();
      expect(tester.getCenter(thumb).dx, lessThan(original.dx));
      await gesture.up();
      await tester.pumpAndSettle();
    }

    await dragOff();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(shared, isTrue);
    expect(tester.getCenter(thumb), original);
    await dragOff();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(shared, isFalse);
    expect(
      tester.getCenter(find.byIcon(Icons.close_rounded)).dx,
      lessThan(original.dx),
    );
  });

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label).hitTestable().last;
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'appearance keeps the settings shell and follows all built-in layouts',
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
        final canvas = tester
            .widget<Scaffold>(find.byType(Scaffold))
            .backgroundColor!;
        if (style == AppThemeStyle.expressive) {
          final scheme = Theme.of(
            tester.element(find.byType(SettingsScaffold)),
          ).colorScheme;
          expect(canvas, scheme.surfaceContainer);
          expect(
            scheme.primary,
            AppTheme.expressiveScheme(Brightness.light).primary,
          );
          expect(
            HSVColor.fromColor(canvas).saturation,
            lessThan(HSVColor.fromColor(palette.canvas).saturation),
          );
          expect(
            canvas.computeLuminance(),
            lessThan(scheme.surfaceBright.computeLuminance()),
          );
        } else {
          expect(canvas, palette.canvas);
        }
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

  testWidgets('Expressive seed is confirmed, persists, and can be reset', (
    tester,
  ) async {
    await mount(tester);
    await tap(tester, '内置');
    await store.select(AppThemeStyle.expressive);
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('expressive-seed'));
    final hex = find.byKey(const ValueKey('theme-color-hex'));
    final previous = AppTheme.expressiveScheme(Brightness.light).primary;
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(hex, '#36795B');
    await tester.pump();
    expect(preferences.expressiveSeed, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(preferences.expressiveSeed, isNull);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(hex, '#36795B');
    await tester.pump();
    await tap(tester, '完成');
    preferences.load(sp);
    await tester.pumpAndSettle();
    expect(AppTheme.expressiveSeed, const Color(0xff36795b));
    expect(
      AppTheme.expressiveScheme(Brightness.light).primary,
      isNot(previous),
    );
    await tester.tap(find.byTooltip('恢复品牌色'));
    await tester.pumpAndSettle();
    preferences.load(sp);
    expect(preferences.expressiveSeed, isNull);
    expect(AppTheme.expressiveScheme(Brightness.light).primary, previous);
    await tester.pumpAndSettle();
  });

  testWidgets('Expressive survives reload and restores an imported package', (
    tester,
  ) async {
    await mount(tester, package: true);
    await tap(tester, '内置');
    final choice = find.text('Material 3 Expressive');
    await tester.ensureVisible(choice);
    await tester.pumpAndSettle();
    await tester.tap(choice);
    await tester.pumpAndSettle();
    expect(store.value, AppThemeStyle.expressive);
    final context = tester.element(find.byType(AppearancePage));
    final theme = Theme.of(context);
    expect(theme.filledButtonTheme.variant, StyleVariant.material3Expressive);
    expect(theme.textTheme.titleLargeEmphasized, isNotNull);
    expect(HomePalette.of(context).accentFill, theme.colorScheme.primary);
    final fresh = AppThemeStyleStore();
    addTearDown(fresh.dispose);
    await fresh.load();
    expect(fresh.value, AppThemeStyle.expressive);
    expect(fresh.lastPackageId, 'custom.test');
    await tester.ensureVisible(find.text('自定义'));
    await tester.pumpAndSettle();
    await tap(tester, '自定义');
    expect(store.selectedId, 'custom.test');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Android system accent can be disabled without affecting classic or ink',
    (tester) async {
      await mount(tester);
      final original = PlatformChannels.invoke;
      Color primary(AppThemeStyle style, {bool ink = false}) =>
          AppTheme.createTheme(
            Brightness.light,
            style: style,
            einkMode: ink,
          ).colorScheme.primary;
      const expressive = AppThemeStyle.expressive;
      final brand = primary(expressive);
      final classic = primary(AppThemeStyle.classic);
      final paper = primary(expressive, ink: true);
      int? system = 0xff325ecc;
      PlatformChannels.invoke = (channel, method, args) async {
        if (channel == 'fqapp/appearance' && method == 'systemAccent') {
          return system;
        }
        return original?.call(channel, method, args);
      };
      addTearDown(() async {
        system = null;
        await preferences.refreshSystemAccent();
        await preferences.setUseSystemColor(true);
      });
      await preferences.refreshSystemAccent();
      expect(primary(expressive), isNot(brand));
      expect(primary(AppThemeStyle.classic), classic);
      expect(primary(expressive, ink: true), paper);
      await preferences.setUseSystemColor(false);
      expect(primary(expressive), brand);
      preferences.load(sp);
      expect(preferences.useSystemColor, isFalse);
      await tester.pumpAndSettle();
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
