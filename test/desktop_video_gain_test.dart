import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_windows/shared_preferences_windows.dart';

import 'package:fqapp/services/desktop_volume_boost.dart';
import 'package:fqapp/widgets/settings/video_gain_dialog.dart';

class _WindowsPaths extends PathProviderWindows {
  String? path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _DelayedStore extends InMemorySharedPreferencesStore {
  _DelayedStore() : super.empty();
  final started = Completer<void>();
  final release = Completer<void>();
  final writes = <Object>[];
  bool failFirst = false;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    writes.add(value);
    if (writes.length == 1) {
      started.complete();
      await release.future;
      if (failFirst) throw const FileSystemException('write failed');
    }
    return super.setValue(type, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final old in [null, 4]) {
    test('Windows 写入失败后保存其他偏好不会带回失败的增益（原值 $old）', () async {
      final dir = await Directory.systemTemp.createTemp('gain-prefs-');
      addTearDown(() => dir.delete(recursive: true));
      final paths = _WindowsPaths()..path = dir.path;
      SharedPreferencesStorePlatform.instance = SharedPreferencesWindows()
        ..pathProvider = paths;
      final sp = await SharedPreferences.getInstance();
      if (old != null) await sp.setInt(DesktopVideoGain.key, old);
      final preference = DesktopVideoGain()..loadFrom(sp);

      paths.path = null;
      expect(await preference.save(12), isFalse);
      expect(preference.value, old ?? 0);
      expect(sp.get(DesktopVideoGain.key), old);
      paths.path = dir.path;
      expect(await sp.setBool('unrelated', true), isTrue);
      final fresh = SharedPreferencesWindows()..pathProvider = paths;
      final data = await fresh.getAll();
      expect(data['flutter.unrelated'], isTrue);
      expect(data['flutter.${DesktopVideoGain.key}'], old);
    });
  }

  for (final fail in [false, true]) {
    test('延迟保存按顺序落盘，最后的关闭生效（首次写入抛错 $fail）', () async {
      final store = _DelayedStore()..failFirst = fail;
      SharedPreferencesStorePlatform.instance = store;
      final sp = await SharedPreferences.getInstance();
      final pref = DesktopVideoGain();
      final published = <int>[];
      pref.addListener(() => published.add(pref.value));
      final first = pref.save(12);
      await store.started.future;
      final second = pref.save(0);
      await Future<void>.delayed(Duration.zero);
      expect(store.writes, [12]);
      store.release.complete();
      expect(await first, !fail);
      expect(await second, isTrue);
      expect(published, [if (!fail) 12, 0]);
      expect(pref.value, 0);
      expect(sp.getInt(DesktopVideoGain.key), 0);
      expect((await store.getAll())['flutter.${DesktopVideoGain.key}'], 0);
    });
  }

  for (final target in [0, 3]) {
    test('从 +12 调到 $target 后回读失败不会恢复高增益，重新保存可确认', () async {
      final pref = DesktopVideoGain(initialDb: 12);
      final writes = <int>[];
      var fail = false;
      final player = DesktopVolumeBoost(
        setProperty: (_, db) async => writes.add(int.parse(db)),
        getProperty: (_) async => fail ? '' : '${writes.last}',
      );
      addTearDown(player.dispose);
      await player.bind(pref);
      fail = true;
      expect(await pref.save(target), isTrue);
      expect(await pref.playersApplied, isFalse);
      expect(player.gainDb, isNull);
      expect(writes, [12, target, target]);
      expect(pref.value, target);
      fail = false;
      expect(await pref.save(target), isTrue);
      expect(await pref.playersApplied, isTrue);
      expect(player.gainDb, target);
      expect(writes, [12, target, target, target]);
    });
  }

  test('降低增益回读暂时不可用时重试同一目标', () async {
    final pref = DesktopVideoGain(initialDb: 9);
    final values = <String>[];
    final player = DesktopVolumeBoost(
      setProperty: (_, value) async => values.add(value),
      getProperty: (_) async =>
          values.length == 2 ? throw StateError('temporary') : values.last,
    );
    addTearDown(player.dispose);
    await player.bind(pref);
    await pref.save(2);
    expect(await pref.playersApplied, isTrue);
    expect(values, ['9', '2', '2']);
    expect(player.gainDb, 2);
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => showVideoGainDialog(context),
                      child: const Text('设置页'),
                    ),
                  ),
                ),
              ),
              child: const Text('打开设置'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置页'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '8');
    await tester.tap(find.text('保存'));
    await tester.pump();
  }

  for (final forcePop in [false, true]) {
    testWidgets('延迟保存期间只关闭弹窗（外部路由强制退出 $forcePop）', (tester) async {
      final store = _DelayedStore();
      SharedPreferencesStorePlatform.instance = store;
      DesktopVideoGain.instance.loadFrom(await SharedPreferences.getInstance());
      await open(tester);
      expect(store.started.isCompleted, isTrue);
      if (forcePop) {
        Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      } else {
        await tester.tapAt(const Offset(5, 5));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
      }
      await tester.pump(const Duration(milliseconds: 16));
      store.release.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('设置页'), findsOneWidget);
      expect(store.writes, [8]);
    });
  }

  testWidgets('保存成功但部分播放器未确认时显示提示，重试成功才关闭', (tester) async {
    final pref = DesktopVideoGain.instance
      ..loadFrom(await SharedPreferences.getInstance());
    var fail = true;
    var value = '0';
    final bad = DesktopVolumeBoost(
      setProperty: (_, db) async => value = db,
      getProperty: (_) async => fail ? '' : value,
    );
    final good = DesktopVolumeBoost(
      setProperty: (_, _) async {},
      getProperty: (_) async => '8',
    );
    addTearDown(bad.dispose);
    addTearDown(good.dispose);
    await bad.bind(pref);
    await good.bind(pref);
    await open(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('已保存，部分播放器未确认生效'), findsOneWidget);
    expect(good.gainDb, 8);
    expect(bad.gainDb, isNull);
    expect(pref.value, 8);
    fail = false;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('设置页'), findsOneWidget);
    expect(bad.gainDb, 8);
  });
}
