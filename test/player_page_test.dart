import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/models/video_fit.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/pip_service.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:fqapp/services/player_style_config.dart';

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
    PipService.instance.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          null,
        );
  });

  List<MethodCall> capturePipCalls(WidgetTester tester) {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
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
    return calls;
  }

  testWidgets('legacy automatic PiP opt-in stays off while manual PiP works', (
    tester,
  ) async {
    final calls = capturePipCalls(tester);
    SharedPreferences.setMockInitialValues({
      'player_floating_window_enabled': true,
      'player_picture_in_picture_auto_enter': true,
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

  testWidgets(
    'short series PiP reports only visible video pixels on update and enter',
    (tester) async {
      const pixels = Size(1260, 2800);
      const dpr = 3.0;
      final previousFit = PlayerPanelPreferences.videoFit.value;
      final previousStyle = PlayerStyleConfig.instance;
      PlayerStyleConfig.instance = const PlayerStyleConfig(
        useNewPlayerBottomStyle: true,
      );
      addTearDown(() async {
        PlayerStyleConfig.instance = previousStyle;
        PlayerPanelPreferences.videoFit.value = previousFit;
        tester.view.resetPadding();
        tester.view.resetViewPadding();
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.display.resetSize();
        await tester.binding.setSurfaceSize(null);
      });
      final calls = capturePipCalls(tester);
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = tester.view.display.size = pixels;
      tester.view.padding = tester.view.viewPadding = const FakeViewPadding(
        top: 72,
        bottom: 48,
      );
      await tester.binding.setSurfaceSize(pixels / dpr);
      await PlayerPanelPreferences.saveVideoFit(VideoFit.adaptive);
      final player = ControlledNativePlayer()
        ..width = 1080
        ..height = 1920
        ..totalDuration = const Duration(minutes: 1);
      await tester.pumpWidget(
        _app(store: ControlledReaderStore(), player: player, shortSeries: true),
      );
      await _flush(tester);
      await _flush(tester);

      Future<void> checkSourceRect(Rect visible) async {
        final expected = {
          'left': (visible.left * dpr).round(),
          'top': (visible.top * dpr).round(),
          'right': (visible.right * dpr).round(),
          'bottom': (visible.bottom * dpr).round(),
        };
        expect(calls.last.method, 'update');
        expect(calls.last.arguments['sourceRect'], expected);
        calls.clear();
        await tester.tap(find.byKey(const ValueKey('player-pip-button')));
        await _flush(tester);
        expect(calls.last.method, 'enter');
        final update = calls[calls.length - 2];
        expect(update.method, 'update');
        expect(update.arguments['sourceRect'], expected);
        calls.clear();
      }

      final frame = find.byKey(const ValueKey('video-frame'));
      final viewport = tester.getRect(
        find.ancestor(of: frame, matching: find.byType(Stack)).first,
      );
      final adaptive = tester.getRect(frame);
      expect(adaptive.left, lessThan(viewport.left));
      expect(adaptive.right, greaterThan(viewport.right));
      await checkSourceRect(adaptive.intersect(viewport));

      final clear = find.byKey(const ValueKey('player-clear-screen'));
      await tester.tap(clear);
      await _flush(tester);
      final cleared = tester.getRect(
        find.ancestor(of: frame, matching: find.byType(Stack)).first,
      );
      expect(cleared.bottom, greaterThan(viewport.bottom));
      expect(calls.last.method, 'update');
      expect(
        calls.last.arguments['sourceRect']['bottom'],
        (tester.getRect(frame).intersect(cleared).bottom * dpr).round(),
      );
      calls.clear();
      await tester.tap(clear);
      await _flush(tester);
      expect(
        calls.last.arguments['sourceRect']['bottom'],
        (viewport.bottom * dpr).round(),
      );

      await PlayerPanelPreferences.saveVideoFit(VideoFit.contain);
      await _flush(tester);
      final contained = tester.getRect(frame);
      expect(contained.height, lessThan(viewport.height));
      await checkSourceRect(contained);

      // 纵向裁剪发生在屏幕内的选集栏上方，仅用屏幕边界裁切会多报高度。
      player.emitVideoSize(1080, 2400);
      await PlayerPanelPreferences.saveVideoFit(VideoFit.fillFrame);
      await _flush(tester);
      expect(viewport.bottom, lessThan(pixels.height / dpr));
      expect(tester.getRect(frame).bottom, greaterThan(viewport.bottom));
      await checkSourceRect(viewport);
      expect(tester.takeException(), isNull);
    },
  );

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

  testWidgets(
    'Android full-page playback uses Texture and switches to Hybrid Composition PiP surface on demand',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await tester.binding.setSurfaceSize(const Size(800, 450));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final originalStyle = PlayerStyleConfig.instance;
      PlayerStyleConfig.instance = const PlayerStyleConfig(
        useNewPlayerBottomStyle: true,
        morePanelStyle: 1,
      );
      const pipChannel = MethodChannel('app/pip');
      final platformViewCreates = <MethodCall>[];
      final platformViewTouches = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pipChannel,
        (call) async => true,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async {
          switch (call.method) {
            case 'create':
              platformViewCreates.add(call);
              return 1;
            case 'resize':
              final args = call.arguments as Map<Object?, Object?>;
              return <String, double>{
                'width': (args['width'] as num).toDouble(),
                'height': (args['height'] as num).toDouble(),
              };
            case 'touch':
              platformViewTouches.add(call);
              return null;
            default:
              return null;
          }
        },
      );
      addTearDown(() async {
        PlayerStyleConfig.instance = originalStyle;
        PipService.instance.inPictureInPicture.value = false;
        await tester.pumpWidget(const SizedBox.shrink());
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 350));
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pipChannel,
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        );
        await tester.binding.setSurfaceSize(null);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        debugDefaultTargetPlatformOverride = null;
      });

      final player = _FloatingCapablePlayer();
      await tester.pumpWidget(
        _app(
          store: ControlledReaderStore(),
          player: player,
          shortSeries: true,
          openFullScreen: true,
        ),
      );
      await _flush(tester);
      await _flush(tester);

      // Normal full-page Android playback renders directly to Texture so
      // TLHC AndroidView(SurfaceView) cannot block first-frame rendering.
      final textureFinder = find.byKey(const ValueKey('player-texture'));
      expect(textureFinder, findsOneWidget);
      expect(find.byKey(const ValueKey('pip-player-surface-73')), findsNothing);
      expect(find.byKey(const ValueKey('landscape-play')), findsOneWidget);
      expect(player.isPlaying, isTrue);

      final center = tester.getCenter(textureFinder);
      player.calls.clear();

      // Single tap directly on the video frame must hide controls without
      // toggling playback.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('landscape-play')), findsNothing);
      expect(player.isPlaying, isTrue);
      expect(
        player.calls.where((call) => call == 'pause' || call == 'play'),
        isEmpty,
      );

      // Single tap again must reopen controls without toggling playback.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('landscape-play')), findsOneWidget);
      expect(player.isPlaying, isTrue);
      expect(
        player.calls.where((call) => call == 'pause' || call == 'play'),
        isEmpty,
      );

      // Controls auto-hide after 3 seconds of uninterrupted playback.
      await tester.pump(const Duration(seconds: 3, milliseconds: 100));
      expect(find.byKey(const ValueKey('landscape-play')), findsNothing);
      expect(platformViewTouches, isEmpty);

      // Entering PiP mounts the Hybrid Composition PlatformView surface, and
      // leaving PiP returns cleanly to Texture.
      PipService.instance.inPictureInPicture.value = true;
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('pip-player-surface-73')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('player-texture')), findsNothing);
      expect(platformViewCreates, isNotEmpty);
      expect(
        (platformViewCreates.last.arguments as Map<Object?, Object?>)['hybrid'],
        isTrue,
      );

      PipService.instance.inPictureInPicture.value = false;
      await _flush(tester);
      expect(find.byKey(const ValueKey('player-texture')), findsOneWidget);
      expect(find.byKey(const ValueKey('pip-player-surface-73')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Android full-page portrait playback uses Texture and single taps toggle playback',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await tester.binding.setSurfaceSize(const Size(400, 800));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final originalStyle = PlayerStyleConfig.instance;
      PlayerStyleConfig.instance = const PlayerStyleConfig(
        useNewPlayerBottomStyle: true,
        morePanelStyle: 1,
      );
      const pipChannel = MethodChannel('app/pip');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pipChannel,
        (call) async => true,
      );
      addTearDown(() async {
        PlayerStyleConfig.instance = originalStyle;
        await tester.pumpWidget(const SizedBox.shrink());
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 350));
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pipChannel,
          null,
        );
        await tester.binding.setSurfaceSize(null);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        debugDefaultTargetPlatformOverride = null;
      });

      final player = _FloatingCapablePlayer();
      await tester.pumpWidget(
        _app(store: ControlledReaderStore(), player: player, shortSeries: true),
      );
      await _flush(tester);
      await _flush(tester);

      final textureFinder = find.byKey(const ValueKey('player-texture'));
      expect(textureFinder, findsOneWidget);
      expect(find.byKey(const ValueKey('pip-player-surface-73')), findsNothing);
      final center = tester.getCenter(textureFinder);
      expect(player.isPlaying, isTrue);

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      expect(player.isPlaying, isFalse);

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      expect(player.isPlaying, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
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
  bool shortSeries = false,
  bool openFullScreen = false,
}) => MaterialApp(
  home: PlayerPage(
    bookId: 'stats-book',
    title: '统计测试',
    eps: [
      Chapter(itemId: '1', title: '第 1 集', volumeName: ''),
      Chapter(itemId: '2', title: '第 2 集', volumeName: ''),
    ],
    startIndex: 0,
    shortSeries: shortSeries,
    openFullScreen: openFullScreen,
    historyStore: store,
    seriesLoader: (_) async => SeriesDetail.empty,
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
