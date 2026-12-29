import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/renderer_capabilities.dart';
import 'package:fqapp/widgets/settings/settings_archive_rows.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fqapp/renderer');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final row = find.byKey(const ValueKey('settings-renderer-compatibility'));
  final title = find.text('兼容渲染模式');
  final category = find.byKey(const ValueKey('settings-entry-外观与显示'));
  final writes = <bool>[];
  var enabled = false;
  var automatic = false;
  var reads = 0;
  var failRead = false;
  Completer<bool>? pendingRead;
  Completer<bool>? pending;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    writes.clear();
    enabled = automatic = failRead = false;
    reads = 0;
    pendingRead = null;
    pending = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getRendererCompatibility') {
        reads++;
        if (failRead) throw PlatformException(code: 'read-error');
        final value = await pendingRead?.future ?? enabled;
        return {'enabled': value, 'automatic': automatic};
      }
      if (call.method == 'setRendererCompatibility') {
        final next = call.arguments as bool;
        writes.add(next);
        if (pending != null && !await pending!.future) return false;
        enabled = next;
        return true;
      }
      throw MissingPluginException();
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> open(WidgetTester tester, {bool narrow = false}) async {
    tester.view.physicalSize = Size(narrow ? 340 : 420, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(
          narrow ? Brightness.dark : Brightness.light,
        ),
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: narrow ? 1.5 : 1,
          child: child!,
        ),
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(category);
    await tester.pumpAndSettle();
    await tester.ensureVisible(title);
    await tester.pumpAndSettle();
  }

  testWidgets('保存兼容渲染选项，重新进入读取原生设置，独立于特效模式', (tester) async {
    final original = effectsMode.value;
    await open(tester);
    expect(tester.widget<SettingsToggleRow>(row).value, isFalse);
    expect(find.bySemanticsLabel('兼容渲染模式'), findsWidgets);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(writes, [true]);
    expect(find.textContaining('将开启兼容渲染模式'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(category);
    await tester.pumpAndSettle();
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(tester.widget<SettingsToggleRow>(row).value, isTrue);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(writes, [true, false]);
    expect(tester.widget<SettingsToggleRow>(row).value, isFalse);
    expect(effectsMode.value, original);
  });

  testWidgets('设备自动兼容时开关锁定，窄屏深色大字仍显示原因', (tester) async {
    automatic = true;
    await open(tester, narrow: true);
    final toggle = tester.widget<SettingsToggleRow>(row);
    expect(toggle.value, isTrue);
    expect(toggle.onChanged, isNull);
    expect(find.textContaining('此设备已自动开启'), findsOneWidget);
    expect(writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('超时后重试成功，晚到的旧读取不能覆盖新值', (tester) async {
    final first = pendingRead = Completer<bool>();
    await open(tester);
    await tester.pump(rendererProbeTimeout);
    expect(find.textContaining('未能读取设置'), findsOneWidget);
    pendingRead = null;
    enabled = true;
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(tester.widget<SettingsToggleRow>(row).value, isTrue);
    first.complete(false);
    await tester.pumpAndSettle();
    expect(tester.widget<SettingsToggleRow>(row).value, isTrue);
  });

  testWidgets('写入超过探测时限仍等待原生确认，成功后与持久值一致', (tester) async {
    await open(tester);
    pending = Completer<bool>();
    await tester.tap(title);
    await tester.pump(rendererProbeTimeout + const Duration(milliseconds: 100));
    final saving = tester.widget<SettingsToggleRow>(row);
    pending!.complete(true);
    await tester.pumpAndSettle();
    expect(saving.onChanged, isNull);
    expect(writes, [true]);
    expect(enabled, isTrue);
    expect(tester.widget<SettingsToggleRow>(row).value, isTrue);
    expect(find.textContaining('未能保存'), findsNothing);
    expect(find.textContaining('将开启兼容渲染模式'), findsOneWidget);
  });

  testWidgets('开启后立即关闭，提示只保留最后一次保存结果', (tester) async {
    await open(tester);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.textContaining('将开启兼容渲染模式'), findsOneWidget);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(writes, [true, false]);
    expect(find.textContaining('将开启兼容渲染模式'), findsNothing);
    expect(find.textContaining('将关闭兼容渲染模式'), findsOneWidget);
  });

  testWidgets('读取失败后允许重试，保存中禁止连点，保存失败保持原值', (tester) async {
    failRead = true;
    await open(tester);
    expect(find.textContaining('未能读取设置'), findsOneWidget);
    expect(row, findsNothing);
    failRead = false;
    await tester.tap(title);
    await tester.pumpAndSettle();
    pending = Completer<bool>();
    await tester.tap(title);
    await tester.pump();
    final saving = tester.widget<SettingsToggleRow>(row);
    expect(saving.value, isFalse);
    expect(saving.onChanged, isNull);
    pending!.complete(false);
    await tester.pumpAndSettle();
    expect(writes, [true]);
    expect(find.textContaining('未能保存兼容渲染设置'), findsOneWidget);
    expect(tester.widget<SettingsToggleRow>(row).value, isFalse);
    expect(tester.widget<SettingsToggleRow>(row).onChanged, isNotNull);
  });

  testWidgets('iOS 不显示兼容渲染选项，也不查询 Android 通道', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();
      await tester.tap(category);
      await tester.pumpAndSettle();
      expect(find.text('性能与特效'), findsOneWidget);
      expect(title, findsNothing);
      expect(reads, 0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
