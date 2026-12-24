import 'package:fqapp/widgets/tablet_layout.dart';
import 'package:fqapp/services/audio_floating_routes.dart';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/main.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/services/shell_visibility.dart';
import 'package:fqapp/services/startup_preferences.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pump_until.dart';

void main() {
  late Directory hiveDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    hiveDir = await Directory.systemTemp.createTemp('p0-startup-nav-');
    Hive.init(hiveDir.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    await ShelfViewStore.instance.load();
    DramaFeaturePreferences.instance.enabled.value = true;
    StartupPreferences.instance.resetForTest();
    resetShellVisibility();
  });

  tearDown(() async {
    DramaFeaturePreferences.instance.enabled.value = true;
    StartupPreferences.instance.resetForTest();
    resetShellVisibility();
    await Hive.close();
    if (await hiveDir.exists()) {
      await hiveDir.delete(recursive: true);
    }
  });

  testWidgets(
    'hiding the current page falls back to shelf and keeps it mounted on reorder',
    (t) async {
      await t.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: RootShell(backendStarter: () async {})),
        ),
      );
      await t.pump();
      final store = ShellLayoutStore.instance;
      await store.save(const ShellLayout(hidden: {ShellTab.home}));
      await t.pump();
      expect(shellVisibleTab.value, 2);
      final state = t.state(find.byType(LibraryPage));
      await store.save(
        const ShellLayout(
          order: [
            ShellTab.profile,
            ShellTab.home,
            ShellTab.shelf,
            ShellTab.drama,
          ],
        ),
      );
      await t.pump();
      expect(t.state(find.byType(LibraryPage)), same(state));
      expect(shellVisibleTab.value, 2);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'custom order keeps shelf identity and protects hidden home on startup',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'shell_layout_v1':
            '{"order":["profile","shelf","home","drama"],"hidden":["home","drama"]}',
      });
      StartupPreferences.instance.load(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: RootShell(backendStarter: () async {})),
        ),
      );
      await tester.pump();
      expect(shellVisibleTab.value, 2);
      expect(find.byType(LibraryPage), findsOneWidget);
      Finder label(String name) => find.descendant(
        of: find.byType(ShellDock),
        matching: find.text(name),
      );
      expect(label('首页'), findsNothing);
      expect(label('短剧'), findsNothing);
      expect(
        tester.getCenter(label('我的')).dx,
        lessThan(tester.getCenter(label('书架')).dx),
      );
      await tester.tap(label('我的'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(shellVisibleTab.value, 3);
      await tester.tap(label('书架'));
      await tester.pump();
      expect(shellVisibleTab.value, 2);
    },
  );

  group('StartupPreferences', () {
    test(
      'defaults, persistence, and legacy/malformed preference tolerance',
      () async {
        expect(StartupPreferences.instance.defaultPage.value, StartupPage.home);
        expect(StartupPreferences.instance.autoOpenLastRead.value, isFalse);

        await StartupPreferences.instance.setDefaultPage(StartupPage.shelf);
        await StartupPreferences.instance.setAutoOpenLastRead(true);
        expect(
          StartupPreferences.instance.defaultPage.value,
          StartupPage.shelf,
        );
        expect(StartupPreferences.instance.autoOpenLastRead.value, isTrue);

        StartupPreferences.instance.resetForTest();
        final sp = await SharedPreferences.getInstance();
        StartupPreferences.instance.load(sp);
        expect(
          StartupPreferences.instance.defaultPage.value,
          StartupPage.shelf,
        );
        expect(StartupPreferences.instance.autoOpenLastRead.value, isTrue);

        // Wrong-typed / unknown values never throw and fall back safely.
        SharedPreferences.setMockInitialValues({
          StartupPreferences.defaultPageKey: ['corrupt'],
          StartupPreferences.autoOpenLastReadKey: 'not-a-bool',
        });
        final badSp = await SharedPreferences.getInstance();
        StartupPreferences.instance.load(badSp);
        expect(StartupPreferences.instance.defaultPage.value, StartupPage.home);
        expect(StartupPreferences.instance.autoOpenLastRead.value, isFalse);
      },
    );

    test('falls back to bookshelf when configured startup page is hidden', () {
      StartupPreferences.instance.defaultPage.value = StartupPage.drama;
      DramaFeaturePreferences.instance.enabled.value = true;
      expect(
        StartupPreferences.instance.resolveDefaultPage(),
        StartupPage.drama,
      );

      // When drama entry is hidden, must fall back to shelf (书架, tab 2).
      DramaFeaturePreferences.instance.enabled.value = false;
      expect(
        StartupPreferences.instance.resolveDefaultPage(),
        StartupPage.shelf,
      );

      // Custom hidden entry check also falls back to shelf.
      expect(
        StartupPreferences.instance.resolveDefaultPage(
          preferred: StartupPage.home,
          isEntryVisible: (_) => false,
        ),
        StartupPage.shelf,
      );
    });
  });

  testWidgets('墨水屏冷启动回退书架，保留上次选择的短剧启动页', (tester) async {
    final startup = StartupPreferences.instance;
    await startup.setDefaultPage(StartupPage.drama);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(einkModeKey, true);
    addTearDown(() => einkModeNotifier.value = false);
    DramaFeaturePreferences.instance.load(prefs);
    startup.load(prefs);
    einkModeNotifier.value = prefs.getBool(einkModeKey)!;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RootShell(backendStarter: () async {})),
      ),
    );
    await tester.pump();
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(shellVisibleTab.value, StartupPage.shelf.tabIndex);
    expect(startup.defaultPage.value, StartupPage.drama);
    einkModeNotifier.value = false;
    await tester.pump();
    expect(startup.resolveDefaultPage(), StartupPage.drama);
    expect(shellVisibleTab.value, StartupPage.shelf.tabIndex);
  });

  testWidgets('长按书架时批量操作替换手机底部导航，完成后恢复', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    StartupPreferences.instance.defaultPage.value = StartupPage.shelf;
    await tester.runAsync(() async {
      await ShelfStore.instance.add(
        MediaItem(
          id: 'selection',
          title: '批量管理测试',
          kind: 'book',
          cover: '',
          author: '',
          badge: '',
          ep: '',
        ),
      );
    });
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RootShell(backendStarter: () async {})),
      ),
    );
    await tester.pump();
    expect(find.byType(ShellDock), findsOneWidget);
    await tester.longPress(find.text('批量管理测试').first);
    await tester.pump();
    expect(find.byType(ShellDock), findsNothing);
    await tester.tap(find.byKey(const Key('shelf-edit-done')));
    await tester.pump();
    expect(find.byType(ShellDock), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('RootShell starts on configured default page (shelf)', (
    tester,
  ) async {
    StartupPreferences.instance.defaultPage.value = StartupPage.shelf;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RootShell(backendStarter: () async {})),
      ),
    );
    await tester.pump();
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(shellVisibleTab.value, StartupPage.shelf.tabIndex);
  });

  testWidgets(
    'RootShell falls back to bookshelf when startup page points to hidden drama entry',
    (tester) async {
      StartupPreferences.instance.defaultPage.value = StartupPage.drama;
      DramaFeaturePreferences.instance.enabled.value = false;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: RootShell(backendStarter: () async {})),
        ),
      );
      await tester.pump();
      expect(find.byType(LibraryPage), findsOneWidget);
      expect(shellVisibleTab.value, StartupPage.shelf.tabIndex);
    },
  );

  testWidgets(
    'RootShell auto-opens last read once on cold start when enabled',
    (tester) async {
      StartupPreferences.instance.autoOpenLastRead.value = true;
      var launchCount = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: RootShell(
              backendStarter: () async {},
              autoOpenLastReadLauncher: (context) async {
                launchCount++;
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(body: Text('已打开上次阅读')),
                  ),
                );
                return true;
              },
            ),
          ),
        ),
      );
      await pumpUntilFound(tester, find.text('已打开上次阅读'));
      expect(launchCount, 1);
      expect(find.text('已打开上次阅读'), findsOneWidget);

      // Popping back to RootShell must NOT re-trigger auto-open.
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('已打开上次阅读'), findsNothing);
      expect(launchCount, 1);
    },
  );

  testWidgets(
    'RootShell double-back-to-exit shows confirm toast on 1st back and exits on 2nd within 2s',
    (tester) async {
      var now = DateTime(2026, 12, 13, 1, 0, 0);
      var exited = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: RootShell(
              backendStarter: () async {},
              now: () => now,
              onExitApp: () => exited++,
            ),
          ),
        ),
      );
      await tester.pump();

      // 1st Back press -> shows anti-accidental-exit SnackBar, does NOT exit.
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exited, 0);
      expect(find.text('再按一次退出应用'), findsOneWidget);

      // 2nd Back press after >2s window -> resets timer, does NOT exit.
      now = now.add(const Duration(seconds: 3));
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exited, 0);
      expect(find.text('再按一次退出应用'), findsOneWidget);

      // 3rd Back press within 2s -> exits cleanly.
      now = now.add(const Duration(milliseconds: 900));
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exited, 1);
    },
  );

  testWidgets(
    'SettingsPage exposes startup default page and auto-open last read in 通用与安全',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('通用与安全'));
      await tester.pumpAndSettle();

      expect(find.text('启动默认页'), findsOneWidget);
      expect(find.text('启动时自动打开上次阅读'), findsOneWidget);

      // Selecting drama then disabling drama updates displayed startup page to 书架.
      await StartupPreferences.instance.setDefaultPage(StartupPage.drama);
      await tester.pump();
      expect(find.text('短剧'), findsWidgets);

      DramaFeaturePreferences.instance.enabled.value = false;
      await tester.pump();
      expect(find.text('书架'), findsOneWidget);
    },
  );

  testWidgets('root audio clearance follows the dock gap', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    final rail = ValueNotifier(true);
    addTearDown(rail.dispose);
    final routes = AudioFloatingRoutes(defaultBottomInset: 72);
    addTearDown(routes.dispose);
    await t.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          navigatorObservers: [routes],
          builder: (context, child) =>
              AudioFloatingRouteScope(routes: routes, child: child!),
          home: TabletLayout(
            preference: rail,
            child: RootShell(backendStarter: () async {}),
          ),
        ),
      ),
    );
    for (final gap in [0.0, 40.0]) {
      await ShellLayoutStore.instance.save(ShellLayout(bottomInset: gap));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(routes.bottomInset, 72 + gap);
      final top = t.getTopLeft(find.byType(ShellDock)).dy;
      expect(844 - routes.bottomInset - 18, lessThanOrEqualTo(top));
    }
    t.view.physicalSize = const Size(1024, 844);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(TabletNavigation), findsOneWidget);
    expect(routes.bottomInset, 0);
    t.view.physicalSize = const Size(390, 844);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(routes.bottomInset, 112);
  });

  testWidgets(
    'explicit fallback selection survives restoring home and restarting',
    (t) async {
      final startup = StartupPreferences.instance;
      final layout = ShellLayoutStore.instance;
      await layout.save(const ShellLayout(hidden: {ShellTab.home}));
      await t.pumpWidget(const MaterialApp(home: SettingsPage()));
      await t.pumpAndSettle();
      await t.tap(find.text('通用与安全'));
      await t.pumpAndSettle();
      expect(find.text('书架'), findsOneWidget);
      expect(startup.defaultPage.value, StartupPage.home);
      await t.tap(find.text('启动默认页'));
      await t.pumpAndSettle();
      await t.tap(find.text('书架').last);
      await t.pumpAndSettle();
      await layout.save(const ShellLayout());
      startup.load(await SharedPreferences.getInstance());
      expect(startup.defaultPage.value, StartupPage.shelf);
      expect(startup.resolveDefaultPage(), StartupPage.shelf);
    },
  );
}
