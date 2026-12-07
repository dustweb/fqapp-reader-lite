import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/player_page.dart';

import 'support/controlled_player.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          (call) async => null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          null,
        );
  });

  testWidgets('legacy automatic PiP opt-in stays off while manual PiP works', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({
      'player_floating_window_enabled': true,
      'player_picture_in_picture_auto_enter': true,
    });
    const channel = MethodChannel('app/pip');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return true;
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flush(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      debugDefaultTargetPlatformOverride = null;
    });
    final player = ControlledNativePlayer();
    await tester.pumpWidget(
      _app(store: ControlledReaderStore(), player: player),
    );
    await _flush(tester);
    await _flush(tester);
    expect(player.isPlaying, isTrue);
    final updates = calls.where((call) => call.method == 'update');
    expect(updates, isNotEmpty);
    expect(updates.every((call) => call.arguments['auto'] == false), isTrue);
    expect(calls.where((call) => call.method == 'enter'), isEmpty);

    await tester.tap(find.byKey(const ValueKey('player-pip-button')));
    await _flush(tester);
    expect(calls.last.method, 'enter');
    expect(calls[calls.length - 2].method, 'update');
    expect(calls[calls.length - 2].arguments['auto'], isFalse);
    expect(player.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('legacy floating opt-in cannot start a background window', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({
      'player_floating_window_enabled': true,
      'player_picture_in_picture_auto_enter': false,
    });
    final nativeCalls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/native_player'),
      (call) async {
        nativeCalls.add(call.method);
        if (call.method == 'allocateFloatingOwner') return 1;
        if (call.method == 'canDrawOverlays') return true;
        return null;
      },
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flush(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      debugDefaultTargetPlatformOverride = null;
    });
    final player = _FloatingCapablePlayer();
    await tester.pumpWidget(
      _app(store: ControlledReaderStore(), player: player),
    );
    await _flush(tester);
    expect(player.isPlaying, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await _flush(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await _flush(tester);

    expect(player.isPlaying, isFalse);
    for (final method in [
      'allocateFloatingOwner',
      'canDrawOverlays',
      'startFloating',
      'showFloating',
    ]) {
      expect(nativeCalls, isNot(contains(method)));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'visible Windows window autoplays while it has no keyboard focus',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      final player = ControlledNativePlayer();
      try {
        await tester.pumpWidget(
          _app(store: ControlledReaderStore(), player: player),
        );
        await _flush(tester);
        expect(player.isPlaying, isTrue);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await _flush(tester);
        expect(player.isPlaying, isFalse);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await _flush(tester);
        expect(player.isPlaying, isTrue);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await _flush(tester);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('playback statistics reject restore and seek jumps', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flush(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(null);
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    final store = ControlledReaderStore();
    final player = ControlledNativePlayer()
      ..totalDuration = const Duration(minutes: 10);
    await tester.pumpWidget(_app(store: store, player: player));
    await _flush(tester);
    expect(player.isPlaying, isTrue);

    // A restore/seek jump must never be counted as newly watched time.
    player.emitPosition(const Duration(seconds: 300));
    await _flush(tester);

    // The production accumulator is a Stopwatch, so only real wall-clock
    // playback advances it; the virtual test clock above does not.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await _flush(tester);

    expect(store.entry?['position'], 300);
    expect(store.seconds, greaterThan(0));
    expect(store.seconds, lessThan(30));

    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
}

class _FloatingCapablePlayer extends ControlledNativePlayer {
  @override
  int get playerId => 73;
}

Map<String, dynamic> _source(String id) => {
  'video_url': 'https://example.invalid/$id.mp4',
};

Widget _app({
  required ControlledReaderStore store,
  required ControlledNativePlayer player,
}) => MaterialApp(
  home: PlayerPage(
    bookId: 'stats-book',
    title: '统计测试',
    eps: [
      Chapter(itemId: '1', title: '第 1 集', volumeName: ''),
      Chapter(itemId: '2', title: '第 2 集', volumeName: ''),
    ],
    startIndex: 0,
    historyStore: store,
    contentLoader: (chapter) async => _source(chapter.itemId),
    playerFactory: () => player,
  ),
);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}
