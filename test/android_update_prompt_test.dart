import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/android_apk_download.dart';
import 'package:fqapp/services/android_download_progress.dart';
import 'package:fqapp/services/android_update_check.dart';
import 'package:fqapp/services/android_update_platform.dart';
import 'package:fqapp/services/android_update_preferences.dart';
import 'package:fqapp/services/app_update_models.dart';
import 'package:fqapp/services/app_lock_service.dart';
import 'package:fqapp/services/android_update_journal.dart';
import 'package:fqapp/widgets/app_lock_gate.dart';
import 'package:fqapp/widgets/android_update_tools.dart';
import 'package:fqapp/widgets/android_update_dialog.dart';
import 'package:fqapp/widgets/settings/android_update_settings.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

AndroidUpdateResult available(String digest) => AndroidUpdateResult(
  UpdateStatus.available,
  target: '1.0.209',
  apk: AndroidApk(
    direct: 'https://example.invalid/app.apk',
    digest: digest,
    bytes: 1024,
    version: '1.0.209',
    code: 225,
    abi: 'arm64-v8a',
  ),
);

class _Locked extends AppLockService {
  @override
  AppLockStatus get status => AppLockStatus.enabled;
  @override
  Future<bool> verify(String passcode) async => passcode == '123456';
}

class _Check extends AndroidUpdateCheck {
  _Check({super.channel = 'release'});
  final calls = <(bool, bool)>[];
  Future<AndroidUpdateResult> next = Future.value(available('a' * 64));

  @override
  Future<AndroidUpdateResult> check(bool preview, {bool direct = false}) {
    calls.add((preview, direct));
    return next;
  }
}

class _PendingDownload extends Fake implements AndroidApkDownload {
  final pending = Completer<File>();
  final requests = <AndroidApk>[];
  final routes = <bool>[];

  @override
  Future<File> download(
    AndroidApk apk, {
    required void Function(double) progress,
    bool direct = false,
  }) {
    requests.add(apk);
    routes.add(direct);
    progress(0.5);
    return pending.future;
  }

  @override
  void cancel() {}
}

class _DelayedPreferences extends InMemorySharedPreferencesStore {
  _DelayedPreferences() : super.empty();

  final firstWrite = Completer<bool>();
  int writes = 0;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key.contains('android_update_schedule_') ||
        key.contains('android_update_last_')) {
      return super.setValue(type, key, value);
    }
    if (++writes == 1 && !await firstWrite.future) {
      await super.setValue(type, key, value);
      return false;
    }
    return super.setValue(type, key, value);
  }
}

class _SlowSchedule extends InMemorySharedPreferencesStore {
  _SlowSchedule() : super.empty();
  final finish = Completer<void>();
  int writes = 0;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key.contains('android_update_schedule_')) {
      writes++;
      await finish.future;
    }
    return super.setValue(type, key, value);
  }
}

class _FailedRemove extends InMemorySharedPreferencesStore {
  _FailedRemove() : super.empty();

  @override
  Future<bool> remove(String key) async {
    if (key.endsWith('android_update_ignored_release')) {
      // Android commits to native memory before disk I/O can fail.
      await super.remove(key);
      return false;
    }
    return super.remove(key);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> home(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
  }

  Future<void> settings(WidgetTester tester, _Check check) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AndroidUpdateSettings(key: UniqueKey(), check: check),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final installed in [false, true]) {
    testWidgets('应用锁解锁后才记录更新提示，已安装 $installed', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final gate = _Locked();
      final prefs = await SharedPreferences.getInstance();
      final feed = AndroidUpdatePreferences(prefs, false);
      final result = AndroidUpdateResult(
        UpdateStatus.available,
        apk: available('a' * 64).apk,
        revision: 'b' * 40,
        notes: '更新说明',
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => AppLockGate(service: gate, child: child!),
          home: const Scaffold(body: Text('Home')),
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.text('Home', skipOffstage: false));
      if (installed) {
        await AndroidUpdateJournal.stage(result, false);
        final entry = await AndroidUpdateJournal.installed(
          prefs,
          revision: result.revision!,
          channel: 'release',
          identity: (version: '1.0.209', code: 225, official: true),
        );
        if (!context.mounted) fail('Home was unmounted');
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => InstalledUpdateDialog(prefs: prefs, entry: entry!),
          ),
        );
      } else {
        unawaited(showAndroidUpdate(context, startup: true, check: _Check()));
      }
      await tester.pumpAndSettle();
      final title = installed ? '更新说明' : '发现新版本';
      expect(find.text(title), findsNothing);
      expect(find.text(title, skipOffstage: false), findsOneWidget);
      expect(AndroidUpdateJournal.history(prefs), isEmpty);
      expect(prefs.containsKey('apk_pending_notes_v1'), installed);
      expect(feed.lastCheck, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('app-lock-pin-input')),
        '123456',
      );
      await tester.tap(find.byKey(const ValueKey('app-lock-unlock')));
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(prefs.containsKey('apk_pending_notes_v1'), isFalse);
      expect(AndroidUpdateJournal.history(prefs), hasLength(installed ? 1 : 0));
      expect(feed.isDue(DateTime.now()), installed);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final proxy in [true, false]) {
    testWidgets('手动检查保留待核实的目标版本（代理提示 $proxy），不提供下载', (tester) async {
      await home(tester);
      const target = '1.0.209 · 1234567';
      final check = _Check()
        ..next = Future.value(
          AndroidUpdateResult(
            UpdateStatus.unverified,
            target: target,
            freshnessUnknown: proxy,
          ),
        );
      await settings(tester, check);
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(find.textContaining('待核实版本：$target'), findsOneWidget);
      expect(find.textContaining(proxy ? '无法直连' : '无法确认提交先后'), findsOneWidget);
      expect(find.byType(AndroidUpdateDialog), findsNothing);
      expect(find.text('下载 APK'), findsNothing);
      check.next = Future.value(
        const AndroidUpdateResult(UpdateStatus.unavailable),
      );
      await tester.tap(find.text('直连重新检查'));
      await tester.pumpAndSettle();
      expect(find.textContaining(target), findsNothing);
      expect(find.textContaining('待核实版本'), findsNothing);
    });
  }

  testWidgets('下载前手选线路，流量提示拒绝不联网，同意后通知跟随并在结束时停止', (tester) async {
    await home(tester);
    const bridge = MethodChannel('fqapp/update_progress');
    final messenger = tester.binding.defaultBinaryMessenger;
    final events = <MethodCall>[];
    messenger.setMockMethodCallHandler(bridge, (call) async {
      events.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    final download = _PendingDownload();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AndroidUpdateDialog(
            initial: (preview: false, result: available('a' * 64)),
            createProgress: () => AndroidDownloadProgress(enabled: true),
            createDownload: () => download,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('更新详情'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('使用官方直连'));
    await tester.tap(find.text('使用官方直连'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('官方直连下载'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(download.requests, isEmpty);
    expect(events.map((e) => e.method), ['metered']);
    await tester.tap(find.text('官方直连下载'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续下载'));
    await tester.pumpAndSettle();
    expect(download.routes, [true]);
    expect(events.last.method, 'progress');
    expect(events.last.arguments['percent'], 50);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    download.pending.complete(File('/cache/update.apk'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(events.last.method, 'end');
    expect(events.last.arguments['id'], events[2].arguments['id']);
    expect(find.text('安装更新'), findsOneWidget);
  });

  testWidgets('安装器失败保留重试和发布页入口，诊断不包含路径或错误原文', (tester) async {
    await home(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    const bridge = MethodChannel('fqapp/android_update');
    messenger.setMockMethodCallHandler(bridge, (call) async {
      throw PlatformException(code: 'INSTALL', message: 'private detail');
    });
    String? report;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        report = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(bridge, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AndroidUpdateDialog(
            initial: (preview: false, result: available('a' * 64)),
            returnedFile: File('/private/file.apk'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('安装更新'));
    await tester.pumpAndSettle();
    expect(find.text('安装更新'), findsOneWidget);
    expect(find.text('查看发布页'), findsOneWidget);
    await tester.tap(find.text('复制诊断信息'));
    await tester.pump();
    expect(report, contains('INSTALL'));
    expect(report, isNot(contains('private')));
    expect(report, isNot(contains('https://')));
  });

  for (final refreshFirst in [true, false]) {
    testWidgets('同帧下载与重查互斥，安装文件和摘要属于同一预览包（先重查 $refreshFirst）', (tester) async {
      await home(tester);
      final original = available('a' * 64);
      final updated = available('b' * 64);
      final pending = Completer<AndroidUpdateResult>();
      final check = _Check()..next = pending.future;
      final download = _PendingDownload();
      const bridge = MethodChannel('fqapp/android_update');
      final messenger = tester.binding.defaultBinaryMessenger;
      final installs = <Map>[];
      messenger.setMockMethodCallHandler(bridge, (call) async {
        expect(call.method, 'install');
        installs.add(call.arguments as Map);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidUpdateDialog(
              check: check,
              initial: (preview: true, result: original),
              createDownload: () => download,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('更新详情'));
      await tester.pumpAndSettle();
      // Neither button has been rebuilt when the second pointer is released.
      final actions = ['直连重新检查', '下载 APK'];
      for (final label in refreshFirst ? actions : actions.reversed) {
        await tester.tap(find.text(label));
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(check.calls, refreshFirst ? [(true, true)] : isEmpty);
      expect(download.requests, refreshFirst ? isEmpty : [original.apk]);
      pending.complete(updated);
      await tester.pumpAndSettle();
      if (refreshFirst) {
        await tester.tap(find.text('官方直连下载'));
        await tester.pump();
      }
      final apk = (refreshFirst ? updated : original).apk!;
      expect(download.requests, [apk]);
      final file = File('/cache/${apk.digest}.apk');
      download.pending.complete(file);
      await tester.pumpAndSettle();
      expect(installs, isEmpty);
      await tester.tap(find.text('安装更新'));
      await tester.pumpAndSettle();
      expect(installs.single['path'], file.path);
      expect(installs.single['sha256'], apk.digest);
    });
  }

  testWidgets('手动检查防连点，切换渠道丢弃迟到的正式版结果', (tester) async {
    await home(tester);
    final pending = Completer<AndroidUpdateResult>();
    final check = _Check()..next = pending.future;
    await settings(tester, check);
    await tester.tap(find.text('检查更新'));
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    expect(find.text('正在检查更新…'), findsOneWidget);
    expect(check.calls, [(false, false)]);
    await tester.tap(find.text('接收预览版'));
    await tester.pumpAndSettle();
    pending.complete(available('a' * 64));
    await tester.pumpAndSettle();
    expect(find.text('预览版每 6 小时检查一次'), findsOneWidget);
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    expect(find.text('查看发布页'), findsNothing);
    expect(check.calls, hasLength(1));
  });

  testWidgets('检查失败与限流在原处提示，手动直连只请求一次且复用已查到的包', (tester) async {
    await home(tester);
    final check = _Check()
      ..next = Future.value(
        AndroidUpdateResult(
          UpdateStatus.rateLimited,
          target: '1.0.209 · 7654321',
          retryAt: DateTime(2027, 2, 3, 8, 30),
        ),
      );
    await settings(tester, check);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2027-02-03 08:30'), findsOneWidget);
    expect(find.textContaining('待核实版本：1.0.209 · 7654321'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    check.next = Future.value(
      const AndroidUpdateResult(UpdateStatus.unavailable),
    );
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法获取更新信息'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    check.next = Future.value(available('a' * 64));
    await tester.tap(find.text('直连重新检查'));
    await tester.pumpAndSettle();
    expect(check.calls, [(false, false), (false, false), (false, true)]);
    expect(find.text('官方直连下载'), findsOneWidget);
    check.next = Future.value(const AndroidUpdateResult(UpdateStatus.current));
    await tester.tap(find.text('更新详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('直连重新检查'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('已是最新版本'), findsOneWidget);
  });

  testWidgets('手动检查返回时应用已退到后台，不弹窗', (tester) async {
    await home(tester);
    final pending = Completer<AndroidUpdateResult>();
    final check = _Check()..next = pending.future;
    await settings(tester, check);
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    pending.complete(available('a' * 64));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('发现新版本'), findsOneWidget);
  });

  testWidgets('默认只展示版本和大小，展开后可查构建与来源并切换直连', (tester) async {
    await home(tester);
    final check = _Check();
    final context = tester.element(find.byType(Scaffold));
    unawaited(
      showAndroidUpdate(
        context,
        check: check,
        offer: (preview: false, result: await check.check(false)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.widgetWithText(AlertDialog, '发现新版本'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '下载 APK'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '关闭'), findsOneWidget);
    expect(find.textContaining('v1.0.209'), findsOneWidget);
    expect(find.textContaining('MiB'), findsOneWidget);
    expect(find.textContaining('arm64-v8a'), findsNothing);
    expect(find.text('接收预览版'), findsNothing);
    expect(find.text('启动时检查更新'), findsNothing);
    expect(find.text('忽略此版本'), findsNothing);
    await tester.tap(find.text('更新详情'));
    await tester.pumpAndSettle();
    expect(find.textContaining('arm64-v8a'), findsOneWidget);
    expect(find.textContaining('v6.gh-proxy.org'), findsOneWidget);
    expect(find.textContaining('发布版本：1.0.209'), findsOneWidget);
    await tester.ensureVisible(find.text('直连重新检查'));
    await tester.tap(find.text('直连重新检查'));
    await tester.pumpAndSettle();
    expect(check.calls, [(false, false), (false, true)]);
    expect(find.textContaining('GitHub 直连'), findsOneWidget);
    await tester.tap(find.text('更新详情'));
    await tester.pumpAndSettle();
    expect(find.text('官方直连下载').hitTestable(), findsOneWidget);
    expect(find.textContaining('arm64-v8a'), findsNothing);
  });

  testWidgets('小屏大字下长更新说明能展开，操作按钮始终可点', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 560);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await home(tester);
    final check = _Check()
      ..next = Future.value(
        AndroidUpdateResult(
          UpdateStatus.available,
          target: '1.0.209 · 1234567',
          notes: '${"阅读进度与书架同步。\n" * 140}更新说明末尾',
          apk: available('a' * 64).apk,
        ),
      );
    unawaited(
      showAndroidUpdate(
        tester.element(find.byType(Scaffold)),
        check: check,
        startup: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('更新说明末尾'), findsNothing);
    await tester.ensureVisible(find.text('展开全文'));
    await tester.tap(find.text('展开全文'));
    await tester.pumpAndSettle();
    expect(find.textContaining('更新说明末尾'), findsOneWidget);
    await tester.ensureVisible(find.text('收起'));
    await tester.pumpAndSettle();
    expect(find.text('下载 APK').hitTestable(), findsOneWidget);
    expect(find.text('稍后').hitTestable(), findsOneWidget);
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(find.textContaining('更新说明末尾'), findsNothing);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('启动检查按渠道限频，稍后到期再提醒，忽略只针对同一安装包', (tester) async {
    await home(tester);
    BuildContext context() => tester.element(find.byType(Scaffold));
    final check = _Check(channel: 'preview');
    var now = DateTime.utc(2026);
    Future<void> open({bool startup = true}) async {
      unawaited(
        showAndroidUpdate(
          context(),
          check: check,
          offer: startup
              ? null
              : (preview: true, result: await check.check(true)),
          startup: startup,
          now: () => now,
        ),
      );
      await tester.pumpAndSettle();
    }

    await open();
    expect(check.calls, [(true, true)]);
    expect(find.widgetWithText(AlertDialog, '发现新预览版'), findsOneWidget);
    expect(find.text('忽略此版本'), findsNothing);
    expect(find.text('下载 APK'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    now = now.add(const Duration(hours: 5, minutes: 59));
    await open();
    expect(check.calls, hasLength(1));
    now = now.add(const Duration(minutes: 1));
    await open();
    await tester.tap(find.text('更新详情'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('忽略此版本'));
    await tester.tap(find.text('忽略此版本'));
    await tester.pumpAndSettle();
    now = now.add(const Duration(hours: 6));
    await open();
    expect(check.calls, hasLength(3));
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    await open(startup: false);
    expect(find.text('下载 APK'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    check.next = Future.value(available('b' * 64));
    now = now.add(const Duration(hours: 6));
    await open();
    expect(find.text('下载 APK'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    final stable = _Check();
    unawaited(
      showAndroidUpdate(
        context(),
        check: stable,
        startup: true,
        now: () => now,
      ),
    );
    await tester.pumpAndSettle();
    expect(stable.calls, [(false, true)]);
    expect(find.text('下载 APK'), findsOneWidget);
  });

  testWidgets('正式版自动检查间隔 24 小时，网络异常缩短等待，限流尊重服务端时间', (tester) async {
    await home(tester);
    var now = DateTime.utc(2026);
    final check = _Check();
    Future<void> run(
      int minutes,
      UpdateStatus status, {
      DateTime? retry,
    }) async {
      now = now.add(Duration(minutes: minutes));
      check.next = Future.value(AndroidUpdateResult(status, retryAt: retry));
      await showAndroidUpdate(
        tester.element(find.byType(Scaffold)),
        check: check,
        startup: true,
        now: () => now,
      );
    }

    await run(0, UpdateStatus.current);
    await run(1439, UpdateStatus.current);
    expect(check.calls, hasLength(1));
    await run(1, UpdateStatus.unavailable);
    await run(29, UpdateStatus.current);
    expect(check.calls, hasLength(2));
    await run(
      1,
      UpdateStatus.rateLimited,
      retry: now.add(const Duration(minutes: 61)),
    );
    await run(59, UpdateStatus.current);
    expect(check.calls, hasLength(3));
    await run(1, UpdateStatus.current);
    expect(check.calls, hasLength(4));
    await run(-60, UpdateStatus.current);
    expect(check.calls, hasLength(5));
  });

  testWidgets('手动检查可恢复当前渠道的忽略记录，旧记录和检查失败时也可操作', (tester) async {
    SharedPreferences.setMockInitialValues({
      'android_update_ignored_release': '${'a' * 64}|1.0.209',
      'android_update_ignored_preview': 'b' * 64,
    });
    await home(tester);
    final check = _Check();
    final context = tester.element(find.byType(Scaffold));
    await showAndroidUpdate(context, check: check, startup: true);
    await settings(tester, check);
    expect(find.text('已忽略 v1.0.209'), findsOneWidget);
    await tester.ensureVisible(find.text('恢复更新提醒'));
    await tester.tap(find.text('恢复更新提醒'));
    await tester.pumpAndSettle();
    expect(find.text('恢复更新提醒'), findsNothing);
    unawaited(
      showAndroidUpdate(
        tester.element(find.byType(Scaffold)),
        check: check,
        startup: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('稍后'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    check.next = Future.value(
      const AndroidUpdateResult(UpdateStatus.unavailable),
    );
    await settings(tester, check);
    await tester.ensureVisible(find.text('接收预览版'));
    await tester.tap(find.text('接收预览版'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    expect(find.text('已忽略一个版本'), findsOneWidget);
    await tester.ensureVisible(find.text('恢复更新提醒'));
    await tester.tap(find.text('恢复更新提醒'));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('android_update_ignored_preview'), isFalse);
    expect(prefs.containsKey('android_update_ignored_release'), isFalse);
  });

  testWidgets('恢复提醒不清除同一渠道的限流期限，包括与正常检查间隔相同的期限', (tester) async {
    await home(tester);
    final prefs = await SharedPreferences.getInstance();
    final feed = AndroidUpdatePreferences(prefs, false);
    await feed.ignore(available('a' * 64).apk!);
    final start = DateTime.utc(2026);
    final retry = start.add(const Duration(hours: 24));
    final check = _Check()
      ..next = Future.value(
        AndroidUpdateResult(UpdateStatus.rateLimited, retryAt: retry),
      );
    final context = tester.element(find.byType(Scaffold));
    await showAndroidUpdate(
      context,
      check: check,
      startup: true,
      now: () => start,
    );
    await settings(tester, check);
    await tester.ensureVisible(find.text('恢复更新提醒'));
    await tester.tap(find.text('恢复更新提醒'));
    await tester.pumpAndSettle();
    await prefs.reload();
    expect(feed.ignored, isNull);
    expect(feed.isDue(retry.subtract(const Duration(minutes: 1))), isFalse);
    expect(feed.isDue(retry), isTrue);
    expect(AndroidUpdatePreferences(prefs, true).isDue(start), isTrue);
  });

  testWidgets('恢复写盘失败后重开设置仍能重试，原检查时间和忽略记录保持一致', (tester) async {
    SharedPreferencesStorePlatform.instance = _FailedRemove();
    await home(tester);
    final prefs = await SharedPreferences.getInstance();
    final feed = AndroidUpdatePreferences(prefs, false);
    final result = available('a' * 64);
    final now = DateTime.utc(2026);
    await feed.ignore(result.apk!);
    await feed.recordCheck(now, result);
    Future<void> open() async {
      await settings(tester, _Check());
      expect(find.text('已忽略 v1.0.209'), findsOneWidget);
      await tester.ensureVisible(find.text('恢复更新提醒'));
    }

    await open();
    await tester.tap(find.text('恢复更新提醒'));
    await tester.pumpAndSettle();
    expect(find.text('无法保存更新提醒设置，请重试。'), findsOneWidget);
    await open();
    expect(feed.isDue(now), isFalse);
    await prefs.reload();
    expect(feed.ignored?.digest, result.apk!.digest);
    expect(feed.isDue(now), isFalse);
  });

  test('写入忽略记录失败后内存与磁盘都不抑制提醒', () async {
    SharedPreferencesStorePlatform.instance = _DelayedPreferences()
      ..firstWrite.complete(false);
    final prefs = await SharedPreferences.getInstance();
    final feed = AndroidUpdatePreferences(prefs, true);
    expect(await feed.ignore(available('a' * 64).apk!), isFalse);
    expect(feed.ignored, isNull);
    await prefs.reload();
    expect(feed.ignored, isNull);
  });

  test('写盘失败回滚不会覆盖紧随其后的渠道设置', () async {
    final store = _DelayedPreferences();
    SharedPreferencesStorePlatform.instance = store;
    final prefs = await SharedPreferences.getInstance();
    const key = 'android_update_preview';
    final first = AndroidUpdatePreferences.saveBool(prefs, key, true);
    final second = AndroidUpdatePreferences.saveBool(prefs, key, false);
    expect(store.writes, 1);
    store.firstWrite.complete(false);
    expect(await first, isFalse);
    expect(await second, isTrue);
    await prefs.reload();
    expect(prefs.getBool(key), isFalse);
  });

  testWidgets('发现更新先展示弹窗再记录间隔，写盘延迟不吞掉本次提醒', (tester) async {
    final store = _SlowSchedule();
    SharedPreferencesStorePlatform.instance = store;
    await home(tester);
    final context = tester.element(find.byType(Scaffold));
    final check = _Check();
    final start = DateTime.utc(2026);
    Future<void> run(int minutes) => showAndroidUpdate(
      context,
      check: check,
      startup: true,
      now: () => start.add(Duration(minutes: minutes)),
    );
    unawaited(run(0));
    await tester.idle();
    expect(check.calls, hasLength(1));
    expect(store.writes, 0);
    // The app lost focus after the network result but before the first frame.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(store.writes, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    unawaited(run(1));
    await tester.pumpAndSettle();
    expect(check.calls, hasLength(2));
    expect(store.writes, 1);
    expect(find.text('稍后'), findsOneWidget);
    store.finish.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    await (await SharedPreferences.getInstance()).reload();
    await run(2);
    expect(check.calls, hasLength(2));
  });

  testWidgets('启动开关保存失败后可重试，成功后清除错误且不联网', (tester) async {
    final store = _DelayedPreferences()..firstWrite.complete(false);
    SharedPreferencesStorePlatform.instance = store;
    await home(tester);
    final check = _Check();
    await settings(tester, check);
    final toggle = find.byType(SettingsSwitch).first;
    final error = find.text('无法保存更新提醒设置，请重试。');
    await tester.tap(find.text('启动时检查更新'));
    await tester.pumpAndSettle();
    expect(error, findsOneWidget);
    expect(tester.widget<SettingsSwitch>(toggle).value, isTrue);
    expect(
      (await SharedPreferences.getInstance()).getBool(
        'android_update_on_start',
      ),
      isNull,
    );
    await tester.ensureVisible(find.text('启动时检查更新'));
    await tester.tap(find.text('启动时检查更新'));
    await tester.pumpAndSettle();
    expect(store.writes, 2);
    expect(tester.widget<SettingsSwitch>(toggle).value, isFalse);
    expect(error, findsNothing);
    expect(check.calls, isEmpty);
  });

  Future<_DelayedPreferences> startIgnoring(
    WidgetTester tester,
    _Check check,
  ) async {
    final store = _DelayedPreferences();
    SharedPreferencesStorePlatform.instance = store;
    await home(tester);
    unawaited(
      showAndroidUpdate(
        tester.element(find.byType(Scaffold)),
        check: check,
        startup: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('更新详情'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('忽略此版本'));
    await tester.tap(find.text('忽略此版本'));
    await tester.pumpAndSettle();
    expect(store.writes, 1);
    return store;
  }

  testWidgets('忽略版本写盘期间打开续听页，保存成功只移除更新弹窗', (tester) async {
    final store = await startIgnoring(tester, _Check());
    final navigator = Navigator.of(
      tester.element(find.byType(AndroidUpdateDialog)),
    );
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('续听页'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('续听页'), findsOneWidget);

    store.firstWrite.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('续听页'), findsOneWidget);
    expect(find.byType(AndroidUpdateDialog, skipOffstage: false), findsNothing);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(navigator.canPop(), isFalse);
  });

  testWidgets('保存忽略版本期间禁用下载和重新检查，完成后关闭弹窗', (tester) async {
    final check = _Check();
    final store = await startIgnoring(tester, check);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '下载 APK'))
          .onPressed,
      isNull,
    );
    for (final label in ['直连重新检查', '查看发布页', '忽略此版本']) {
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, label))
            .onPressed,
        isNull,
      );
    }
    store.firstWrite.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    expect(check.calls, [(false, true)]);
  });

  testWidgets('关闭自动检查后启动不联网，手动检查仍可用', (tester) async {
    await home(tester);
    BuildContext context() => tester.element(find.byType(Scaffold));
    final check = _Check();
    await settings(tester, check);
    await tester.tap(find.text('启动时检查更新'));
    await tester.pumpAndSettle();
    await showAndroidUpdate(context(), check: check, startup: true);
    expect(check.calls, isEmpty);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(check.calls, [(false, false)]);
    expect(find.text('下载 APK'), findsOneWidget);
  });

  testWidgets('授权使系统重建应用时，仅接续原安装一次，不受启动检查开关限制', (tester) async {
    SharedPreferences.setMockInitialValues({'android_update_on_start': false});
    await home(tester);
    const bridge = MethodChannel('fqapp/android_update');
    final messenger = tester.binding.defaultBinaryMessenger;
    final check = _Check();
    final digest = 'a' * 64;
    final apk = <String, Object>{
      'path': '/cache/apk-updates/$digest.apk',
      'version': '1.0.209',
      'code': 225,
      'bytes': 12345,
      'sha256': digest,
      'preview': true,
      'abi': 'arm64-v8a',
    };
    var reads = 0;
    var attempts = 0;
    messenger.setMockMethodCallHandler(bridge, (call) async {
      if (call.method == 'takeReturnedInstall') {
        return switch (++reads) {
          1 => {...apk, 'path': '/cache/apk-updates/other.apk'},
          2 => apk,
          _ => null,
        };
      }
      expect(call.method, 'install');
      attempts++;
      for (final entry in apk.entries) {
        expect(call.arguments[entry.key], entry.value);
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    Future<void> start() async {
      final returned = await AndroidUpdatePlatform.takeReturnedInstall();
      unawaited(
        showAndroidUpdate(
          tester.element(find.byType(Scaffold)),
          check: check,
          startup: true,
          returnedInstall: returned,
          autoInstall: true,
        ),
      );
      await tester.pumpAndSettle();
    }

    await start();
    expect(attempts, 0);
    await start();
    expect(attempts, 1);
    expect(find.textContaining('已交给系统安装器'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    await start();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    expect(check.calls, isEmpty);
    expect(attempts, 1);
  });

  testWidgets('启动时检查失败、限流、未验证或无可下载更新时保持静默', (tester) async {
    await home(tester);
    BuildContext context() => tester.element(find.byType(Scaffold));
    final check = _Check();
    for (final status in UpdateStatus.values) {
      SharedPreferences.setMockInitialValues({});
      check.next = Future.value(AndroidUpdateResult(status));
      unawaited(showAndroidUpdate(context(), check: check, startup: true));
      await tester.pumpAndSettle();
      expect(find.byType(AndroidUpdateDialog), findsNothing);
    }
    expect(check.calls.length, UpdateStatus.values.length);
  });

  testWidgets('切到后台或切换渠道时丢弃正在查询的结果', (tester) async {
    await home(tester);
    for (final background in [true, false]) {
      final pending = Completer<AndroidUpdateResult>();
      final check = _Check()..next = pending.future;
      unawaited(
        showAndroidUpdate(
          tester.element(find.byType(Scaffold)),
          check: check,
          startup: true,
        ),
      );
      await tester.pump();
      expect(check.calls, [(false, true)]);
      if (background) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
      } else {
        await (await SharedPreferences.getInstance()).setBool(
          'android_update_preview',
          true,
        );
      }
      pending.complete(available('a' * 64));
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(AndroidUpdateDialog), findsNothing);
    }
  });

  for (final reader in [true, false]) {
    testWidgets('请求返回前${reader ? "进入阅读页" : "切到后台"}仍按原渠道记录限流', (tester) async {
      await home(tester);
      final context = tester.element(find.byType(Scaffold));
      final pending = Completer<AndroidUpdateResult>();
      final check = _Check()..next = pending.future;
      final start = DateTime.utc(2026);
      final retry = start.add(const Duration(hours: 1));
      Future<void> run(DateTime time) => showAndroidUpdate(
        context,
        check: check,
        startup: true,
        now: () => time,
      );
      final request = run(start);
      await tester.pump();
      expect(check.calls, hasLength(1));
      if (reader) {
        unawaited(
          Navigator.of(
            context,
          ).push<void>(MaterialPageRoute(builder: (_) => const Text('阅读中'))),
        );
        await tester.pumpAndSettle();
      } else {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
      }
      pending.complete(
        AndroidUpdateResult(UpdateStatus.rateLimited, retryAt: retry),
      );
      await request;
      expect(find.byType(AndroidUpdateDialog), findsNothing);
      if (reader) {
        await tester.binding.handlePopRoute();
      } else {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      await tester.pumpAndSettle();
      await (await SharedPreferences.getInstance()).reload();
      check.next = Future.value(
        const AndroidUpdateResult(UpdateStatus.current),
      );
      await run(retry.subtract(const Duration(minutes: 1)));
      expect(check.calls, hasLength(1));
      await run(retry);
      expect(check.calls, hasLength(2));
    });
  }

  testWidgets('检查期间进入阅读页，返回结果不会覆盖当前页面', (tester) async {
    await home(tester);
    BuildContext context() => tester.element(find.byType(Scaffold));
    final pending = Completer<AndroidUpdateResult>();
    final check = _Check()..next = pending.future;
    unawaited(showAndroidUpdate(context(), check: check, startup: true));
    await tester.pump();
    expect(check.calls, [(false, true)]);
    unawaited(
      Navigator.of(
        context(),
      ).push<void>(MaterialPageRoute(builder: (_) => const Text('阅读中'))),
    );
    await tester.pumpAndSettle();
    pending.complete(available('a' * 64));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    expect(find.text('阅读中'), findsOneWidget);
  });
}
