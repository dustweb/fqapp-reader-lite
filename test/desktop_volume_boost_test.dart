import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/desktop_volume_boost.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:fqapp/widgets/desktop_volume_control.dart';

void main() {
  late List<List<String>> calls;
  late String gain;
  late DesktopVolumeBoost boost;
  late int changes;

  setUp(() {
    calls = [];
    gain = '0';
    changes = 0;
    boost = DesktopVolumeBoost(
      setProperty: (key, value) async {
        calls.add([key, value]);
        gain = value;
      },
      getProperty: (key) async =>
          key == 'replaygain-fallback' ? '$gain.000000' : '',
      onChanged: () => changes++,
    );
  });
  tearDown(() => boost.dispose());

  test(
    'boost is opt-in, fixed at +6 dB, and does not touch volume or mute',
    () async {
      expect(boost.enabled, isFalse);
      expect(calls, isEmpty);
      expect(await boost.toggle(), isTrue);
      expect(boost.enabled, isTrue);
      expect(calls.single, ['replaygain-fallback', '6']);
      expect(await boost.toggle(), isTrue);
      expect(boost.enabled, isFalse);
      expect(calls.last, ['replaygain-fallback', '0']);
      expect(changes, 2);
    },
  );

  for (final result in ['', '0', 'NaN', 'throw']) {
    test('readback failure rolls back the gain, result="$result"', () async {
      final unavailable = DesktopVolumeBoost(
        setProperty: (key, value) async => calls.add([key, value]),
        getProperty: (_) async =>
            result == 'throw' ? throw StateError('failed') : result,
      );
      addTearDown(unavailable.dispose);
      expect(await unavailable.toggle(), isFalse);
      expect(unavailable.enabled, isFalse);
      expect(unavailable.busy, isFalse);
      expect(calls, [
        ['replaygain-fallback', '6'],
        ['replaygain-fallback', '0'],
      ]);
    });
  }

  test(
    'a rejected disable remains visibly enabled and can be retried',
    () async {
      var actual = '6';
      final stuck = DesktopVolumeBoost(
        setProperty: (_, _) async {},
        getProperty: (_) async => actual,
      );
      addTearDown(stuck.dispose);
      expect(await stuck.toggle(), isTrue);
      expect(await stuck.toggle(), isFalse);
      expect(stuck.enabled, isTrue);
      actual = '0';
      expect(await stuck.toggle(), isTrue);
      expect(stuck.enabled, isFalse);
    },
  );

  test(
    'rapid taps and disposal isolate in-flight gain from the next player',
    () async {
      final gate = Completer<void>();
      var notifications = 0;
      final old = DesktopVolumeBoost(
        setProperty: (key, value) {
          calls.add([key, value]);
          return gate.future;
        },
        getProperty: (_) async => throw StateError('released'),
      )..addListener(() => notifications++);
      final first = old.toggle();
      expect(old.busy, isTrue);
      expect(await old.toggle(), isFalse);
      old.dispose();
      gate.complete();
      expect(await first, isFalse);
      expect(notifications, 1);
      expect(calls, hasLength(1));
      expect(boost.enabled, isFalse);
    },
  );

  final speaker = find.byKey(const ValueKey('desktop-volume-button'));
  final toggle = find.byKey(const ValueKey('desktop-volume-boost'));
  final slider = find.byKey(const ValueKey('desktop-volume-slider'));
  final panel = find.byKey(const ValueKey('desktop-volume-popup'));

  Widget controls(DesktopVolumeBoost? controller) {
    double level = .37;
    return MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: StatefulBuilder(
            builder: (_, setState) => DesktopVolumeControl(
              boost: controller,
              value: level,
              onChanged: (next) => setState(() => level = next),
              unmute: () => .37,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('speaker focus offers keyboard enhancement without muting', (
    tester,
  ) async {
    await tester.pumpWidget(controls(boost));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(speaker)).hasFocus, isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(calls, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pumpAndSettle();
    expect(boost.enabled, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pumpAndSettle();
    expect(boost.enabled, isFalse);
  });

  testWidgets(
    'replacing an unmuted inline player refreshes the next volume step',
    (tester) async {
      PlayerPanelPreferences.resetVolumeForTesting();
      addTearDown(PlayerPanelPreferences.resetVolumeForTesting);
      final other = DesktopVolumeBoost(
        setProperty: (_, _) async {},
        getProperty: (_) async => '0',
      );
      addTearDown(other.dispose);
      double? changed;
      Widget inline(DesktopVolumeBoost instance) => MaterialApp(
        home: Scaffold(
          body: DesktopVideoVolumeButton(
            muted: false,
            boost: instance,
            onChanged: (value) async => changed = value,
          ),
        ),
      );
      await tester.pumpWidget(inline(boost));
      PlayerPanelPreferences.selectVolume(.25);
      await tester.pumpWidget(inline(other));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(speaker),
          scrollDelta: const Offset(0, 20),
        ),
      );
      await tester.pump();
      expect(changed, .2);
      PlayerPanelPreferences.resetVolumeForTesting();
    },
  );

  testWidgets('dragging out past boost mutes without enabling gain', (
    tester,
  ) async {
    await tester.pumpWidget(controls(boost));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(speaker));
    await tester.pumpAndSettle();
    await mouse.moveTo(tester.getCenter(slider));
    await mouse.down(tester.getCenter(slider));
    await tester.pump();
    final outside = tester.getBottomRight(panel) + const Offset(18, 5);
    await mouse.moveTo(outside);
    await tester.pump();
    expect(tester.widget<Slider>(slider).value, 0);
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(toggle, findsNothing);
    expect(calls, isEmpty);
  });

  for (final size in [const Size(300, 169), const Size(800, 600)]) {
    testWidgets('boost stays separate from volume and mute at $size', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(controls(boost));
      await tester.longPress(speaker);
      await tester.pumpAndSettle();
      expect(find.text('增强'), findsOneWidget);
      expect(tester.getRect(panel).top, greaterThanOrEqualTo(0));
      expect(slider.hitTestable(), findsOneWidget);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('+6 dB'), findsOneWidget);
      expect(tester.widget<Slider>(slider).value, .37);
      await tester.tap(speaker);
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(slider).value, 0);
      expect(boost.enabled, isTrue);
      await tester.tap(speaker);
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(slider).value, .37);
      expect(calls, hasLength(1));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('增强'), findsOneWidget);
      expect(tester.widget<Slider>(slider).value, .37);
    });
  }

  testWidgets(
    'unavailable gain leaves a usable slider and reports the failure',
    (tester) async {
      final unavailable = DesktopVolumeBoost(
        setProperty: (_, _) async => throw StateError('unsupported'),
        getProperty: (_) async => '',
      );
      addTearDown(unavailable.dispose);
      await tester.pumpWidget(controls(unavailable));
      await tester.longPress(speaker);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('当前播放器无法开启音量增强'), findsOneWidget);
      expect(slider.hitTestable(), findsOneWidget);
      expect(unavailable.enabled, isFalse);
    },
  );

  testWidgets('changing player while open shows only the current boost', (
    tester,
  ) async {
    await tester.pumpWidget(controls(boost));
    await tester.longPress(speaker);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(boost.enabled, isTrue);
    final other = DesktopVolumeBoost(
      setProperty: (_, _) async {},
      getProperty: (_) async => '',
    );
    addTearDown(other.dispose);
    await tester.pumpWidget(controls(other));
    await tester.pumpAndSettle();
    expect(find.text('增强'), findsOneWidget);
    await tester.pumpWidget(controls(null));
    await tester.pumpAndSettle();
    expect(toggle, findsNothing);
    expect(slider, findsOneWidget);
    expect(calls, hasLength(1));
  });
}
