import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart'
    show M3EShapeContainer, M3EShapeKind, M3EListItem, M3ESwitch;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/pages/settings_category_page.dart';
import 'package:fqapp/services/app_locale_service.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/widgets/settings/settings_home_list.dart';

import 'support/app_ui_host.dart';

const _captureDirectory = String.fromEnvironment('SETTINGS_CAPTURE_DIR');
const _previewFont = String.fromEnvironment('SETTINGS_PREVIEW_FONT');
const _boundaryKey = Key('settings-home-preview');

Future<void> _loadFonts(WidgetTester tester) async {
  if (_captureDirectory.isEmpty) return;
  final showBanner = WidgetsApp.debugAllowBannerOverride;
  addTearDown(() => WidgetsApp.debugAllowBannerOverride = showBanner);
  WidgetsApp.debugAllowBannerOverride = false;
  final disableShadows = debugDisableShadows;
  addTearDown(() => debugDisableShadows = disableShadows);
  debugDisableShadows = false;
  await tester.runAsync(() async {
    final bytes = await File(_previewFont).readAsBytes();
    for (final family in ['Roboto', 'Segoe UI']) {
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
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
    final image = await boundary.toImage(pixelRatio: 1.5);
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppLocaleService.instance.resetForTest();
    DramaFeaturePreferences.instance.enabled.value = true;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    AppLocaleService.instance.resetForTest();
    DramaFeaturePreferences.instance.enabled.value = true;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;
  });

  Future<void> pumpPreview(
    WidgetTester tester, {
    required AppThemeStyle style,
    required Brightness brightness,
    required Size size,
    TargetPlatform platform = TargetPlatform.android,
    Locale? locale,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    themeModeNotifier.value = brightness == Brightness.dark
        ? ThemeMode.dark
        : ThemeMode.light;
    AppThemeStyleStore.instance.value = style;
    final store = AppThemeStyleStore()..value = style;
    addTearDown(store.dispose);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await _loadFonts(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundaryKey,
        child: AppUiHost(
          store: store,
          brightness: brightness,
          home: Localizations(
            locale: locale ?? const Locale('zh', 'CN'),
            delegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            child: const SettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('expressive category shapes fit both palettes and desktop', (
    tester,
  ) async {
    for (final desktop in [false, true]) {
      for (final brightness in Brightness.values) {
        await pumpPreview(
          tester,
          style: AppThemeStyle.expressive,
          brightness: brightness,
          size: desktop ? const Size(1280, 800) : const Size(390, 844),
          platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
        );
        if (desktop) {
          final pane = tester.getRect(find.byType(SettingsCategoryPage));
          final sidebar = tester.getRect(find.byType(SettingsHomeList));
          expect(pane.width, lessThanOrEqualTo(840));
          expect(sidebar.width, inInclusiveRange(260, 288));
          expect(pane.center.dx, closeTo((1280 + sidebar.right + 1) / 2, 1));
        } else {
          expect(find.byType(M3EListItem), findsNWidgets(8));
        }
        final icons = find.byType(M3EShapeContainer);
        // Windows also exposes the diagnostics log category.
        expect(icons, findsNWidgets(desktop ? 9 : 8));
        if (desktop) {
          expect(
            find.byKey(const ValueKey("settings-entry-运行日志")),
            findsOneWidget,
          );
        }

        for (final glyph in [
          Icons.auto_stories_rounded,
          Icons.headphones_rounded,
          Icons.play_arrow_rounded,
        ]) {
          expect(
            find.descendant(of: icons, matching: find.byIcon(glyph)),
            findsOneWidget,
          );
        }
        for (final element in icons.evaluate()) {
          final shape = element.widget as M3EShapeContainer;
          expect(shape.kind, M3EShapeKind.cookie9Sided);
          final background = shape.color!.computeLuminance();
          final symbols = find.descendant(
            of: find.byWidget(shape),
            matching: find.byType(Icon),
          );
          for (final symbol in tester.widgetList<Icon>(symbols)) {
            final foreground = symbol.color!.computeLuminance();
            final ratio = (foreground + 0.05) / (background + 0.05);
            expect(
              ratio < 1 ? 1 / ratio : ratio,
              greaterThanOrEqualTo(3.0),
              reason: '${symbol.icon} on ${shape.kind} in $brightness',
            );
          }
        }
        expect(tester.takeException(), isNull);
        await _capture(
          tester,
          'expressive-${desktop ? "desktop" : "phone"}-${brightness.name}',
        );
      }
    }
  });

  testWidgets('mobile classic home fits 8 grouped entries in light and dark', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await pumpPreview(
        tester,
        style: AppThemeStyle.classic,
        brightness: brightness,
        size: const Size(390, 844),
      );
      expect(find.byType(SettingsCategoryRow), findsNWidgets(8));
      expect(find.text('偏好设置'), findsOneWidget);
      expect(find.text('数据与扩展'), findsOneWidget);
      expect(find.text('内容源与扩展'), findsOneWidget);
      expect(find.text('同步设置'), findsNothing);
      expect(find.text('短剧设置'), findsNothing);
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'settings-home-classic-${brightness == Brightness.dark ? 'dark' : 'light'}',
      );
    }
  });

  testWidgets('mobile minimal and archive home render grouped 8 entries', (
    tester,
  ) async {
    for (final style in [AppThemeStyle.minimal, AppThemeStyle.archive]) {
      await pumpPreview(
        tester,
        style: style,
        brightness: Brightness.light,
        size: const Size(390, 844),
      );
      expect(find.byType(SettingsCategoryRow), findsNWidgets(8));
      expect(find.text('偏好设置'), findsOneWidget);
      expect(find.text('数据与扩展'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(tester, 'settings-home-${style.name}-light');
    }
  });

  testWidgets('Windows two-pane sidebar displays all 9 entries without scroll', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await pumpPreview(
        tester,
        style: AppThemeStyle.classic,
        brightness: brightness,
        size: const Size(1280, 800),
        platform: TargetPlatform.windows,
      );
      expect(find.byType(SettingsCategoryRow), findsNWidgets(9));
      expect(
        find.byKey(const ValueKey('settings-entry-运行日志')).hitTestable(),
        findsOneWidget,
      );
      final aboutEntry = find.byKey(const ValueKey('settings-entry-关于'));
      expect(aboutEntry.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(aboutEntry).dy, lessThanOrEqualTo(800));
      expect(find.text('主题与语言'), findsOneWidget);
      expect(find.text('显示与布局'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'settings-home-windows-${brightness == Brightness.dark ? 'dark' : 'light'}',
      );
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'Expressive reading controls and collapsible toolbar $brightness',
      (tester) async {
        await pumpPreview(
          tester,
          style: AppThemeStyle.expressive,
          brightness: brightness,
          size: const Size(390, 800),
        );
        final field = find.byKey(const ValueKey('settings-search'));
        final expanded = tester.getTopLeft(field).dy;
        expect(find.byType(SliverAppBar), findsOneWidget);
        await tester.dragFrom(const Offset(180, 620), const Offset(0, -196));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(field).dy, lessThan(expanded - 20));
        expect(field.hitTestable(), findsOneWidget);
        await _capture(tester, 'collapsed-${brightness.name}');
        final entry = find.byKey(const ValueKey('settings-entry-阅读设置'));
        final press = await tester.startGesture(tester.getCenter(entry));
        await tester.pump(const Duration(milliseconds: 140));
        await tester.pump(const Duration(milliseconds: 100));
        final scales = tester.widgetList<AnimatedScale>(
          find.descendant(of: entry, matching: find.byType(AnimatedScale)),
        );
        expect(scales.any((scale) => scale.scale < 1), isTrue);
        await press.up();
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.auto_stories_rounded), findsOneWidget);
        expect(find.byType(M3EShapeContainer), findsNothing);
        expect(find.byType(M3ESwitch), findsWidgets);
        for (final toggle in tester.widgetList<M3ESwitch>(
          find.byType(M3ESwitch),
        )) {
          expect((toggle.selectedIcon as Icon).icon, Icons.check_rounded);
          expect((toggle.unselectedIcon as Icon).icon, Icons.close_rounded);
        }
        final shelf = find.text('书架直接阅读');
        expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
        expect(find.text('首页与搜索直接阅读'), findsOneWidget);
        expect(Theme.of(tester.element(shelf)).brightness, brightness);
        await _capture(tester, 'reading-${brightness.name}');
        final prefs = BookOpenPreferences.instance;
        final previous = prefs.shelfDirectReader.value;
        addTearDown(() => prefs.setShelfDirectReader(previous));
        BorderRadius segmentRadius() {
          final surfaces = tester.widgetList<Material>(
            find.ancestor(of: shelf, matching: find.byType(Material)),
          );
          final shape = surfaces
              .map((widget) => widget.shape)
              .whereType<RoundedRectangleBorder>()
              .first;
          return shape.borderRadius.resolve(TextDirection.ltr);
        }

        final idle = segmentRadius();
        final held = await tester.startGesture(tester.getCenter(shelf));
        await tester.pump(const Duration(milliseconds: 140));
        await tester.pump(const Duration(milliseconds: 150));
        expect(segmentRadius().topLeft.x, greaterThan(idle.topLeft.x));
        await held.up();
        await tester.pumpAndSettle();
        expect(segmentRadius(), idle);
        final storage = await SharedPreferences.getInstance();
        expect(storage.getBool(BookOpenPreferences.shelfKey), !previous);
        await tester.tap(find.byType(M3ESwitch).first);
        await tester.pumpAndSettle();
        expect(storage.getBool(BookOpenPreferences.shelfKey), previous);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Expressive search starts at the first match without losing focus',
    (tester) async {
      await pumpPreview(
        tester,
        style: AppThemeStyle.expressive,
        brightness: Brightness.light,
        size: const Size(360, 560),
      );
      final field = find.byKey(const ValueKey('settings-search'));
      final fieldState = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      final viewport = tester.widget<CustomScrollView>(
        find.ancestor(of: field, matching: find.byType(CustomScrollView)).first,
      );
      final scroll = viewport.controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(100));
      await tester.enterText(field, '书');
      await tester.pumpAndSettle();
      final matches = find.byType(M3EListItem);
      expect(matches.evaluate().length, greaterThan(3));
      expect(
        tester.getTopLeft(matches.first).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(field).dy),
      );
      expect(fieldState.widget.focusNode.hasFocus, isTrue);

      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      tester.testTextInput.enterText('主题');
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
      expect(fieldState.widget.focusNode.hasFocus, isTrue);
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(fieldState),
      );

      for (final (query, target) in [
        ('灵动', '主题风格'),
        ('Material', '主题风格'),
        ('M3E', '主题风格'),
        ('动态取色', '外观定制'),
      ]) {
        tester.testTextInput.enterText(query);
        await tester.pumpAndSettle();
        expect(find.text(target), findsOneWidget, reason: query);
      }
    },
  );

  testWidgets(
    'Expressive category announces each live value once with its tap action',
    (tester) async {
      await pumpPreview(
        tester,
        style: AppThemeStyle.expressive,
        brightness: Brightness.light,
        size: const Size(390, 980),
      );

      void expectStatus(String title, String status) {
        final row = find.bySemanticsLabel(RegExp(title));
        expect(row, findsOneWidget);
        final data = tester.getSemantics(row).getSemanticsData();
        expect(data.value, status);
        expect(data.label, isNot(contains(status)));
        expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
      }

      expectStatus('外观与显示', '浅色 · 灵动');
      expectStatus('数据与同步', '同步已关闭');
      themeModeNotifier.value = ThemeMode.dark;
      await tester.pumpAndSettle();
      expectStatus('外观与显示', '深色 · 灵动');
    },
  );

  testWidgets(
    'Expressive settings search reveals a late result below the toolbar',
    (tester) async {
      await pumpPreview(
        tester,
        style: AppThemeStyle.expressive,
        brightness: Brightness.light,
        size: const Size(360, 600),
      );
      await tester.enterText(
        find.byKey(const ValueKey('settings-search')),
        '书架显示未读章数',
      );
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(find.byType(M3EListItem)));
      await tester.pumpAndSettle();
      final found = find.text('显示未读章数');
      expect(found.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(found).dy, greaterThanOrEqualTo(56));
      expect(find.byIcon(Icons.mark_unread_chat_alt_rounded), findsOneWidget);
      double highlightAlpha() {
        final backgrounds = tester.widgetList<AnimatedContainer>(
          find.ancestor(of: found, matching: find.byType(AnimatedContainer)),
        );
        final highlight = backgrounds.firstWhere(
          (widget) =>
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).color != null,
        );
        return (highlight.decoration as BoxDecoration).color!.a;
      }

      expect(highlightAlpha(), greaterThan(0));
      await _capture(tester, 'search-result');
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.pumpAndSettle();
      expect(highlightAlpha(), 0);
      expect(found.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'Expressive narrow layout supports enlarged text and search focus',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.35;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpPreview(
        tester,
        style: AppThemeStyle.expressive,
        brightness: Brightness.light,
        size: const Size(320, 720),
      );
      final field = find.byKey(const ValueKey('settings-search'));
      expect(find.text('浅色 · 灵动'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(tester, 'large-text');
      final initialWidth = tester.getSize(field).width;
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(tester.getSize(field).width, greaterThan(initialWidth));
      await tester.enterText(field, '书架点书直接进入阅读');
      await tester.pumpAndSettle();
      expect(find.text('书架直接阅读'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Expressive grouped settings open the selected category', (
    tester,
  ) async {
    await pumpPreview(
      tester,
      style: AppThemeStyle.expressive,
      brightness: Brightness.light,
      size: const Size(360, 800),
    );
    // M3EList handles taps on a surface above the item content.
    final row = find.byKey(const ValueKey('settings-entry-通用与安全'));
    await tester.tapAt(tester.getCenter(row));
    await tester.pumpAndSettle();
    expect(find.text('启动与交互'), findsOneWidget);
    expect(find.text('隐私与安全'), findsOneWidget);
  });

  testWidgets('Android exposes screen capture protection while iOS hides it', (
    tester,
  ) async {
    await pumpPreview(
      tester,
      style: AppThemeStyle.classic,
      brightness: Brightness.light,
      size: const Size(390, 844),
      platform: TargetPlatform.android,
    );
    await tester.tap(find.byKey(const ValueKey('settings-entry-通用与安全')));
    await tester.pumpAndSettle();
    expect(find.text('启动与交互'), findsOneWidget);
    expect(find.text('隐私与安全'), findsOneWidget);
    expect(find.text('截图与录屏保护'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await pumpPreview(
      tester,
      style: AppThemeStyle.classic,
      brightness: Brightness.light,
      size: const Size(390, 844),
      platform: TargetPlatform.iOS,
    );
    await tester.tap(find.byKey(const ValueKey('settings-entry-通用与安全')));
    await tester.pumpAndSettle();
    expect(find.text('应用锁'), findsOneWidget);
    expect(find.text('截图与录屏保护'), findsNothing);
  });

  testWidgets('English locale renders all 8 localized settings titles', (
    tester,
  ) async {
    await pumpPreview(
      tester,
      style: AppThemeStyle.classic,
      brightness: Brightness.light,
      size: const Size(390, 844),
      locale: const Locale('en', 'US'),
    );
    for (final title in [
      'Appearance & Display',
      'Reading',
      'Listening & Drama',
      'General & Security',
      'Data & Sync',
      'Content Sources & Extensions',
      'Network & Services',
      'About',
    ]) {
      expect(find.widgetWithText(SettingsCategoryRow, title), findsOneWidget);
    }
    expect(find.text('Preferences'), findsOneWidget);
    expect(find.text('Data & Extensions'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
