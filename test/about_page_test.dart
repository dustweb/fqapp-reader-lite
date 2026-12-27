import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/about_page.dart';
import 'package:fqapp/services/android_apk_download.dart';
import 'package:fqapp/services/android_update_check.dart';
import 'package:fqapp/services/app_build_info.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/windows_update_check.dart';
import 'package:fqapp/widgets/android_update_dialog.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 关于页改版后的结构与交互：全部信息行齐备、版本行点按复制、开源许可
/// 打开框架许可页、微信赞赏打开赞赏码弹窗。
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpAbout(
    WidgetTester tester, {
    WindowsUpdateCheck? update,
    AndroidUpdateCheck? androidUpdate,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    // 页面内容高于默认 800x600 视口，ListView 外的行不会被构建；
    // 拉高测试视口让整页一次排完，断言才能覆盖每一行。
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(800, 1800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: update == null
            ? AboutPage(androidUpdate: androidUpdate)
            : AboutPage(windowsUpdate: update),
      ),
    );
    await tester.pump();
  }

  testWidgets('关于页渲染出介绍与全部信息行', (tester) async {
    await pumpAbout(tester, androidUpdate: _AndroidCheck());

    expect(find.text('什锦铺'), findsOneWidget);
    expect(find.text('小说 / 短剧 / 漫剧 / 漫画 / 听书聚合客户端'), findsNothing);
    // 介绍是一段正文，不再是「项目介绍」标题行。
    expect(find.textContaining('小说阅读与听书'), findsOneWidget);
    expect(find.text('项目介绍'), findsNothing);

    expect(find.text('当前版本'), findsOneWidget);
    expect(find.text(AppBuildInfo.label), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.text('检查 Android 更新'), findsOneWidget);
    expect(find.text('开源许可'), findsOneWidget);
    expect(find.text('GPL-3.0 与第三方组件许可'), findsOneWidget);
    expect(find.text('Source Code'), findsNothing);
    expect(find.text('源代码'), findsOneWidget);
    expect(find.text('问题反馈'), findsOneWidget);
    // 手机关于页在两种外观下共用设置外壳，信息和更新分组保持独立点按。
    expect(find.byType(SettingsScaffold), findsOneWidget);
    expect(find.byType(SettingsGroupCard), findsNothing);
    final rows = find.byType(SettingsRow);
    expect(rows, findsNWidgets(7));
    expect(find.byType(ListTile), findsNothing);
    expect(
      find.descendant(of: rows, matching: find.byType(InkWell)),
      findsNWidgets(7),
    );
    const infoRows = [
      '当前版本',
      '开源许可',
      '源代码',
      '问题反馈',
      '检查更新',
      '启动时检查更新',
      '接收预览版',
    ];
    var previousTop = double.negativeInfinity;
    for (final title in infoRows) {
      final row = find.widgetWithText(SettingsRow, title);
      expect(row, findsOneWidget);
      final top = tester.getTopLeft(row).dy;
      expect(top, greaterThan(previousTop), reason: '$title 的行顺序');
      previousTop = top;
    }

    expect(find.text('支持作者'), findsOneWidget);
    expect(find.text('前往爱发电'), findsOneWidget);
    expect(find.text('微信赞赏'), findsOneWidget);
    expect(find.textContaining('仅限个人学习研究使用'), findsOneWidget);
  });

  testWidgets('Android Lite opens only the latest Reader Lite release', (
    tester,
  ) async {
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(launcher, (call) async {
      if (call.method == 'launch') {
        opened.add((call.arguments as Map)['url'] as String);
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    await pumpAbout(tester);
    expect(find.text('接收预览版'), findsNothing);
    expect(find.text('启动时检查更新'), findsNothing);
    expect(opened, isEmpty);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(opened, [
      'https://github.com/dustweb/fqapp-reader-lite/releases/latest',
    ]);
  });

  testWidgets('Android 切换渠道不联网，记住选择，按渠道打开发布页', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(launcher, (call) async {
      if (call.method == 'launch') {
        opened.add((call.arguments as Map)['url'] as String);
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    final check = _AndroidCheck();
    await pumpAbout(tester, androidUpdate: check);
    expect(check.calls, 0);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(check.calls, 1);
    expect(find.textContaining('修复阅读问题'), findsOneWidget);
    expect(opened, isEmpty);
    expect(find.text('下载 APK'), findsOneWidget);
    expect(check.channels, [false]);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('接收预览版'));
    await tester.pumpAndSettle();
    expect(check.channels, [false]);
    expect(
      (await SharedPreferences.getInstance()).getBool('android_update_preview'),
      isTrue,
    );
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(check.channels, [false, true]);
    expect(find.text('已是最新版本'), findsOneWidget);
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    await tester.tap(find.text('查看发布页'));
    await tester.pumpAndSettle();
    expect(opened, [AndroidUpdateCheck.releasePage(true)]);
  });

  testWidgets('没有浏览器时可以复制当前渠道的发布链接', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(launcher, (_) async => false);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(launcher, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await pumpAbout(tester, androidUpdate: _AndroidCheck());
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('更新详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '查看发布页').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(
      copied,
      'https://github.com/ch6vip/novel-sound/releases/tag/v1.0.209',
    );
  });

  testWidgets('下载失败切换直连，授权和超时保留文件，包校验失败清理缓存', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('fqapp/android_update');
    final messenger = tester.binding.defaultBinaryMessenger;
    var installs = 0;
    final ids = <int>[];
    var cancelled = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cancelInstall') {
        expect(call.arguments['operationId'], ids.last);
        cancelled = true;
        return null;
      }
      if (call.method == 'requestInstallPermission') {
        expect(call.arguments['operationId'], ids.last);
        return false;
      }
      expect(call.method, 'install');
      final id = call.arguments['operationId'] as int;
      expect(ids, isNot(contains(id)));
      ids.add(id);
      expect(call.arguments['abi'], 'arm64-v8a');
      expect(call.arguments['sha256'], 'a' * 64);
      expect(call.arguments['bytes'], 1048576);
      installs++;
      if (installs == 1) return false;
      if (installs == 2) return Completer<bool>().future;
      if (installs == 3) {
        throw PlatformException(code: 'PARSE', message: '暂时无法读取');
      }
      throw PlatformException(code: 'SIGNATURE', message: '签名不匹配');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final file = _TestApk();
    final downloads = <bool>[];
    final pending = Completer<File>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AndroidUpdateDialog(
            initial: (preview: false, result: _AndroidCheck.available()),
            check: _AndroidCheck(),
            createDownload: () => _Download(downloads, pending),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(downloads, isEmpty);
    await tester.tap(find.text('下载 APK'));
    await tester.pumpAndSettle();
    expect(find.text('下载失败'), findsOneWidget);
    expect(downloads, [false]);
    await tester.tap(find.text('重试下载'));
    await tester.pumpAndSettle();
    expect(downloads, [false, false]);
    await tester.tap(find.text('官方直连下载'));
    await tester.pump();
    expect(find.text('正在下载更新'), findsOneWidget);
    expect(find.text('0.5 MiB / 1.0 MiB · 50%'), findsOneWidget);
    pending.complete(file);
    await tester.pumpAndSettle();
    expect(downloads, [false, false, true]);
    expect(find.text('更新已准备就绪'), findsOneWidget);
    await tester.tap(find.text('安装更新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请允许安装'), findsOneWidget);
    await tester.tap(find.text('安装更新'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 17));
    expect(cancelled, isFalse);
    expect(find.text('取消校验'), findsOneWidget);
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(cancelled, isTrue);
    expect(file.deleted, isFalse);
    await tester.tap(find.text('安装更新'));
    await tester.pumpAndSettle();
    expect(file.deleted, isTrue);
    expect(find.text('官方直连下载'), findsOneWidget);
    await tester.tap(find.text('官方直连下载'));
    await tester.pumpAndSettle();
    expect(downloads, [false, false, true, true]);
    await tester.tap(find.text('安装更新'));
    await tester.pumpAndSettle();
    expect(find.text('安装更新'), findsNothing);
    expect(find.text('下载 APK'), findsNothing);
  });

  testWidgets('直连超时只允许手动重试原线路，文件校验期间可以取消', (tester) async {
    final attempts = <bool>[];
    final task = _DirectRetry(attempts);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AndroidUpdateDialog(
            initial: (preview: false, result: _AndroidCheck.available()),
            direct: true,
            createDownload: () => task,
          ),
        ),
      ),
    );
    await tester.tap(find.text('官方直连下载'));
    await tester.pumpAndSettle();
    expect(attempts, [true]);
    expect(find.text('直连重试'), findsOneWidget);
    expect(find.text('重试下载'), findsNothing);
    await tester.tap(find.text('直连重试'));
    await tester.pump();
    expect(attempts, [true, true]);
    expect(find.text('正在校验文件'), findsOneWidget);
    expect(find.text('安装更新'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(task.cancelled, isTrue);
  });

  testWidgets('慢速安装校验可主动取消，取消只作用于当前请求', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('fqapp/android_update');
    final messenger = tester.binding.defaultBinaryMessenger;
    final install = Completer<bool>();
    int? started;
    int? cancelled;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final id = call.arguments['operationId'] as int;
      if (call.method == 'cancelInstall') {
        cancelled = id;
        install.completeError(PlatformException(code: 'CANCELLED'));
        return null;
      }
      expect(call.method, 'install');
      started = id;
      return install.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final pending = Completer<File>()..complete(_TestApk());
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<String>(
              context: context,
              builder: (_) => AndroidUpdateDialog(
                initial: (preview: false, result: _AndroidCheck.available()),
                check: _AndroidCheck(),
                createDownload: () => _Download([], pending),
              ),
            ),
            child: const Text('检查'),
          ),
        ),
      ),
    );
    for (final label in ['检查', '下载 APK', '官方直连下载', '安装更新', '取消校验']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(started, isNotNull);
    expect(cancelled, started);
    expect(find.byType(AndroidUpdateDialog), findsNothing);
  });

  testWidgets('授权返回后再次绑定原摘要，缓存变动不能交给安装器', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const channel = MethodChannel('fqapp/android_update');
    final messenger = tester.binding.defaultBinaryMessenger;
    final attempts = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'requestInstallPermission') return true;
      expect(call.method, 'install');
      attempts.add(call.arguments as Map);
      if (attempts.length == 1) return false;
      throw PlatformException(code: 'INTEGRITY', message: '缓存内容已变化');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final file = _TestApk();
    final pending = Completer<File>()..complete(file);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AndroidUpdateDialog(
            initial: (preview: false, result: _AndroidCheck.available()),
            check: _AndroidCheck(),
            createDownload: () => _Download([], pending),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in ['下载 APK', '官方直连下载', '安装更新']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(attempts, hasLength(2));
    for (final request in attempts) {
      expect(request['sha256'], 'a' * 64);
      expect(request['bytes'], 1048576);
    }
    expect(file.deleted, isTrue);
    expect(find.text('安装更新'), findsNothing);
    expect(find.text('官方直连下载'), findsOneWidget);
  });

  for (final scenario in ['授权', '撤销', '取消']) {
    testWidgets('安装设置返回时$scenario，只有当前请求可以接续一次', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const channel = MethodChannel('fqapp/android_update');
      final messenger = tester.binding.defaultBinaryMessenger;
      final permission = Completer<bool>();
      final attempts = <Map>[];
      var prompts = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'install') {
          attempts.add(call.arguments as Map);
          return attempts.length > 1 && scenario == '授权';
        }
        expect(call.arguments['operationId'], attempts.first['operationId']);
        if (call.method == 'cancelInstall') return null;
        expect(call.method, 'requestInstallPermission');
        prompts++;
        return permission.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final pending = Completer<File>()..complete(_TestApk());
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<String>(
                context: context,
                builder: (_) => AndroidUpdateDialog(
                  initial: (preview: false, result: _AndroidCheck.available()),
                  check: _AndroidCheck(),
                  createDownload: () => _Download([], pending),
                ),
              ),
              child: const Text('检查'),
            ),
          ),
        ),
      );
      for (final label in ['检查', '下载 APK', '官方直连下载', '安装更新']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(prompts, 1);
      if (scenario == '取消') {
        await tester.tap(find.text('取消校验'));
        await tester.pumpAndSettle();
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      permission.complete(true);
      await tester.pump();
      expect(attempts, hasLength(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(prompts, 1);
      expect(attempts, hasLength(scenario == '取消' ? 1 : 2));
      expect(attempts.last, attempts.first);
      if (scenario == '授权') {
        expect(find.textContaining('已交给系统安装器'), findsOneWidget);
      } else if (scenario == '撤销') {
        expect(find.textContaining('请允许安装'), findsOneWidget);
      } else {
        expect(find.byType(AndroidUpdateDialog), findsNothing);
      }
    });
  }

  testWidgets('安装包已更换时仅允许重新检查，直连检查后使用直连下载', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final attempts = <bool>[];
    final check = _AndroidCheck();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AndroidUpdateDialog(
            initial: (preview: false, result: _AndroidCheck.available()),
            check: check,
            createDownload: () => _ChangedDownload(attempts),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载 APK'));
    await tester.pumpAndSettle();
    expect(find.text('下载 APK'), findsNothing);
    expect(find.text('官方直连下载'), findsNothing);
    expect(find.text('更新包已变化'), findsOneWidget);
    expect(find.textContaining('默认通过 v6.gh-proxy.org'), findsNothing);
    await tester.tap(find.text('直连重新检查'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('官方直连下载'));
    await tester.pumpAndSettle();
    expect(attempts, [false, true]);
    expect(find.text('文件校验失败'), findsOneWidget);
    expect(find.text('重试下载'), findsNothing);
    expect(find.text('直连重试'), findsNothing);
    expect(find.text('官方直连下载'), findsNothing);
  });

  testWidgets('Android 小屏和大字体可以查看更新并关闭弹窗', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await pumpAbout(tester, androidUpdate: _AndroidCheck());
    tester.view.physicalSize = const Size(320, 560);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('检查更新'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('下载 APK'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidUpdateDialog), findsNothing);
  });

  testWidgets('预览包默认开启，关闭后只查询正式版', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final check = _AndroidCheck(channel: 'preview');
    await pumpAbout(tester, androidUpdate: check);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(check.channels, [true]);
    expect(find.byType(AndroidUpdateDialog), findsNothing);
    await tester.tap(find.text('接收预览版'));
    await tester.pumpAndSettle();
    expect(check.channels, [true]);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(check.channels, [true, false]);
    expect(find.textContaining('不会自动切换或降级'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(check.cancelled, isTrue);
  });

  testWidgets('iOS 仍然只显示发布页入口', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pumpAbout(tester);
    expect(find.text('前往 GitHub 发布页查看新版本'), findsOneWidget);
  });

  testWidgets('Windows 只在点击时查询一次，回退时显示两个提交并且不提示升级', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final check = _PreviewCheck();
    await pumpAbout(tester, update: check);
    expect(check.calls, 0);
    expect(find.text('检查 Windows 预览版更新'), findsOneWidget);
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    check.result.complete((
      status: UpdateStatus.behind,
      target: '1.0.207 · 811a1be',
    ));
    await tester.pumpAndSettle();
    expect(check.calls, 1);
    expect(find.textContaining('建议保留当前版本'), findsOneWidget);
    expect(find.textContaining('f209901'), findsOneWidget);
    expect(find.textContaining('811a1be'), findsOneWidget);
    expect(find.text('查看发布页'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('Windows 关闭检查后不再弹出结果', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final check = _PreviewCheck();
    await pumpAbout(tester, update: check);
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    check.result.complete((
      status: UpdateStatus.available,
      target: '1.0.207 · 811a1be',
    ));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows 发现预览版更新后，确认才打开对应发布页', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(launcher, (call) async {
      if (call.method == 'launch') {
        opened.add((call.arguments as Map)['url'] as String);
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    final check = _PreviewCheck();
    check.result.complete((
      status: UpdateStatus.available,
      target: '1.0.208 · abcdef0',
    ));
    await pumpAbout(tester, update: check);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('发现新的 Windows 预览版'), findsOneWidget);
    expect(opened, isEmpty);
    await tester.tap(find.text('查看发布页'));
    await tester.pumpAndSettle();
    expect(opened, [
      'https://github.com/ch6vip/novel-sound/releases/tag/preview',
    ]);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('点当前版本行复制版本号并提示', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pumpAbout(tester);
    await tester.tap(find.text('当前版本'));
    await tester.pump();

    expect(copied, AppBuildInfo.label);
    expect(find.text('已复制版本号'), findsOneWidget);
  });

  testWidgets('点开源许可打开许可页', (tester) async {
    await pumpAbout(tester);
    await tester.tap(find.text('开源许可'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(LicensePage), findsOneWidget);
    // 许可页要等 LicenseRegistry 的真实异步结果，FakeAsync 推不动，
    // 用 runAsync 给它真实时间，页眉的应用名随后出现。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 600)),
    );
    await tester.pump();
    expect(find.text('什锦铺'), findsWidgets);
  });

  testWidgets('点微信赞赏打开赞赏码弹窗', (tester) async {
    await pumpAbout(tester);
    await tester.tap(find.text('微信赞赏'));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('微信扫一扫，赞赏作者'), findsOneWidget);
    final image = tester.widget<Image>(find.byType(Image).last);
    expect(
      (image.image as AssetImage).assetName,
      'assets/images/wechat_reward.png',
    );
  });

  testWidgets('手机浅色与墨水屏下 logo 均不投彩色阴影', (tester) async {
    final original = einkModeNotifier.value;
    addTearDown(() => einkModeNotifier.value = original);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(800, 1800);
    addTearDown(tester.view.reset);

    Future<BoxDecoration> logoDecoration() async {
      final eink = einkModeNotifier.value;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.light, einkMode: eink),
          // 用 key 强制换一棵新树：同一页面在两种主题间切换时，const 子树
          // 可能复用旧 element，测不到重建后的配色。
          home: AboutPage(key: ValueKey('about-$eink')),
        ),
      );
      await tester.pump();
      final plate = tester.widget<Container>(
        find.byKey(const ValueKey('about-logo-plate')),
      );
      return plate.decoration! as BoxDecoration;
    }

    einkModeNotifier.value = true;
    expect((await logoDecoration()).boxShadow, isNull);

    einkModeNotifier.value = false;
    expect((await logoDecoration()).boxShadow, isNull);
  });
}

class _EmptyCache extends Fake implements Directory {
  @override
  Future<bool> exists() async => false;
}

class _TestApk extends Fake implements File {
  @override
  Directory get parent => _EmptyCache();
  bool deleted = false;
  @override
  String get path => '/cache/test.apk';
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    deleted = true;
    return this;
  }
}

class _ChangedDownload extends AndroidApkDownload {
  _ChangedDownload(this.attempts);
  final List<bool> attempts;
  @override
  Future<File> download(
    AndroidApk apk, {
    required void Function(double) progress,
    bool direct = false,
  }) async {
    attempts.add(direct);
    throw direct
        ? AndroidDownloadFailure.integrity
        : AndroidDownloadFailure.assetChanged;
  }
}

class _DirectRetry extends Fake implements AndroidApkDownload {
  _DirectRetry(this.attempts);
  final List<bool> attempts;
  final pending = Completer<File>();
  bool cancelled = false;

  @override
  Future<File> download(
    AndroidApk apk, {
    required void Function(double) progress,
    bool direct = false,
  }) async {
    attempts.add(direct);
    if (attempts.length == 1) throw TimeoutException('offline');
    progress(1);
    return pending.future;
  }

  @override
  void cancel() {
    cancelled = true;
    pending.completeError(AndroidDownloadFailure.cancelled);
  }
}

class _Download extends Fake implements AndroidApkDownload {
  _Download(this.attempts, this.pending);
  final List<bool> attempts;
  final Completer<File> pending;
  @override
  Future<File> download(
    AndroidApk apk, {
    required void Function(double) progress,
    bool direct = false,
  }) async {
    attempts.add(direct);
    if (!direct) throw const HttpException('offline');
    progress(0.5);
    return pending.future;
  }

  @override
  void cancel() {}
}

class _AndroidCheck extends AndroidUpdateCheck {
  _AndroidCheck({super.channel = 'release'});
  final channels = <bool>[];
  int get calls => channels.length;
  bool cancelled = false;
  @override
  void cancel() {
    cancelled = true;
  }

  @override
  Future<AndroidUpdateResult> check(bool preview, {bool direct = false}) async {
    channels.add(preview);
    if (preview) return const AndroidUpdateResult(UpdateStatus.current);
    return available();
  }

  static AndroidUpdateResult available() {
    return AndroidUpdateResult(
      UpdateStatus.available,
      target: 'v1.0.209',
      notes: '修复阅读问题',
      apk: AndroidApk(
        direct:
            'https://github.com/ch6vip/novel-sound/releases/download/v1.0.209/app-arm64-v8a-release.apk',
        digest: 'a' * 64,
        bytes: 1048576,
        version: '1.0.209',
        code: 224,
        abi: 'arm64-v8a',
      ),
    );
  }
}

class _PreviewCheck extends WindowsUpdateCheck {
  _PreviewCheck()
    : super(
        repository: 'ch6vip/novel-sound',
        channel: 'preview',
        version: '1.0.207 (213)',
        revision: 'f209901e7b4c7c42e7bc1bc4750dfd5659a9876d',
      );
  final result = Completer<WindowsUpdateResult>();
  int calls = 0;

  @override
  Future<WindowsUpdateResult> check() {
    calls++;
    return result.future;
  }
}
