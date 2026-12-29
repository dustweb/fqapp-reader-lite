import 'dart:async';
import 'dart:io';

import 'package:animations/animations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/main.dart';
import 'package:fqapp/models/homepage_page.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/pages/text_replacement_page.dart';
import 'package:fqapp/pages/theme_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/services/tablet_preferences.dart';
import 'package:fqapp/widgets/tablet_layout.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/classic_shell_dock.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/desktop_settings_body.dart';
import 'package:fqapp/widgets/folded_page.dart';
import 'package:fqapp/widgets/settings/settings_home_list.dart';
import 'package:fqapp/widgets/shell_dock.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

/// 移动端壳层的页面容器是 Stack + Offstage：当前 tab 是唯一 offstage=false
/// 的页（替代原 LazyIndexedStack.index / PageController.page）。
int rootTab(WidgetTester tester, {bool skipOffstage = true}) {
  for (var i = 0; i < 4; i++) {
    final finder = find.byKey(
      ValueKey('root-tab-offstage-$i'),
      skipOffstage: skipOffstage,
    );
    if (finder.evaluate().isEmpty) continue;
    if (!tester.widget<Offstage>(finder).offstage) return i;
  }
  fail('no visible root tab found');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDirectory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // Isolated, empty local data. Boxes are opened outside the widget test's
    // fake-async zone so the injected AppBootstrap initializer can finish.
    hiveDirectory = await Directory.systemTemp.createTemp('fqapp-ui-nav-');
    Hive.init(hiveDirectory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    await ShelfViewStore.instance.load();
  });

  tearDown(() async {
    await Hive.close();
    if (hiveDirectory.existsSync()) {
      await hiveDirectory.delete(recursive: true);
    }
  });

  testWidgets('书源外部链接冷启动和热启动均先确认，取消后保留首页', (tester) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.defaultRouteNameTestValue =
        'legado://import/booksource?src=https%3A%2F%2Fbooks.example%2Ffirst';
    addTearDown(dispatcher.clearDefaultRouteNameTestValue);
    await pumpReaderWidget(
      tester,
      _withFakeHome(
        FqApp(initializer: _isolatedStartup, backendStarter: () async {}),
      ),
    );
    await pumpReaderAndSettle(tester);
    Future<void> cancelOffer(String origin) async {
      expect(find.text('从外部链接导入书源'), findsOneWidget);
      expect(find.textContaining(origin), findsOneWidget);
      await tester.tap(find.text('取消'));
      await pumpReaderAndSettle(tester);
      expect(find.text('从外部链接导入书源'), findsNothing);
      expect(find.byType(HomePage), findsOneWidget);
    }

    await cancelOffer('https://books.example');
    await tester.binding.handlePushRoute(
      'yuedu://booksource/importonline?src=https://second.example/books',
    );
    await pumpReaderAndSettle(tester);
    await cancelOffer('https://second.example');
  });

  testWidgets('Android Lite ignores an enabled short drama preference', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'drama_feature_enabled': true});
    final preferences = DramaFeaturePreferences.instance;
    preferences.load(await SharedPreferences.getInstance());
    await preferences.setEnabled(true);
    expect(preferences.enabled.value, isFalse);

    await pumpReaderWidget(
      tester,
      _withFakeHome(
        FqApp(initializer: _isolatedStartup, backendStarter: () async {}),
      ),
    );
    await pumpReaderAndSettle(tester);
    Finder homeTab(String label) =>
        find.descendant(of: find.byType(HomePage), matching: find.text(label));
    final dock = find.byType(ShellDock);
    expect(find.descendant(of: dock, matching: find.text('短剧')), findsNothing);
    expect(homeTab('短剧'), findsNothing);
    expect(homeTab('漫剧'), findsNothing);
    expect(homeTab('漫画'), findsNothing);
    expect(homeTab('小说'), findsWidgets);
    expect(homeTab('听书'), findsWidgets);
    expect(rootTab(tester), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨页只折叠首尾两页，立即反向切回时折线保持连续', (tester) async {
    await pumpReaderWidget(
      tester,
      _withFakeHome(
        FqApp(initializer: _isolatedStartup, backendStarter: () async {}),
      ),
    );
    await pumpReaderAndSettle(tester);
    final home = tester.state(find.byType(HomePage));
    final dock = find.byType(ShellDock);
    Finder label(String text) =>
        find.descendant(of: dock, matching: find.text(text));
    List<double> offsets() => tester
        .widgetList<FoldedPage>(find.byType(FoldedPage))
        .map((page) => page.position)
        .toList();
    await tester.tap(label('我的'));
    await tester.pump(); // Pre-mount the destination.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final mid = offsets();
    expect(mid, hasLength(2));
    expect(mid.first, inExclusiveRange(-1, 0));
    expect(mid.last - mid.first, closeTo(1, .0001));
    expect(find.byType(LibraryPage, skipOffstage: false), findsNothing);
    await tester.tap(label('首页'));
    await tester.pump();
    expect(offsets(), orderedEquals(mid));
    await pumpReaderAndSettle(tester);
    expect(offsets(), [0.0]);
    expect(rootTab(tester), 0);
    expect(tester.state(find.byType(HomePage)), same(home));
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续切换三个标签时折线保持连续，正反方向均只绘制相邻两页', (tester) async {
    await pumpReaderWidget(
      tester,
      _withFakeHome(
        FqApp(initializer: _isolatedStartup, backendStarter: () async {}),
      ),
    );
    await pumpReaderAndSettle(tester);
    final dock = find.byType(ShellDock);
    Future<void> select(String label) =>
        tester.tap(find.descendant(of: dock, matching: find.text(label)));
    Map<int, double> positions() {
      final result = <int, double>{};
      for (final tab in [0, 2, 3]) {
        final page = find.descendant(
          of: find.byKey(ValueKey('root-tab-$tab')),
          matching: find.byType(FoldedPage),
        );
        if (page.evaluate().isNotEmpty) {
          result[tab] = tester.widget<FoldedPage>(page).position;
        }
      }
      return result;
    }

    for (final label in ['书架', '我的', '首页']) {
      await select(label);
      await pumpReaderAndSettle(tester);
    }
    final shelf = tester.state(find.byType(LibraryPage, skipOffstage: false));
    for (final (start, target, label) in [(0, 3, '我的'), (3, 0, '首页')]) {
      await select('书架');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final mid = positions();
      expect(mid.keys, unorderedEquals([start, 2]));
      expect(mid[2]!.abs(), inExclusiveRange(0, 1));
      await select(label);
      await tester.pump();
      expect(tester.widget<ShellDock>(dock).selectedIndex, target);
      expect(positions(), mid);
      await tester.pump(const Duration(milliseconds: 60));
      final next = positions();
      expect(next.keys, unorderedEquals([2, target]));
      expect((next[target]! - next[2]!).abs(), closeTo(1, .0001));
      await pumpReaderAndSettle(tester);
      expect(positions(), {target: 0.0});
      expect(find.byType(FoldedPage), findsOneWidget);
    }
    expect(
      tester.state(find.byType(LibraryPage, skipOffstage: false)),
      same(shelf),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android Lite ignores saved drama access across e-ink changes', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'drama_feature_enabled': true});
    final prefs = await SharedPreferences.getInstance();
    final drama = DramaFeaturePreferences.instance;
    drama.load(prefs);
    addTearDown(() => einkModeNotifier.value = false);
    await pumpReaderWidget(
      tester,
      _withFakeHome(
        FqApp(initializer: _isolatedStartup, backendStarter: () async {}),
      ),
    );
    await pumpReaderAndSettle(tester);
    for (final value in [true, false]) {
      await setAppAppearance(mode: ThemeMode.system, eink: value);
      await pumpReaderAndSettle(tester);
      expect(DramaFeaturePreferences.visibility.value, isFalse);
      for (final label in ['短剧', '漫剧', '漫画', '看剧']) {
        expect(DramaFeaturePreferences.allowsLabel(label), isFalse);
        expect(find.text(label), findsNothing);
      }
      for (final kind in ['video', 'manju', 'manga']) {
        expect(DramaFeaturePreferences.allowsKind(kind), isFalse);
      }
      for (final label in ['小说', '听书']) {
        expect(
          find.descendant(
            of: find.byType(HomePage),
            matching: find.text(label),
          ),
          findsWidgets,
        );
      }
      expect(prefs.getBool('drama_feature_enabled'), isTrue);
      expect(rootTab(tester), 0);
    }
  });

  testWidgets('tablet navigation follows the preference and window width', (
    tester,
  ) async {
    final preferences = TabletPreferences.instance;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 768);
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    addTearDown(() {
      preferences.enabled.value = false;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await pumpReaderWidget(
      tester,
      _withFakeHome(
        FqApp(
          initializer: _isolatedStartup,
          backendStarter: () async {},
          styleStore: store,
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    final shell = tester.state(find.byType(RootShell));
    expect(find.byType(ShellDock), findsOneWidget);

    await preferences.setEnabled(true);
    await pumpReaderAndSettle(tester);
    expect(find.byType(ShellDock), findsNothing);
    final rail = find.byType(TabletNavigation);
    expect(rail, findsOneWidget);
    expect(find.descendant(of: rail, matching: find.text('短剧')), findsNothing);
    await tester.tap(find.descendant(of: rail, matching: find.text('书架')));
    await pumpReaderAndSettle(tester);
    expect(rootTab(tester), 2);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(500, 768);
    await pumpReaderAndSettle(tester);
    expect(rail, findsNothing);
    expect(find.byType(ShellDock), findsOneWidget);
    expect(rootTab(tester), 2);
    expect(identical(tester.state(find.byType(RootShell)), shell), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Expressive desktop pushes use a shared axis and respect reduced motion',
    (t) async {
      final theme = AppTheme.createTheme(
        Brightness.light,
        style: AppThemeStyle.expressive,
      ).copyWith(platform: TargetPlatform.windows);
      for (final reduce in [false, true]) {
        final key = GlobalKey<NavigatorState>();
        await t.pumpWidget(
          MaterialApp(
            navigatorKey: key,
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
              child: child!,
            ),
            home: const Scaffold(),
          ),
        );
        unawaited(
          key.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('详情页')),
            ),
          ),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        expect(
          find.byType(SharedAxisTransition),
          reduce ? findsNothing : findsWidgets,
        );
        await t.pumpAndSettle();
        expect(find.text('详情页'), findsOneWidget);
        key.currentState!.pop();
        await t.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'Expressive shell fades between tabs without replacing the page',
    (t) async {
      await t.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      addTearDown(() => t.pumpWidget(const SizedBox.shrink()));
      await pumpReaderWidget(
        t,
        _withFakeHome(
          FqApp(
            initializer: _isolatedStartup,
            backendStarter: () async {},
            styleStore: store,
          ),
        ),
      );
      await pumpReaderAndSettle(t);
      final home = t.state(find.byType(HomePage));
      await _switchStyle(t, store, AppThemeStyle.expressive);
      expect(t.state(find.byType(HomePage)), same(home));
      await t.tap(find.text('书架').hitTestable().last);
      await t.pump();
      await t.pump(); // 预挂载完成，启动切页动画。
      await t.pump(const Duration(milliseconds: 30));
      expect(find.byType(FadeThroughTransition), findsWidgets);
      final incoming = find.byKey(const ValueKey('root-tab-2'));
      expect(incoming, findsOneWidget);
      expect(incoming.hitTestable(), findsNothing);
      await t.pump(const Duration(milliseconds: 90));
      expect(incoming.hitTestable(), findsOneWidget);
      await pumpReaderAndSettle(t);
      expect(rootTab(t), 2);
      await t.tap(find.text('首页').hitTestable().last);
      await pumpReaderAndSettle(t);
      expect(t.state(find.byType(HomePage)), same(home));
      await _switchStyle(t, store, AppThemeStyle.archive);
      expect(t.state(find.byType(HomePage)), same(home));
    },
  );

  testWidgets('real shell, tabs and reader keep state across style switches', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    setSingleChapterPrefs({'reader_page_mode': 'scroll'});

    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    final backendStarts = <int>[];
    Future<void> backend() async => backendStarts.add(backendStarts.length + 1);

    resetAppUiTestDiagnostics();
    await pumpReaderWidget(
      tester,
      _withFakeHome(
        FqApp(
          initializer: _isolatedStartup,
          backendStarter: backend,
          styleStore: store,
        ),
      ),
    );
    await pumpReaderAndSettle(tester);

    expect(find.byType(RootShell), findsOneWidget);
    expect(find.byKey(const ValueKey('root-page-stack')), findsOneWidget);
    expect(backendStarts, isNotEmpty);
    expect(find.byType(HomePage), findsOneWidget);

    final rootShellState = tester.state(find.byType(RootShell));
    final stackElement = tester.element(
      find.byKey(const ValueKey('root-page-stack')),
    );
    final homeState = tester.state(find.byType(HomePage));
    final rootNavigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );

    Finder dockLabel(String label) =>
        find.descendant(of: find.byType(ShellDock), matching: find.text(label));

    expect(dockLabel('短剧'), findsNothing);
    await tester.tap(dockLabel('书架'));
    await pumpReaderAndSettle(tester);
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(rootTab(tester), 2);
    final libraryState = tester.state(find.byType(LibraryPage));

    await tester.tap(dockLabel('我的'));
    await pumpReaderAndSettle(tester);
    expect(find.byType(MinePage), findsOneWidget);
    final mineState = tester.state(find.byType(MinePage));
    final currentTab = rootTab(tester);
    expect(currentTab, 3);

    final chapterLoads = <String>[];
    Future<String> loadChapter(Chapter chapter) async {
      chapterLoads.add(chapter.itemId);
      return '${chapter.title}\n这是 ${chapter.title} 的正文。';
    }

    unawaited(
      rootNavigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ReaderPage(
            bookId: 'scope-book',
            title: '范围测试',
            chapters: _chapters,
            startIndex: 0,
            chapterLoader: loadChapter,
            readerStore: MemoryReaderStore(),
            chapterCache: MemoryChapterCache(),
          ),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.textContaining('这是 第一章 的正文。'), findsOneWidget);
    final readerState = tester.state(find.byType(ReaderPage));
    final readerRoute = ModalRoute.of(tester.element(find.byType(ReaderPage)));
    final loadsBeforeSwitch = List<String>.of(chapterLoads);
    expect(loadsBeforeSwitch, isNotEmpty);

    void expectOwnersKept(AppThemeStyle expected, String label) {
      // The reader route is opaque, so the shell below it is offstage.
      expect(
        tester.state(find.byType(RootShell, skipOffstage: false)),
        same(rootShellState),
        reason: label,
      );
      expect(
        tester.element(
          find.byKey(const ValueKey('root-page-stack'), skipOffstage: false),
        ),
        same(stackElement),
        reason: label,
      );
      expect(
        tester.state(find.byType(HomePage, skipOffstage: false)),
        same(homeState),
        reason: label,
      );
      expect(
        tester.state(find.byType(LibraryPage, skipOffstage: false)),
        same(libraryState),
        reason: label,
      );
      expect(
        tester.state(find.byType(MinePage, skipOffstage: false)),
        same(mineState),
        reason: label,
      );
      expect(rootTab(tester, skipOffstage: false), currentTab, reason: label);
      expect(
        tester.state<NavigatorState>(find.byType(Navigator).first),
        same(rootNavigator),
        reason: label,
      );
      expect(find.byType(ReaderPage), findsOneWidget, reason: label);
      expect(
        tester.state(find.byType(ReaderPage, skipOffstage: false)),
        same(readerState),
        reason: label,
      );
      expect(
        ModalRoute.of(
          tester.element(find.byType(ReaderPage, skipOffstage: false)),
        ),
        same(readerRoute),
        reason: label,
      );
      expect(chapterLoads, loadsBeforeSwitch, reason: label);
      expect(find.byType(AppUiScope), findsOneWidget, reason: label);

      // Real contexts: the shell, both visited tabs, the home tab and the
      // reader route all see the same injected scope and discrete style.
      final contexts = <String, BuildContext>{
        'RootShell': tester.element(
          find.byType(RootShell, skipOffstage: false),
        ),
        'root stack': tester.element(
          find.byKey(const ValueKey('root-page-stack'), skipOffstage: false),
        ),
        'HomePage tab': tester.element(
          find.byType(HomePage, skipOffstage: false),
        ),
        'LibraryPage tab': tester.element(
          find.byType(LibraryPage, skipOffstage: false),
        ),
        'MinePage tab': tester.element(
          find.byType(MinePage, skipOffstage: false),
        ),
        'ReaderPage': tester.element(find.byType(ReaderPage)),
      };
      for (final entry in contexts.entries) {
        _expectLiveScope(entry.value, expected, store, '$label ${entry.key}');
      }
    }

    expectOwnersKept(AppThemeStyle.archive, 'archive before switching');
    await _switchStyle(tester, store, AppThemeStyle.classic);
    expect(find.byType(ClassicShellDock, skipOffstage: false), findsOneWidget);
    expectOwnersKept(AppThemeStyle.classic, 'classic');

    await _switchStyle(tester, store, AppThemeStyle.archive);
    expectOwnersKept(AppThemeStyle.archive, 'archive again');

    rootNavigator.pop();
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.byType(MinePage), findsOneWidget);
    expect(rootTab(tester), currentTab);
    expect(dockLabel('短剧'), findsNothing);
    expect(
      tester.state<NavigatorState>(find.byType(Navigator).first),
      same(rootNavigator),
    );
    expect(tester.state(find.byType(MinePage)), same(mineState));
    _expectLiveScope(
      tester.element(find.byType(MinePage)),
      AppThemeStyle.archive,
      store,
      'tabs after returning',
    );
    // Every live-style read in this scenario went through the scope.
    expect(AppUiScope.debugFallbackReads, 0);
    expect(tester.takeException(), isNull);

    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('windows settings nested stack survives style switches', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      desktopTab.value = 0;
      DesktopPlatform.fullscreen.value = false;
      addTearDown(() {
        desktopTab.value = 0;
        DesktopPlatform.fullscreen.value = false;
      });

      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      resetAppUiTestDiagnostics();
      await pumpReaderWidget(
        tester,
        _withFakeHome(
          FqApp(
            initializer: _isolatedStartup,
            backendStarter: () async {},
            styleStore: store,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);

      expect(find.byType(DesktopAppFrame), findsOneWidget);
      final rootNavigator = DesktopPlatform.navigatorKey.currentState;
      expect(rootNavigator, isNotNull);

      await tester.tap(find.byKey(const Key('desktop-settings')));
      await pumpReaderAndSettle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(DesktopSettingsBody), findsOneWidget);
      final settingsBodyState = tester.state(find.byType(DesktopSettingsBody));

      // Open the theme page from its appearance category in the nested stack.
      final appearanceRow = find.descendant(
        of: find.byType(DesktopSettingsBody),
        matching: find.widgetWithText(SettingsCategoryRow, '外观与显示'),
      );
      expect(appearanceRow, findsOneWidget);
      await tester.tap(appearanceRow);
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('主题风格'));
      await pumpReaderAndSettle(tester);
      expect(find.byType(ThemePage), findsOneWidget);
      final themePageState = tester.state(find.byType(ThemePage));

      final nestedFinder = find.descendant(
        of: find.byType(DesktopSettingsBody),
        matching: find.byType(Navigator),
      );
      expect(nestedFinder, findsOneWidget);
      final nestedNavigator = tester.state<NavigatorState>(nestedFinder);

      // A real settings subpage pushed on the nested Navigator.
      unawaited(
        nestedNavigator.push(
          MaterialPageRoute<void>(builder: (_) => const TextReplacementPage()),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.byType(TextReplacementPage), findsOneWidget);
      final replacementState = tester.state(find.byType(TextReplacementPage));
      expect(nestedNavigator.canPop(), isTrue);

      void expectDesktopKeepers(AppThemeStyle expected, String label) {
        expect(
          tester.state(find.byType(DesktopSettingsBody)),
          same(settingsBodyState),
          reason: label,
        );
        expect(
          tester.state<NavigatorState>(
            find.descendant(
              of: find.byType(DesktopSettingsBody),
              matching: find.byType(Navigator),
            ),
          ),
          same(nestedNavigator),
          reason: label,
        );
        expect(
          tester.state(find.byType(TextReplacementPage)),
          same(replacementState),
          reason: label,
        );
        expect(nestedNavigator.canPop(), isTrue, reason: label);
        expect(
          tester.widget<SettingsCategoryRow>(appearanceRow).selected,
          isTrue,
          reason: label,
        );
        expect(
          DesktopPlatform.navigatorKey.currentState,
          same(rootNavigator),
          reason: label,
        );

        // Real desktop contexts: the frame, the two-pane settings body, its
        // nested Navigator, the pushed subpage and the selected category row.
        final contexts = <String, BuildContext>{
          'DesktopAppFrame': tester.element(find.byType(DesktopAppFrame)),
          'SettingsPage': tester.element(find.byType(SettingsPage)),
          'DesktopSettingsBody': tester.element(
            find.byType(DesktopSettingsBody),
          ),
          'nested Navigator': tester.element(nestedFinder),
          'TextReplacementPage': tester.element(
            find.byType(TextReplacementPage),
          ),
          '外观设置 row': tester.element(appearanceRow),
        };
        for (final entry in contexts.entries) {
          _expectLiveScope(entry.value, expected, store, '$label ${entry.key}');
        }
      }

      expectDesktopKeepers(AppThemeStyle.archive, 'archive before switching');
      await _switchStyle(tester, store, AppThemeStyle.classic);
      expectDesktopKeepers(AppThemeStyle.classic, 'classic');
      await _switchStyle(tester, store, AppThemeStyle.archive);
      expectDesktopKeepers(AppThemeStyle.archive, 'archive again');

      Future<void> mouseBack() async {
        final gesture = await tester.startGesture(
          const Offset(800, 400),
          kind: PointerDeviceKind.mouse,
          buttons: kBackMouseButton,
        );
        await gesture.up();
        await pumpReaderAndSettle(tester);
      }

      // Back out of the subpage: the pushed theme route and its State remain.
      await mouseBack();
      expect(find.byType(TextReplacementPage), findsNothing);
      expect(find.byType(ThemePage), findsOneWidget);
      expect(tester.state(find.byType(ThemePage)), same(themePageState));
      expect(nestedNavigator.canPop(), isTrue);
      expect(
        tester.widget<SettingsCategoryRow>(appearanceRow).selected,
        isTrue,
      );

      final create = find.byKey(const ValueKey('theme-create'));
      await tester.ensureVisible(create);
      await tester.tap(create);
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byType(SimpleDialogOption).first);
      await pumpReaderAndSettle(tester);
      final name = find.byKey(const ValueKey('theme-name'));
      await tester.enterText(name, '未保存的主题');
      await tester.pump();
      final search = find.byKey(const ValueKey('settings-search'));
      await tester.enterText(search, '字体');
      await pumpReaderAndSettle(tester);
      await mouseBack();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(find.text('放弃未保存的修改？'), findsNothing);
      expect(find.text('未保存的主题'), findsOneWidget);
      await mouseBack();
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
      await mouseBack();
      expect(find.text('放弃未保存的修改？'), findsNothing);
      expect(find.text('未保存的主题'), findsOneWidget);
      await mouseBack();
      await tester.tap(find.text('放弃修改'));
      await pumpReaderAndSettle(tester);
      expect(tester.state(find.byType(ThemePage)), same(themePageState));
      await mouseBack();
      expect(find.byType(ThemePage), findsNothing);
      expect(find.text('主题风格'), findsOneWidget);
      expect(nestedNavigator.canPop(), isFalse);
      expect(
        tester.widget<SettingsCategoryRow>(appearanceRow).selected,
        isTrue,
      );

      // Back out of settings: the desktop frame and its navigator stay.
      await mouseBack();
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.byType(DesktopAppFrame), findsOneWidget);
      expect(DesktopPlatform.navigatorKey.currentState, same(rootNavigator));
      _expectLiveScope(
        tester.element(find.byType(DesktopAppFrame)),
        AppThemeStyle.archive,
        store,
        'frame after returning',
      );
      expect(AppUiScope.debugFallbackReads, 0);
      expect(tester.takeException(), isNull);

      await pumpReaderWidget(tester, const SizedBox.shrink());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void _expectLiveScope(
  BuildContext context,
  AppThemeStyle expected,
  AppThemeStyleStore store,
  String label,
) {
  final scope = AppUiScope.maybeOf(context);
  expect(scope, isNotNull, reason: '$label: scope present');
  expect(scope!.notifier, same(store), reason: '$label: injected store');
  expect(AppUiScope.of(context), expected, reason: '$label: discrete style');
  expect(
    AppUiScope.presentationOf(context).isClassic,
    expected == AppThemeStyle.classic,
    reason: '$label: presentation',
  );
}

Future<void> _isolatedStartup() async {
  await LibraryStore.instance.init();
  await ShelfStore.instance.init();
  await ShelfGroupStore.instance.init();
  await ShelfViewStore.instance.load();
}

Widget _withFakeHome(Widget child) => ProviderScope(
  overrides: [
    homeProvider.overrideWith(
      () => HomeNotifier(
        usesLocalTabs: true,
        homepageLoader:
            ({int tabType = 2, int offset = 0, String? sessionId}) async =>
                const HomepagePage(
                  items: [],
                  cells: [],
                  nextOffset: null,
                  sessionId: null,
                ),
        searchLoader: (query, {int page = 1}) async => const [],
      ),
    ),
  ],
  child: child,
);

Future<void> _switchStyle(
  WidgetTester tester,
  AppThemeStyleStore store,
  AppThemeStyle style,
) async {
  await store.select(style);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  await pumpReaderAndSettle(tester);
}

final _chapters = [
  Chapter(itemId: 'chapter-1', title: '第一章', volumeName: '正文'),
  Chapter(itemId: 'chapter-2', title: '第二章', volumeName: '正文'),
  Chapter(itemId: 'chapter-3', title: '尾声', volumeName: '正文'),
];
