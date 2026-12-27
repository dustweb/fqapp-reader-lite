import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/models/video_fit.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:fqapp/services/player_preferences.dart';
import 'package:fqapp/services/player_style_config.dart';
import 'package:fqapp/widgets/player/story_player_panel.dart';
import 'package:fqapp/widgets/player/story_seek_bar.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/controlled_player.dart';

void main() {
  setUp(() async {
    // 模拟从旧版显式选择「完整显示」的用户升级。
    SharedPreferences.setMockInitialValues({'is_fill_screen': false});
    PlayerPanelPreferences.loadVideoFit(await SharedPreferences.getInstance());
    // 生产 config.json 发新底栏（use_new_player_bottom_style=true）；测试
    // 默认值是旧栏，而旧栏在 o.W7() 下进页即清屏，会压掉本套要验的控件。
    // 面板用例验深色 V2（画幅/静音行），钉 style=1；浅色分支另有覆盖。
    PlayerStyleConfig.instance = const PlayerStyleConfig(
      useNewPlayerBottomStyle: true,
      morePanelStyle: 1,
    );
    PlayerPanelPreferences.setDefaultMute(true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          (call) async => null,
        );
  });

  tearDown(() {
    PlayerStyleConfig.instance = PlayerStyleConfig.defaults;
    PlayerPanelPreferences.setDefaultMute(true);
    debugOnRebuildDirtyWidget = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          null,
        );
  });

  for (final panelOpen in [false, true]) {
    testWidgets(
      'position ticks update progress without rebuilding the page (panel: $panelOpen)',
      (tester) async {
        final player = await _mount(tester);
        if (panelOpen) {
          await tester.tap(find.byKey(const ValueKey('player-catalog-bar')));
          // 打开动画 200ms；面板开着时当前集的循环声波 Lottie 让 settle 永不
          // 结束，只能用固定 pump（对照文档 §26）。首段带时长的 pump 是动画
          // ticker 的首个 tick，elapsed 被起点捕获吃掉，必须再给足时长并补
          // 一帧，把 _animatePanel 收尾的 setState 也 flush 掉。
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump(const Duration(milliseconds: 150));
          await tester.pump(const Duration(milliseconds: 150));
          await tester.pump();
        }
        final builds = _recordBuilds();
        for (var tick = 1; tick <= 10; tick++) {
          player.emitPosition(Duration(seconds: tick));
          await tester.pump(const Duration(milliseconds: 200));
        }
        debugOnRebuildDirtyWidget = null;
        debugPrint('rendering: progress panel=$panelOpen $builds');
        if (!panelOpen) {
          expect(
            tester.widget<StorySeekBar>(find.byType(StorySeekBar)).value,
            closeTo(10 / 120, .0001),
          );
        } else {
          expect(find.byKey(const ValueKey('story-panel')), findsOneWidget);
          // 官方无右上角关闭钮：点遮罩关（`AnimationBottomDialog:604`）。
          final panelTop = tester
              .getTopLeft(find.byKey(const ValueKey('story-panel')))
              .dy;
          await tester.tapAt(Offset(200, panelTop - 60));
          await tester.pumpAndSettle();
          expect(
            tester.widget<StorySeekBar>(find.byType(StorySeekBar)).value,
            closeTo(10 / 120, .0001),
          );
        }
        expect(builds['PlayerPage'] ?? 0, 0);
        expect(builds['VideoPlayerChrome'] ?? 0, 0);
        expect(builds['StoryPlayerPanel'] ?? 0, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'more settings preserve the paused page, position and clear screen',
    (tester) async {
      final originalStyle = PlayerStyleConfig.instance;
      PlayerStyleConfig.instance = const PlayerStyleConfig(
        useNewPlayerBottomStyle: true,
        morePanelStyle: 1,
      );
      addTearDown(() => PlayerStyleConfig.instance = originalStyle);
      PlayerPanelPreferences.resetVolumeForTesting();
      addTearDown(PlayerPanelPreferences.resetVolumeForTesting);
      final player = await _mount(tester, shortSeries: true);
      player.emitPosition(const Duration(seconds: 35));
      await player.pause();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('player-clear-screen')));
      await tester.pump();
      // 清屏态：底栏「设置」进视频设置，底栏「倍速」开档位弹层。
      await tester.tap(find.byKey(const ValueKey('player-settings-text')));
      await tester.pumpAndSettle();
      player.calls.clear();
      await tester.tap(find.byKey(const ValueKey('player-more-video-fit-row')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('video-fit-cover')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('player-more-mute-row')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<VideoPlayerChrome>(find.byType(VideoPlayerChrome))
            .videoFit,
        VideoFit.fillFrame,
      );
      final preferences = await SharedPreferences.getInstance();
      expect(
        preferences.getString(PlayerPanelPreferences.videoFitKey),
        'cover',
      );
      expect(PlayerPanelPreferences.defaultMute, isFalse);
      // 档位不铺在面板里：收面板后走底栏的档位弹层。
      expect(find.byKey(const ValueKey('player-more-rate-row')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('player-more-cancel')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('player-rate-text')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('player-rate-sheet-4')));
      await tester.pumpAndSettle();
      // 关闭「默认静音」且从未选过音量：恢复到 50%，不是系统满音量。
      expect(player.calls, ['volume:0.5', 'rate:2.0']);
      expect(player.isPlaying, isFalse);
      expect(player.position, const Duration(seconds: 35));
      expect(find.text('恢复'), findsOneWidget);
      expect(await PlayerPreferences.loadPlaybackRate(), 2);
      await tester.tap(find.byKey(const ValueKey('player-settings-text')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Semantics>(
              find.byKey(const ValueKey('player-more-video-fit-row')),
            )
            .properties
            .value,
        '等比铺满',
      );
      expect(
        tester
            .widget<Semantics>(
              find.byKey(const ValueKey('player-more-mute-row')),
            )
            .properties
            .toggled,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the portrait player resizes a single live texture for all three fits',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      PlayerPanelPreferences.loadVideoFit(
        await SharedPreferences.getInstance(),
      );
      PlayerStyleConfig.instance = const PlayerStyleConfig(
        useNewPlayerBottomStyle: true,
      );
      // 留出进度条后仍足够高，能区分自动适配的 12% 裁剪上限和等比铺满。
      const size = Size(420, 960);
      final player = await _mount(tester, shortSeries: true, window: size);
      final texture = find.byKey(const ValueKey('player-texture'));
      final box = tester.renderObject<TextureBox>(texture);
      final calls = List<String>.of(player.calls);
      final viewportHeight = size.height - 90;
      void checkFrame(double width, {bool fullScreen = false}) {
        final rect = tester.getRect(texture);
        expect(rect.width, closeTo(width, .01));
        expect(rect.height, closeTo(width * 16 / 9, .01));
        expect(rect.center.dx, closeTo(size.width / 2, .01));
        expect(
          rect.center.dy,
          closeTo((fullScreen ? size.height : viewportHeight) / 2, .01),
        );
        expect(tester.renderObject<TextureBox>(texture), same(box));
        expect(player.calls, calls);
      }

      checkFrame(size.width / .88);
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      for (final fit in [
        VideoFit.contain,
        VideoFit.fillFrame,
        VideoFit.adaptive,
      ]) {
        await tester.tap(
          find.byKey(const ValueKey('player-more-video-fit-row')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('video-fit-${fit.storageName}')));
        await tester.pumpAndSettle();
        checkFrame(switch (fit) {
          VideoFit.contain => size.width,
          VideoFit.fillFrame => viewportHeight * 9 / 16,
          VideoFit.adaptive => size.width / .88,
        });
      }
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('player-fullscreen-pill')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('player-catalog-bar')), findsNothing);
      checkFrame(size.width / .88, fullScreen: true);
      expect(tester.takeException(), isNull);
    },
  );

  for (final fit in VideoFit.values) {
    for (final (size, scale) in [
      (const Size(360, 740), 1.5),
      (const Size(280, 600), 2.5),
    ]) {
      testWidgets(
        'portrait video clears the controls at ${size.width}dp for $fit',
        (tester) async {
          tester.view.padding = tester.view.viewPadding = const FakeViewPadding(
            top: 24,
            bottom: 24,
          );
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewPadding);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await PlayerPanelPreferences.saveVideoFit(fit);
          await _mount(tester, shortSeries: true, window: size);
          await tester.pump(const Duration(seconds: 5));

          final frame = find.byKey(const ValueKey('video-frame'));
          final viewport = find
              .ancestor(of: frame, matching: find.byType(Stack))
              .first;
          Rect visibleVideo() =>
              tester.getRect(frame).intersect(tester.getRect(viewport));
          final seek = find.byKey(const ValueKey('video-seek'));
          final clear = find.byKey(const ValueKey('player-clear-screen'));
          final video = visibleVideo();
          expect(video.bottom, lessThanOrEqualTo(tester.getTopLeft(seek).dy));
          expect(
            tester.getBottomLeft(seek).dy,
            lessThanOrEqualTo(tester.getTopLeft(clear).dy),
          );
          await tester.tap(clear);
          await tester.pumpAndSettle();
          expect(seek, findsNothing);
          final cleared = visibleVideo();
          expect(cleared.bottom, greaterThan(video.bottom));
          for (final key in [
            'player-rate-text',
            'player-clear-screen',
            'player-settings-text',
          ]) {
            final action = find.byKey(ValueKey(key));
            expect(action.hitTestable(), findsOneWidget);
            final rect = tester.getRect(action);
            expect(rect.top, greaterThanOrEqualTo(cleared.bottom));
            expect(rect.bottom, lessThanOrEqualTo(size.height - 24));
            expect(rect.shortestSide, greaterThanOrEqualTo(48));
          }
          await tester.tap(clear);
          await tester.pumpAndSettle();
          expect(visibleVideo(), video);
          expect(seek.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('portrait video clears the original book card for $fit', (
      tester,
    ) async {
      tester.view.padding = tester.view.viewPadding = const FakeViewPadding(
        top: 24,
        bottom: 24,
      );
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await PlayerPanelPreferences.saveVideoFit(fit);
      await _mount(
        tester,
        shortSeries: true,
        window: const Size(360, 740),
        detail: const SeriesDetail(
          seriesId: 'rendering-book',
          originalBook: SeriesRelateBook(id: '42', title: '原著书名'),
        ),
      );

      final book = find.byKey(const ValueKey('player-original-book'));
      final frame = find.byKey(const ValueKey('video-frame'));
      // 铺满时纹理可以超出裁剪区域，另外两档必须保留完整高度。
      final viewport = find
          .ancestor(of: frame, matching: find.byType(Stack))
          .first;
      final bookTop = tester.getTopLeft(book).dy;
      expect(bookTop, 600);
      expect(tester.getRect(viewport).bottom, closeTo(bookTop, .01));
      final video = tester.getRect(frame);
      expect(video.size.aspectRatio, closeTo(9 / 16, .001));
      if (fit == VideoFit.fillFrame) {
        expect(video.bottom, greaterThan(bookTop));
        expect(tester.widget<Stack>(viewport).clipBehavior, Clip.hardEdge);
      } else {
        expect(video.bottom, closeTo(bookTop, .01));
      }
      final clear = find.byKey(const ValueKey('player-clear-screen'));
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(book, findsNothing);
      expect(tester.getRect(viewport).bottom, 652);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(tester.getRect(viewport).bottom, tester.getTopLeft(book).dy);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'nested player mute survives returning, rotation and episode change',
    (tester) async {
      PlayerPanelPreferences.setDefaultMute(false);
      final first = await _mount(tester, shortSeries: true);
      expect(first.calls, contains('volume:1.0'));
      final route = find.byType(PlayerPage);
      final navigator = Navigator.of(tester.element(route));
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(
            shortSeries: true,
            bookId: 'nested-book',
            title: '同系列短剧',
            eps: [Chapter(itemId: 'nested', title: '第 1 集', volumeName: '')],
            startIndex: 0,
            historyStore: ControlledReaderStore(),
            contentLoader: (_) async => {
              'video_url': 'https://example.invalid/b.mp4',
            },
            playerFactory: ControlledNativePlayer.new,
            seriesLoader: (_) async => SeriesDetail.empty,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<PlayerPage>(route).bookId, 'nested-book');
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('player-more-mute-row')));
      await tester.pumpAndSettle();
      expect(PlayerPanelPreferences.defaultMute, isTrue);
      final cancel = find.byKey(const ValueKey('player-more-cancel'));
      await tester.ensureVisible(cancel);
      await tester.pumpAndSettle();
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pumpAndSettle();
      expect(tester.widget<PlayerPage>(route).bookId, 'rendering-book');
      VideoPlayerChrome chrome() =>
          tester.widget<VideoPlayerChrome>(find.byType(VideoPlayerChrome));
      expect(chrome().defaultMute, isTrue);
      for (final size in [const Size(800, 400), const Size(400, 800)]) {
        await _resize(tester, size);
        await tester.pumpAndSettle();
        expect(chrome().defaultMute, isTrue);
      }
      await _openEpisodePanel(tester);
      await _tapSecondEpisode(tester);
      expect(chrome().currentIndex, 1);
      final next = chrome().player as ControlledNativePlayer;
      expect(next, isNot(same(first)));
      expect(next.calls, containsAllInOrder(['volume:0.0', 'play']));
      expect(chrome().defaultMute, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('panel follows the finger without rebuilding the player chrome', (
    tester,
  ) async {
    await _mount(tester);
    await tester.tap(find.byKey(const ValueKey('player-catalog-bar')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump();
    final panel = find.byKey(const ValueKey('story-panel'));
    final before = tester.getRect(panel);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('story-panel-drag'))),
    );
    // Accept the gesture and unlock expansion before measuring steady dragging.
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    final builds = _recordBuilds();
    for (var frame = 0; frame < 10; frame++) {
      await gesture.moveBy(const Offset(0, -8));
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugOnRebuildDirtyWidget = null;
    debugPrint('rendering: panel drag $builds');
    final after = tester.getRect(panel);
    expect(after.top, lessThan(before.top - 70));
    expect(
      tester.getRect(find.byKey(const ValueKey('video-frame'))).bottom,
      lessThanOrEqualTo(after.top + 1),
    );
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(builds['VideoPlayerChrome'] ?? 0, 0);
    expect(builds['StoryPlayerPanel'] ?? 0, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('continuous seeking only redraws the timeline and commits once', (
    tester,
  ) async {
    final player = await _mount(tester);
    final track = tester.getRect(find.byKey(const ValueKey('video-seek')));
    final gesture = await tester.startGesture(
      Offset(track.left + track.width * .2, track.center.dy),
    );
    await gesture.moveBy(const Offset(25, 0));
    await tester.pump();
    final initial = tester
        .widget<StorySeekBar>(find.byType(StorySeekBar))
        .value;
    final builds = _recordBuilds();
    for (var frame = 0; frame < 10; frame++) {
      await gesture.moveBy(const Offset(4, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugOnRebuildDirtyWidget = null;
    debugPrint('rendering: seek drag $builds');
    final end = tester.widget<StorySeekBar>(find.byType(StorySeekBar)).value;
    expect(end, greaterThan(initial));
    expect(builds['VideoPlayerChrome'] ?? 0, 0);
    expect(builds['PlayerPage'] ?? 0, 0);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      player.calls.where((call) => call.startsWith('seek:')),
      hasLength(1),
    );
    expect(player.position.inMilliseconds, closeTo(end * 120000, 1));
    expect(player.isPlaying, true);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late duration enables seeking using the latest position', (
    tester,
  ) async {
    final player = await _mount(tester, duration: Duration.zero);
    player.emitPosition(const Duration(seconds: 30));
    await tester.pump();
    expect(
      tester.widget<StorySeekBar>(find.byType(StorySeekBar)).enabled,
      false,
    );
    player.totalDuration = const Duration(minutes: 2);
    player.durations.add(player.totalDuration);
    await tester.pump();
    final seek = tester.widget<StorySeekBar>(find.byType(StorySeekBar));
    expect(seek.enabled, true);
    expect(seek.value, .25);
    final builds = _recordBuilds();
    for (var event = 0; event < 5; event++) {
      player.durations.add(player.totalDuration);
      player.playingEvents.add(player.isPlaying);
      await tester.pump();
    }
    debugOnRebuildDirtyWidget = null;
    expect(builds, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final size in [
    const Size(1080, 1920),
    const Size(1920, 1080),
    const Size(1080, 1080),
  ]) {
    testWidgets('panel animation retains the active texture for $size', (
      tester,
    ) async {
      final player = await _mount(tester, videoSize: size);
      final texture = find.byKey(const ValueKey('player-texture'));
      final element = tester.element(texture);
      final box = tester.renderObject<TextureBox>(texture);
      final originalRect = tester.getRect(texture);
      final calls = List<String>.of(player.calls);
      final rectangles = <Rect>{originalRect};

      Future<void> checkFrames() async {
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.element(texture), same(element));
          expect(tester.renderObject<TextureBox>(texture), same(box));
          expect(box.attached, true);
          expect(box.textureId, player.textureId);
          expect(box.freeze, false);
          expect(find.byKey(const ValueKey('player-cover')), findsNothing);
          final rect = tester.getRect(texture);
          rectangles.add(rect);
          expect(rect.width, greaterThan(0));
          expect(rect.height, greaterThan(0));
          expect(rect.width / rect.height, closeTo(size.aspectRatio, .001));
          expect(player.calls, calls);
          expect(player.playing, true);
          expect(tester.takeException(), isNull);
        }
      }

      // Include the frame that inserts/removes the panel, plus repeated cycles.
      for (var cycle = 0; cycle < 3; cycle++) {
        await tester.tap(find.byKey(const ValueKey('player-catalog-bar')));
        await checkFrames();
        expect(find.byKey(const ValueKey('story-panel')), findsOneWidget);
        // 官方无右上角关闭钮：点遮罩关（`AnimationBottomDialog:604`）。
        final panelTop = tester
            .getTopLeft(find.byKey(const ValueKey('story-panel')))
            .dy;
        await tester.tapAt(Offset(200, panelTop - 60));
        await checkFrames();
        expect(find.byKey(const ValueKey('story-panel')), findsNothing);
        expect(tester.getRect(texture), originalRect);
      }
      expect(rectangles.length, greaterThan(10));
    });
  }

  testWidgets('an unknown size fills the screen until the decoder reports', (
    tester,
  ) async {
    final player = await _mount(tester, videoSize: Size.zero, settle: false);
    // 首帧前没有解码尺寸：盒子直接铺满（= 屏幕分辨率），不再盖封面。
    expect(find.byKey(const ValueKey('player-cover')), findsNothing);
    final texture = find.byKey(const ValueKey('player-texture'));
    final before = tester.getRect(texture);

    // Native playback may report its first frame before the video-size event.
    // 尺寸到达后画面按真实比例收窄，仍不出现封面。
    player.emitVideoSize(1920, 1080);
    await tester.pump();
    expect(find.byKey(const ValueKey('player-cover')), findsNothing);
    expect(texture, findsOneWidget);
    expect(tester.getRect(texture).height, lessThan(before.height));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'texture rotation preserves portrait layout through panel animation',
    (tester) async {
      final player = _RotatedPlayer();
      await _mount(tester, player: player);
      final texture = find.byKey(const ValueKey('player-texture'));
      final box = tester.renderObject<TextureBox>(texture);
      final frame = find.byKey(const ValueKey('video-frame'));

      void checkRotation() {
        final rotation = tester.widget<RotatedBox>(
          find.ancestor(of: texture, matching: find.byType(RotatedBox)),
        );
        expect(rotation.quarterTurns, 1);
        // Media3 has already swapped display width/height. RotatedBox gives the
        // decoder texture landscape constraints and presents portrait output.
        expect(box.size.aspectRatio, closeTo(1920 / 1080, .001));
        expect(
          tester.getRect(frame).size.aspectRatio,
          closeTo(1080 / 1920, .001),
        );
      }

      checkRotation();
      await tester.tap(find.byKey(const ValueKey('player-catalog-bar')));
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.renderObject<TextureBox>(texture), same(box));
        checkRotation();
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'switching an episode from the panel restores the resting layout',
    (tester) async {
      await PlayerPanelPreferences.saveVideoFit(VideoFit.adaptive);
      final player = await _mount(tester, shortSeries: true);
      final frame = find.byKey(const ValueKey('video-frame'));
      // 400×800 留出底栏后，9:16 片源刚好能完整显示。换长屏再验证裁切的恢复。
      expect(tester.getSize(frame), const Size(710 * 9 / 16, 710));
      await _resize(tester, const Size(400, 840));
      await tester.pumpAndSettle();
      final initial = tester.getRect(frame);
      expect(initial.width, greaterThan(400));
      expect(initial.size, const Size(750 * 9 / 16, 750));
      await _openEpisodePanel(tester);
      final openRect = tester.getRect(frame);
      // 面板展开时画面被压到上部（transition=1：viewport 只剩面板上方）。
      expect(openRect.height, lessThan(500));
      // 面板里点另一集：收面板动画与换集加载并行——真机上这里出现过
      // 视频停在中间布局、点一下屏幕才恢复的竞态。
      player.emitPosition(const Duration(seconds: 1));
      await _tapSecondEpisode(tester);
      final chrome = tester.widget<VideoPlayerChrome>(
        find.byType(VideoPlayerChrome),
      );
      expect(chrome.currentIndex, 1);
      expect(chrome.videoFit, VideoFit.adaptive);
      expect(chrome.player, isNot(same(player)));
      expect(chrome.player?.isCreated, isTrue);
      expect(find.byKey(const ValueKey('player-texture')), findsOneWidget);

      // 面板必须完全收起，画面回到 rest 布局（与跳集前的静止布局一致）。
      expect(find.byKey(const ValueKey('story-panel-scrim')), findsNothing);
      expect(find.byKey(const ValueKey('story-panel')), findsNothing);
      // 换集不重置自动适配，收起面板后恢复原来的画幅。
      final restored = tester.getRect(frame);
      expect(restored.height, greaterThan(openRect.height));
      expect(restored, initial);
      expect(tester.takeException(), isNull);
    },
  );
}

class _RotatedPlayer extends ControlledNativePlayer {
  @override
  int get videoRotationCorrection => 90;
}

Map<String, int> _recordBuilds() {
  final counts = <String, int>{};
  debugOnRebuildDirtyWidget = (element, builtOnce) {
    if (element.widget is PlayerPage ||
        element.widget is VideoPlayerChrome ||
        element.widget is StoryPlayerPanel ||
        element.widget is StorySeekBar) {
      final name = element.widget.runtimeType.toString();
      counts.update(name, (count) => count + 1, ifAbsent: () => 1);
    }
  };
  return counts;
}

Future<void> _openEpisodePanel(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('player-catalog-bar')));
  // 当前集的声波会一直循环，只推进抽屉展开动画。
  await tester.pump();
  for (final ms in [50, 100, 100, 100, 50]) {
    await tester.pump(Duration(milliseconds: ms));
  }
  await tester.pump();
}

Future<void> _tapSecondEpisode(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('story-episode-1')));
  // 旧播放器的异步释放队列还要推进真实事件循环，不能只推进动画时钟。
  for (var frame = 0; frame < 24; frame++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.pump();
}

Future<void> _resize(WidgetTester tester, Size window) async {
  tester.view.display.size = window;
  tester.view.physicalSize = window;
  await tester.binding.setSurfaceSize(window);
}

Future<ControlledNativePlayer> _mount(
  WidgetTester tester, {
  Duration duration = const Duration(minutes: 2),
  Size videoSize = const Size(1080, 1920),
  Size window = const Size(400, 800),
  SeriesDetail detail = SeriesDetail.empty,
  ControlledNativePlayer? player,
  bool shortSeries = false,
  bool settle = true,
}) async {
  // 每次换集都会销毁上一集的播放器，不能让工厂再次返回已释放的实例。
  final players = <ControlledNativePlayer>[];
  ControlledNativePlayer createPlayer() {
    final instance =
        (players.isEmpty ? player : null) ?? ControlledNativePlayer();
    instance
      ..width = videoSize.width.toInt()
      ..height = videoSize.height.toInt()
      ..totalDuration = duration;
    players.add(instance);
    return instance;
  }

  tester.view.devicePixelRatio = 1;
  await _resize(tester, window);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() async {
    debugOnRebuildDirtyWidget = null;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.binding.setSurfaceSize(null);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.view.display.resetSize();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: PlayerPage(
        shortSeries: shortSeries,
        bookId: 'rendering-book',
        title: '播放渲染测试',
        eps: [
          for (var index = 1; index <= 80; index++)
            Chapter(itemId: '$index', title: '第 $index 集', volumeName: ''),
        ],
        startIndex: 0,
        historyStore: ControlledReaderStore(),
        contentLoader: (chapter) async => {
          'video_url': 'https://example.invalid/${chapter.itemId}.mp4',
        },
        playerFactory: createPlayer,
        seriesLoader: (_) async => detail,
      ),
    ),
  );
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
  return players.first;
}
