import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/core_library_page.dart';
import 'package:fqapp/pages/legado_source_manager_page.dart';
import 'package:fqapp/pages/plugin_manager_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_locale_service.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/core_library_manager.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/plugin_manager.dart';

import 'support/app_ui_host.dart';

class _TestCoreManager extends CoreLibraryManager {
  int imports = 0;
  int restores = 0;

  @override
  Future<void> refreshState() async {}

  @override
  Future<CoreLibraryImportResult?> pickAndImportCore() async {
    imports++;
    return null;
  }

  @override
  Future<void> restoreBundledCore() async {
    restores++;
    state.value = const CoreLibraryState(
      activeSource: CoreLibrarySource.imported,
      pendingRestart: true,
    );
  }
}

const _captureDirectory = String.fromEnvironment('SETTINGS_CAPTURE_DIR');
const _previewFont = String.fromEnvironment('SETTINGS_PREVIEW_FONT');
const _boundaryKey = Key('settings-extensions-preview');

Future<void> _loadFonts(WidgetTester tester) async {
  if (_captureDirectory.isEmpty) return;
  final disableShadows = debugDisableShadows;
  addTearDown(() => debugDisableShadows = disableShadows);
  debugDisableShadows = false;
  await tester.runAsync(() async {
    if (_previewFont.isNotEmpty) {
      final bytes = await File(_previewFont).readAsBytes();
      for (final family in ['Roboto', 'Segoe UI']) {
        await (FontLoader(
          family,
        )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      }
    }
    for (final (family, asset) in [
      ('Home Serif', 'assets/fonts/NotoSerifSC-Regular.otf'),
      ('Home Mono', 'assets/fonts/RobotoMono-Medium.ttf'),
      ('monospace', 'assets/fonts/RobotoMono-Medium.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
      (
        'packages/flutter_lucide/lucide',
        'packages/flutter_lucide/lib/fonts/lucide.ttf',
      ),
      (
        'packages/cupertino_icons/CupertinoIcons',
        'packages/cupertino_icons/assets/CupertinoIcons.ttf',
      ),
    ]) {
      await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
    }
  });
}

Future<void> _capture(WidgetTester tester, String name) async {
  if (_captureDirectory.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2.0);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$_captureDirectory/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _TestCoreManager manager;
  setUp(() {
    manager = _TestCoreManager();
    CoreLibraryManager.setInstanceForTest(manager);
    PluginManager.instance.resetForTest();
    LegadoSourceStore.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    AppLocaleService.instance.resetForTest();
    DramaFeaturePreferences.instance.enabled.value = true;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;
  });

  tearDown(() {
    CoreLibraryManager.setInstanceForTest(null);
    PluginManager.instance.resetForTest();
    LegadoSourceStore.instance.resetForTest();
    debugDefaultTargetPlatformOverride = null;
    AppLocaleService.instance.resetForTest();
    DramaFeaturePreferences.instance.enabled.value = true;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;
  });

  Future<void> openExtensionsPage(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    TargetPlatform platform = TargetPlatform.android,
    AppThemeStyle style = AppThemeStyle.classic,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    themeModeNotifier.value = brightness == Brightness.dark
        ? ThemeMode.dark
        : ThemeMode.light;
    AppThemeStyleStore.instance.value = style;
    final store = AppThemeStyleStore()..value = style;
    addTearDown(store.dispose);
    await tester.binding.setSurfaceSize(
      platform == TargetPlatform.windows
          ? const Size(1280, 800)
          : const Size(390, 844),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await _loadFonts(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundaryKey,
        child: AppUiHost(
          store: store,
          brightness: brightness,
          home: Builder(
            builder: (context) => Theme(
              data: AppTheme.createTheme(brightness, style: style),
              child: Localizations(
                locale: const Locale('zh', 'CN'),
                delegates: const [
                  AppLocalizations.delegate,
                  ...GlobalMaterialLocalizations.delegates,
                ],
                child: const SettingsPage(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final extensionsEntry = find.text('内容源与扩展');
    await tester.ensureVisible(extensionsEntry);
    await tester.pumpAndSettle();
    await tester.tap(extensionsEntry);
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final (platform, style, brightness) in [
    (TargetPlatform.android, AppThemeStyle.classic, Brightness.light),
    (TargetPlatform.android, AppThemeStyle.classic, Brightness.dark),
    (TargetPlatform.windows, AppThemeStyle.archive, Brightness.light),
  ]) {
    testWidgets(
      'extensions open all managers on $platform $style $brightness',
      (tester) async {
        await openExtensionsPage(
          tester,
          brightness: brightness,
          platform: platform,
          style: style,
        );
        expect(
          find.byKey(const ValueKey('extensions-experimental-banner')),
          findsNothing,
        );
        expect(find.textContaining('暂未开放'), findsNothing);
        expect(find.text('内容源管理'), findsOneWidget);
        expect(find.text('书源插件'), findsNothing);
        await _capture(
          tester,
          'extensions-${platform.name}-${brightness.name}',
        );

        for (final (title, page, action) in [
          ('内容源插件', PluginManagerPage, '导入 ZIP'),
          ('Legado 书源', LegadoSourceManagerPage, '剪贴板导入'),
          ('核心库', CoreLibraryPage, '导入核心库'),
        ]) {
          await tap(tester, title);
          expect(find.byType(page), findsOneWidget);
          expect(find.text(action).hitTestable(), findsOneWidget);
          Navigator.of(tester.element(find.byType(page))).pop();
          await tester.pumpAndSettle();
          expect(find.text(title), findsOneWidget);
        }
        expect(manager.imports, 0);
        expect(manager.restores, 0);
      },
    );
  }

  testWidgets(
    'iOS can inspect the bundled core without import or restore actions',
    (tester) async {
      await openExtensionsPage(tester, platform: TargetPlatform.iOS);
      await tap(tester, '核心库');
      expect(find.text('当前核心'), findsOneWidget);
      expect(find.text('导入核心库'), findsNothing);
      expect(find.text('恢复内置核心'), findsNothing);
      expect(find.textContaining('不支持导入'), findsOneWidget);
    },
  );

  testWidgets(
    'core changes require confirmation and distinguish pending restore',
    (tester) async {
      manager.state.value = const CoreLibraryState(
        source: CoreLibrarySource.imported,
        activeSource: CoreLibrarySource.imported,
      );
      await openExtensionsPage(tester);
      await tap(tester, '核心库');
      await tap(tester, '导入核心库');
      expect(manager.imports, 0);
      await tap(tester, '取消');
      await tap(tester, '导入核心库');
      await tap(tester, '选择文件');
      expect(manager.imports, 1);
      await tap(tester, '恢复内置核心');
      await tap(tester, '取消');
      expect(manager.restores, 0);
      await tap(tester, '恢复内置核心');
      await tap(tester, '确认恢复');
      expect(manager.restores, 1);
      expect(find.text('待重启'), findsOneWidget);
      expect(find.text('已验证导入核心'), findsNothing);
      expect(find.text('下次启动将使用内置核心'), findsOneWidget);
    },
  );

  testWidgets(
    'Legado clipboard import persists disabled state across reopening',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          return {
            'text':
                '{"bookSourceUrl":"https://example.test","bookSourceName":"示例书源","enabled":true}',
          };
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await openExtensionsPage(tester);
      await tap(tester, 'Legado 书源');
      await tap(tester, '网络 URL 导入');
      await tap(tester, '取消');
      await tap(tester, '剪贴板导入');
      expect(LegadoSourceStore.instance.sources, isEmpty);
      await tap(tester, '导入 (1)');
      expect(find.text('示例书源'), findsOneWidget);
      await tap(tester, '分组');
      await tester.enterText(find.byType(TextFormField), '收藏');
      await tap(tester, '保存');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(LegadoSourceManagerPage))).pop();
      await tester.pumpAndSettle();
      LegadoSourceStore.instance.resetForTest();
      await tap(tester, 'Legado 书源');
      expect(find.text('示例书源'), findsOneWidget);
      expect(LegadoSourceStore.instance.sources.single.bookSourceGroup, '收藏');
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    },
  );
}
