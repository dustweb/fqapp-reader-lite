import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:fqapp/services/app_lock_service.dart';
import 'package:fqapp/services/android_update_platform.dart';
import 'package:fqapp/widgets/app_lock_gate.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fqapp/widgets/android_back_guard.dart';
import 'package:fqapp/widgets/root_back_coordinator.dart';
import 'package:fqapp/widgets/tablet_layout.dart';
import 'package:fqapp/services/audio_floating_routes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/main.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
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

  Widget guarded(
    Widget home, {
    required VoidCallback onExit,
    DateTime Function()? now,
    GlobalKey<NavigatorState>? navigatorKey,
  }) {
    final controller = RootBackCoordinatorController();
    return ProviderScope(
      child: MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: [controller],
        home: AndroidBackGuard(
          controller: controller,
          now: now,
          onExitApp: onExit,
          child: home,
        ),
      ),
    );
  }

  Future<void> back(WidgetTester tester) async {
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pump();
  }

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

  testWidgets(
    '桌面底栏切换后鼠标后退回到首页，保留原生窗口布局',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(520, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            navigatorKey: DesktopPlatform.navigatorKey,
            builder: (_, child) =>
                DesktopAppFrame(windowsChrome: false, child: child!),
            home: RootShell(backendStarter: () async {}),
          ),
        ),
      );
      expect(find.byKey(const Key('desktop-nav-pane')), findsNothing);
      await tester.tap(
        find.descendant(of: find.byType(ShellDock), matching: find.text('书架')),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(shellVisibleTab.value, 2);
      final mouse = await tester.startGesture(
        const Offset(200, 300),
        kind: PointerDeviceKind.mouse,
        buttons: kBackMouseButton,
      );
      await mouse.up();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(shellVisibleTab.value, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('书架预热后从首页直达我的，中间帧不展示未访问的书架', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RootShell(backendStarter: () async {})),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final shelf = find.byType(LibraryPage, skipOffstage: false);
    final prepared = tester.state(shelf);
    Finder tab(String label) =>
        find.descendant(of: find.byType(ShellDock), matching: find.text(label));
    for (final target in ['我的', '首页']) {
      await tester.tap(tab(target));
      await tester.pump();
      await tester.pump();
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byType(LibraryPage), findsNothing);
        final home = tester.getRect(find.byType(HomePage));
        final mine = tester.getRect(find.byType(MinePage));
        expect(home.right, closeTo(mine.left, 0.01));
        expect(home.right, inInclusiveRange(0, 360));
      }
      await tester.pump(const Duration(milliseconds: 50));
      expect(shellVisibleTab.value, target == '我的' ? 3 : 0);
    }
    await tester.tap(tab('书架'));
    await tester.pump();
    expect(tester.state(find.byType(LibraryPage)), same(prepared));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final waitOnHome in [true, false]) {
    testWidgets('首页冷启动后首次进入书架，等待首页空闲=$waitOnHome', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Future<void> addBook(String id) async {
        await tester.runAsync(() async {
          await ShelfStore.instance.add(
            MediaItem(
              id: id,
              title: '本地书架$id',
              kind: 'book',
              cover: '',
              author: '',
              badge: '',
              ep: '',
            ),
          );
        });
      }

      await addBook('A');
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: RootShell(backendStarter: () async {})),
        ),
      );
      final shelf = find.byType(LibraryPage, skipOffstage: false);
      expect(shelf, findsNothing);
      if (waitOnHome) {
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(shelf, findsOneWidget);
        expect(tester.widget<LibraryPage>(shelf).prepareLocalRecords, isTrue);
        expect(find.byType(LibraryPage), findsNothing);
        expect(find.text('本地书架A', skipOffstage: false), findsNothing);
        // 隐藏期间写入也要在首次显示时读到。
        await addBook('B');
        await tester.pump();
      }
      expect(shellVisibleTab.value, 0);
      expect(
        find.byKey(const ValueKey('root-tab-1'), skipOffstage: false),
        findsNothing,
      );
      final before = waitOnHome ? tester.state(shelf) : null;
      await tester.tap(
        find.descendant(of: find.byType(ShellDock), matching: find.text('书架')),
      );
      await tester.pump();
      if (waitOnHome) {
        expect(tester.state(shelf), same(before));
        expect(find.text('本地书架B'), findsWidgets);
      }
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(shellVisibleTab.value, 2);
      expect(find.text('本地书架A'), findsWidgets);
      expect(tester.widget<LibraryPage>(shelf).prepareLocalRecords, waitOnHome);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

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
    var exits = 0;
    await tester.pumpWidget(
      guarded(
        RootShell(backendStarter: () async {}),
        onExit: () => exits++,
        now: tester.binding.clock.now,
      ),
    );
    await tester.pump();
    expect(find.byType(ShellDock), findsOneWidget);
    await back(tester);
    await tester.longPress(find.text('批量管理测试').first);
    await tester.pump();
    expect(find.byType(ShellDock), findsNothing);
    await tester.tap(find.byKey(const Key('shelf-edit-done')));
    await tester.pump();
    expect(find.byType(ShellDock), findsOneWidget);
    await back(tester);
    expect(exits, 0);
    await tester.longPress(find.text('批量管理测试').first);
    await tester.pump();
    await back(tester);
    expect(find.byType(ShellDock), findsOneWidget);
    await back(tester);
    expect(exits, 0);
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
              takeReturnedInstall: () async => null,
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

  for (final (locked, delayed, relock, description) in [
    (false, false, false, '授权重建优先于自动续读，后端尚未就绪时也只安装一次'),
    (true, false, false, '授权重建后应用锁解锁前不安装，解锁后可手动安装原包'),
    (true, false, true, '验包中重新上锁时撤销原请求，解锁后手动重试同一文件'),
    (false, true, false, '授权结果延迟到达时，等返回首页再显示手动安装按钮'),
  ]) {
    testWidgets(description, (tester) async {
      SharedPreferences.setMockInitialValues({
        'android_update_on_start': false,
      });
      StartupPreferences.instance.autoOpenLastRead.value = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final messenger = tester.binding.defaultBinaryMessenger;
      if (locked) {
        String? credential;
        const storage = MethodChannel('fqapp/secure_keys');
        messenger.setMockMethodCallHandler(storage, (call) async {
          if (call.method == 'read') return credential;
          credential = call.arguments['value'];
          return null;
        });
        final lock = AppLockService.instance;
        addTearDown(() async {
          credential = null;
          await lock.load(retry: true);
          messenger.setMockMethodCallHandler(storage, null);
        });
        await tester.runAsync(
          () => lock.enable(passcode: '123456', confirmation: '123456'),
        );
        expect(lock.isEnabled, isTrue);
      }
      final digest = 'a' * 64;
      final apk = <String, Object>{
        'path': '/cache/apk-updates/$digest.apk',
        'sha256': digest,
        'version': '1.0.209',
        'code': 225,
        'bytes': 12345,
        'preview': true,
        'abi': 'arm64-v8a',
      };
      final returned = Completer<void>();
      if (!delayed) returned.complete();
      var reads = 0;
      final pending = Completer<bool>();
      final requests = <int>[];
      final cancellations = <int>[];
      var installs = 0;
      var launches = 0;
      const update = MethodChannel('fqapp/android_update');
      messenger.setMockMethodCallHandler(update, (call) async {
        if (call.method == 'takeReturnedInstall') {
          reads++;
          await returned.future;
          return apk;
        }
        if (call.method == 'cancelInstall') {
          cancellations.add(call.arguments['operationId'] as int);
          return null;
        }
        expect(call.method, 'install');
        requests.add(call.arguments['operationId'] as int);
        installs++;
        for (final entry in apk.entries) {
          expect(call.arguments[entry.key], entry.value);
        }
        if (relock && installs == 1) return pending.future;
        return true;
      });
      final backend = Completer<void>();
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            builder: (_, child) => AppLockGate(child: child!),
            home: RootShell(
              backendStarter: () => backend.future,
              takeReturnedInstall: AndroidUpdatePlatform.takeReturnedInstall,
              autoOpenLastReadLauncher: (_) async {
                launches++;
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(launches, 0);
      expect(reads, 1);
      if (delayed) {
        final navigator = tester.state<NavigatorState>(
          find.byType(Navigator).first,
        );
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(builder: (_) => const Text('阅读中')),
          ),
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        returned.complete();
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('阅读中'), findsOneWidget);
        expect(find.text('安装更新'), findsNothing);
        expect(installs, 0);
        navigator.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
      }
      Future<void> unlockGate() async {
        expect(find.text('应用已锁定'), findsOneWidget);
        expect(find.text('安装更新'), findsNothing);
        await tester.enterText(
          find.byKey(const ValueKey('app-lock-pin-input')),
          '123456',
        );
        final unlock = tester.widget<FilledButton>(
          find.byKey(const ValueKey('app-lock-unlock')),
        );
        // The real verifier runs in an isolate. Await the button callback
        // outside the fake clock before advancing the next frame.
        await tester.runAsync(unlock.onPressed! as Future<void> Function());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      if (locked) await unlockGate();
      if (locked || delayed) {
        expect(find.text('安装更新'), findsOneWidget);
        expect(installs, 0);
        await tester.tap(find.text('安装更新'));
        await tester.pump();
      }
      expect(installs, 1);
      if (relock) {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
          await tester.pump();
        }
        expect(cancellations, [requests.single]);
        // A late native result must not open Settings over the PIN screen.
        pending.complete(false);
        await tester.pump();
        await unlockGate();
        expect(find.text('安装更新'), findsOneWidget);
        await tester.tap(find.text('安装更新'));
        await tester.pump();
        expect(requests.toSet(), hasLength(2));
      }
      backend.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('已交给系统安装器'), findsOneWidget);
      expect(launches, 0);
      expect(reads, 1);
      expect(installs, relock ? 2 : 1);
    });
  }

  testWidgets(
    'RootShell double-back-to-exit shows confirm toast on 1st back and exits on 2nd within 2s',
    (tester) async {
      var now = DateTime(2026, 12, 13, 1, 0, 0);
      var exited = 0;
      await tester.pumpWidget(
        guarded(
          RootShell(backendStarter: () async {}),
          now: () => now,
          onExit: () => exited++,
        ),
      );
      await tester.pump();

      // First Back shows the prompt without exiting.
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

  testWidgets('Android back waits for a frame and preserves queued snackbars', (
    tester,
  ) async {
    var exits = 0;
    await tester.pumpWidget(
      guarded(
        const Scaffold(body: Text('root')),
        onExit: () => exits++,
        now: tester.binding.clock.now,
      ),
    );
    final messenger = ScaffoldMessenger.of(tester.element(find.text('root')));
    messenger
      ..showSnackBar(const SnackBar(content: Text('first')))
      ..showSnackBar(const SnackBar(content: Text('second')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(await tester.binding.handlePopRoute(), isTrue);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pump();
    expect(exits, 0);
    expect(find.text('first'), findsOneWidget);
    expect(find.text('再按一次退出应用'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 2100));
    expect(find.text('再按一次退出应用'), findsNothing);
    await back(tester);
    expect(exits, 0);
    expect(find.text('再按一次退出应用'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('再按一次退出应用'), findsNothing);
    messenger.removeCurrentSnackBar();
    await tester.pump();
    expect(find.text('second'), findsOneWidget);
    await back(tester);
    expect(exits, 0);
    await back(tester);
    expect(exits, 1);
  });

  testWidgets('Android back resets when switching shelf tabs in browse mode', (
    tester,
  ) async {
    StartupPreferences.instance.defaultPage.value = StartupPage.shelf;
    var exits = 0;
    await tester.pumpWidget(
      guarded(
        RootShell(backendStarter: () async {}),
        onExit: () => exits++,
        now: tester.binding.clock.now,
      ),
    );
    await tester.pump();
    await back(tester);
    expect(find.text('再按一次退出应用'), findsOneWidget);
    await tester.tap(find.text('浏览历史').first);
    await tester.pump();
    expect(find.text('再按一次退出应用'), findsNothing);
    await back(tester);
    expect(exits, 0);
    await back(tester);
    expect(exits, 1);
  });

  testWidgets(
    'Android back protects loading, local failure and retry independently',
    (tester) async {
      var exits = 0;
      var loading = Completer<void>();
      await tester.pumpWidget(
        guarded(
          AppBootstrap(
            initializer: () => loading.future,
            child: const Scaffold(body: Text('ready')),
          ),
          onExit: () => exits++,
          now: tester.binding.clock.now,
        ),
      );
      await back(tester);
      expect(exits, 0);
      loading.completeError(StateError('offline'));
      await tester.pump();
      expect(find.text('无法读取本地数据'), findsOneWidget);
      await back(tester);
      expect(exits, 0);
      loading = Completer<void>();
      await tester.tap(find.text('重试'));
      await tester.pump();
      await back(tester);
      expect(exits, 0);
      loading.complete();
      await tester.pump();
      expect(find.text('ready'), findsOneWidget);
      await back(tester);
      expect(exits, 0);
      await back(tester);
      expect(exits, 1);
    },
  );

  testWidgets('Android back protects the backend error page and retry', (
    tester,
  ) async {
    var exits = 0;
    var attempts = 0;
    await tester.pumpWidget(
      guarded(
        RootShell(
          backendStarter: () async {
            if (attempts++ == 0) throw StateError('offline');
          },
        ),
        onExit: () => exits++,
        now: tester.binding.clock.now,
      ),
    );
    await tester.pump();
    expect(find.text('启动失败'), findsWidgets);
    await back(tester);
    expect(exits, 0);
    await tester.tap(find.text('重试'));
    await tester.pump();
    await back(tester);
    expect(exits, 0);
    await back(tester);
    expect(exits, 1);
  });

  for (final popup in [false, true]) {
    testWidgets(
      'Android back forgets old exit and ignores outgoing transition popup=$popup',
      (tester) async {
        final nav = GlobalKey<NavigatorState>();
        var exits = 0;
        await tester.pumpWidget(
          guarded(
            RootShell(backendStarter: () async {}),
            onExit: () => exits++,
            now: tester.binding.clock.now,
            navigatorKey: nav,
          ),
        );
        await tester.pump();
        await back(tester);
        await tester.pump(const Duration(milliseconds: 300));
        if (popup) {
          unawaited(
            showModalBottomSheet<void>(
              context: tester.element(find.byType(RootShell)),
              builder: (_) => const SizedBox(height: 240, child: Text('panel')),
            ),
          );
        } else {
          unawaited(
            nav.currentState!.push(
              MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
            ),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(nav.currentState!.canPop(), isTrue);
        await back(tester);
        expect(nav.currentState!.canPop(), isFalse);
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          popup ? find.text('panel') : find.byType(SettingsPage),
          findsOneWidget,
        );
        await back(tester);
        expect(exits, 0);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        await back(tester);
        expect(exits, 0);
        await back(tester);
        expect(exits, 1);
      },
    );
  }

  testWidgets('Android back resets when backgrounded or switching tabs', (
    tester,
  ) async {
    var exits = 0;
    await tester.pumpWidget(
      guarded(
        RootShell(backendStarter: () async {}),
        onExit: () => exits++,
        now: tester.binding.clock.now,
      ),
    );
    await tester.pump();
    await back(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await back(tester);
    expect(exits, 0);
    tester.widget<ShellDock>(find.byType(ShellDock)).onSelected(2);
    await tester.pump(); // Mount the shelf before the slide starts.
    await tester.pump(); // First tick.
    await tester.pump(const Duration(milliseconds: 80));
    await back(tester);
    expect(exits, 0);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(shellVisibleTab.value, 2);
    await back(tester);
    expect(exits, 0);
    await back(tester);
    expect(exits, 1);
  });

  testWidgets(
    'Android back gesture cancel and commit preserve nested navigation',
    (tester) async {
      final nav = GlobalKey<NavigatorState>();
      var exits = 0;
      await tester.pumpWidget(
        guarded(
          const Scaffold(body: Text('root')),
          navigatorKey: nav,
          onExit: () => exits++,
          now: tester.binding.clock.now,
        ),
      );
      await tester.pump();
      await back(tester);

      Future<void> gesture(bool commit) async {
        bool? accepted;
        for (final method in [
          'startBackGesture',
          'updateBackGestureProgress',
          commit ? 'commitBackGesture' : 'cancelBackGesture',
        ]) {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'flutter/backgesture',
            const StandardMethodCodec().encodeMethodCall(
              MethodCall(method, <String, dynamic>{
                'touchOffset': <double>[4, 310],
                'progress': method == 'startBackGesture' ? 0.0 : 0.72,
                'swipeEdge': 0,
              }),
            ),
            (reply) {
              if (method == 'startBackGesture' && reply != null) {
                accepted =
                    const StandardMethodCodec().decodeEnvelope(reply) as bool;
              }
            },
          );
          await tester.pump();
          if (method == 'startBackGesture') expect(accepted, isTrue);
          if (method == 'updateBackGestureProgress') {
            expect(nav.currentState!.userGestureInProgress, isTrue);
          }
        }
      }

      for (final title in ['middle', 'top']) {
        unawaited(
          nav.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(body: Text(title)),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }
      await gesture(false);
      await tester.pumpAndSettle();
      expect(find.text('top'), findsOneWidget);
      expect(nav.currentState!.userGestureInProgress, isFalse);
      await gesture(true);
      expect(nav.currentState!.canPop(), isTrue);
      // A second back must still reach the middle route during the transition.
      await back(tester);
      expect(nav.currentState!.canPop(), isFalse);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.text('root'), findsOneWidget);
      await back(tester);
      expect(exits, 0);
      await back(tester);
      expect(exits, 1);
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
