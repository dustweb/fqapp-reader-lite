import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/video_fit.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:fqapp/services/player_preferences.dart';
import 'package:fqapp/services/player_style_config.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/fakes.dart';

/// 短剧画幅、默认静音和更多面板交互。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // 本套用例验的是深色 V2 面板（画幅/静音行、取消行、药丸拖选）；浅色
    // 分支（style 未下发，发布默认）另有用例覆盖。钉 style=1 走深色支。
    PlayerStyleConfig.instance = const PlayerStyleConfig(morePanelStyle: 1);
    PlayerPanelPreferences.setDefaultMute(true);
  });

  /// 深色 V2 是**底部 sheet** 形态（横屏右侧面板是另一套宫格，见
  /// video_player_chrome_test 的矮窗用例）。测试默认 surface 是 800×600，会被
  /// 判成横屏走到宫格上，所以每条 sheet 用例先钉成竖屏——`setSurfaceSize`
  /// 只能在用例体内调（在 `setUp` 里会触发 `inTest` 断言）。
  void sheetTest(String description, WidgetTesterCallback body) {
    testWidgets(description, (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await body(tester);
    });
  }

  Widget app({
    FakeNativePlayer? nativePlayer,
    VideoFit videoFit = VideoFit.adaptive,
    ValueChanged<VideoFit>? onFit,
    bool defaultMute = true,
    ValueChanged<bool>? onMute,
    bool shortSeries = true,
    VoidCallback? onDanmaku,
    TextScaler textScaler = TextScaler.noScaling,
  }) {
    final player = nativePlayer ?? (FakeNativePlayer()..isPlaying = true);
    addTearDown(player.dispose);
    return MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: textScaler),
        child: child!,
      ),
      home: Scaffold(
        body: VideoPlayerChrome(
          player: player,
          title: '剧',
          episodes: [Chapter(itemId: 'v1', title: '第一集', volumeName: '')],
          currentIndex: 0,
          duration: const Duration(minutes: 2),
          playing: player.isPlaying,
          shortSeries: shortSeries,
          videoFit: videoFit,
          onVideoFitChanged: onFit,
          defaultMute: defaultMute,
          onDefaultMuteChanged: onMute,
          onToggleDanmaku: onDanmaku,
          onSelectEpisode: (_) async {},
          onError: (error) => throw error,
          child: const ColoredBox(color: Colors.black),
        ),
      ),
    );
  }

  Future<void> openMore(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
  }

  sheetTest('the panel carries the video fit and mute rows', (tester) async {
    await tester.pumpWidget(app(onFit: (_) {}, onMute: (_) {}));
    await tester.pumpAndSettle();
    await openMore(tester);
    expect(find.text('画幅'), findsOneWidget);
    expect(find.text('默认静音'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('player-more-video-fit-row')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('player-more-mute-switch')),
      findsOneWidget,
    );
  });

  sheetTest('the rows disappear without their callbacks', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await openMore(tester);
    expect(find.text('画幅'), findsNothing);
    expect(find.text('默认静音'), findsNothing);
  });

  final fitRow = find.byKey(const ValueKey('player-more-video-fit-row'));

  Future<void> chooseFit(WidgetTester tester, VideoFit fit) async {
    await tester.ensureVisible(fitRow);
    await tester.tap(fitRow);
    await tester.pumpAndSettle();
    final option = find.byKey(ValueKey('video-fit-${fit.storageName}'));
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
  }

  sheetTest('the fit picker updates its accessible value only on change', (
    tester,
  ) async {
    final fits = <VideoFit>[];
    final mutes = <bool>[];
    await tester.pumpWidget(app(onFit: fits.add, onMute: mutes.add));
    await tester.pumpAndSettle();
    await openMore(tester);
    await tester.tap(fitRow);
    await tester.pumpAndSettle();
    for (final fit in VideoFit.values) {
      final tile = tester.widget<ListTile>(
        find.byKey(ValueKey('video-fit-${fit.storageName}')),
      );
      expect(tile.selected, fit == VideoFit.adaptive);
    }
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await chooseFit(tester, VideoFit.adaptive);
    expect(fits, isEmpty);
    await chooseFit(tester, VideoFit.fillFrame);
    expect(
      tester.getSemantics(fitRow),
      matchesSemantics(
        label: '画幅',
        value: '等比铺满',
        isButton: true,
        hasTapAction: true,
      ),
    );
    await chooseFit(tester, VideoFit.contain);
    await chooseFit(tester, VideoFit.adaptive);
    expect(fits, [VideoFit.fillFrame, VideoFit.contain, VideoFit.adaptive]);
    await tester.tap(find.byKey(const ValueKey('player-more-mute-row')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('player-more-mute-switch')));
    await tester.pumpAndSettle();
    expect(mutes, [false, true]);
    expect(find.byKey(const ValueKey('player-more-panel')), findsOneWidget);
  });

  testWidgets('landscape side panel can set the portrait fit', (tester) async {
    final fits = <VideoFit>[];
    await tester.pumpWidget(app(onFit: fits.add));
    await tester.pumpAndSettle();
    await openMore(tester);
    await chooseFit(tester, VideoFit.contain);
    expect(fits, [VideoFit.contain]);
    expect(find.text('完整显示'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  sheetTest('retained options follow the official groups and action order', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(onFit: (_) {}, onMute: (_) {}, onDanmaku: () {}),
    );
    await tester.pumpAndSettle();
    await openMore(tester);
    final positions = [
      for (final id in ['video-fit', 'mute', 'danmaku'])
        tester.getTopLeft(find.byKey(ValueKey('player-more-$id-row'))).dy,
    ];
    expect(positions, orderedEquals([...positions]..sort()));
    // 官方 aae.xml 底部整行「取消」（@string/biu）。
    expect(find.text('取消'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('分享'), findsNothing);
    // 倍速入口全页只有一个：这套用例的 surface 是竖屏 catalog 形态，底栏
    // 不显示当前档，入口就留在面板里（点开档位弹层）。
    final panel = find.byKey(const ValueKey('player-more-panel'));
    expect(find.byKey(const ValueKey('player-more-rate-row')), findsOneWidget);
    expect(find.byKey(const ValueKey('player-rate-text')), findsNothing);
    // 档位不再内联铺在面板里：只剩行尾那一个当前档文案。
    expect(find.byKey(const ValueKey('player-more-rate-scroll')), findsNothing);
    expect(
      find.descendant(of: panel, matching: find.text('0.75x')),
      findsNothing,
      reason: '0.75x 档位不该内联在视频设置里',
    );
    expect(
      find.byKey(const ValueKey('player-more-rate-value')),
      findsOneWidget,
    );
  });

  sheetTest('the bottom-bar rate opens its own sheet and persists the pick', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final player = FakeNativePlayer()..isPlaying = true;
    await tester.pumpWidget(app(nativePlayer: player));
    await tester.pumpAndSettle();
    // 底栏「倍速」文字只在清屏态出现（官方：清屏后留这一个入口），它开的
    // 是档位弹层，不是视频设置面板。
    await tester.tap(find.byKey(const ValueKey('player-clear-screen')));
    await tester.pump();
    player.calls.clear();
    await tester.tap(find.byKey(const ValueKey('player-rate-text')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('player-more-panel')), findsNothing);
    expect(find.byKey(const ValueKey('player-rate-sheet')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('player-rate-sheet-4')));
    await tester.pumpAndSettle();
    expect(player.calls, ['rate:2.0']);
    expect(await PlayerPreferences.loadPlaybackRate(), 2);
    expect(find.byKey(const ValueKey('player-rate-sheet')), findsNothing);

    // 换播放器（下一集/重进播放页）沿用已保存的档位，弹层里标的也是它。
    await tester.pumpWidget(const SizedBox.shrink());
    final next = FakeNativePlayer()..isPlaying = true;
    await tester.pumpWidget(app(nativePlayer: next));
    await tester.pumpAndSettle();
    expect(next.rate, 2);
    await tester.tap(find.byKey(const ValueKey('player-clear-screen')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('player-rate-text')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('player-rate-sheet-4')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
  });

  sheetTest('back on the rate sheet applies nothing and keeps the player', (
    tester,
  ) async {
    final player = FakeNativePlayer()..isPlaying = true;
    await tester.pumpWidget(app(nativePlayer: player));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('player-clear-screen')));
    await tester.pump();
    player.calls.clear();
    await tester.tap(find.byKey(const ValueKey('player-rate-text')));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(VideoPlayerChrome), findsOneWidget);
    expect(find.byKey(const ValueKey('player-rate-sheet')), findsNothing);
    expect(player.calls, isEmpty);
    expect(await PlayerPreferences.loadPlaybackRate(), 1);
    expect(tester.takeException(), isNull);
  });

  for (final dismissal in ['outside', 'back', 'swipe']) {
    sheetTest(
      '$dismissal closes only the sheet and preserves paused clear screen',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final player = FakeNativePlayer()..isPlaying = false;
        final position = player.position;
        await tester.pumpWidget(app(nativePlayer: player));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('player-clear-screen')));
        await tester.pump();
        // 清屏态下唯一的设置入口是底栏「倍速」文字，它开的是档位弹层。
        await tester.tap(find.byKey(const ValueKey('player-rate-text')));
        await tester.pumpAndSettle();
        player.calls.clear();
        switch (dismissal) {
          case 'outside':
            await tester.tapAt(const Offset(200, 180));
          case 'back':
            await tester.binding.handlePopRoute();
          case 'swipe':
            await tester.fling(
              find.byKey(const ValueKey('player-option-drag-handle')),
              const Offset(0, 250),
              1200,
            );
        }
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 4));
        expect(find.byKey(const ValueKey('player-rate-sheet')), findsNothing);
        expect(find.text('恢复'), findsOneWidget);
        expect(player.calls, isEmpty);
        expect(player.isPlaying, isFalse);
        expect(player.position, position);
        await tester.tap(find.text('恢复'));
        await tester.pump();
        expect(find.byTooltip('更多'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  sheetTest('rotation resizes the sheet and keeps fit state and reachability', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fits = <VideoFit>[];
    var danmakuToggles = 0;
    await tester.pumpWidget(
      app(onFit: fits.add, onMute: (_) {}, onDanmaku: () => danmakuToggles++),
    );
    await tester.pumpAndSettle();
    await openMore(tester);
    await chooseFit(tester, VideoFit.fillFrame);
    for (final size in [const Size(800, 360), const Size(360, 800)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpAndSettle();
      final bounds = tester.getRect(
        find.byKey(const ValueKey('player-more-panel')),
      );
      expect(bounds.width, size.width);
      expect(bounds.height, lessThanOrEqualTo(size.height * .6));
      expect(bounds.bottom, size.height);
      expect(
        tester
            .widget<Semantics>(
              find.byKey(const ValueKey('player-more-video-fit-row')),
            )
            .properties
            .value,
        '等比铺满',
      );
      expect(tester.takeException(), isNull);
    }
    await tester.ensureVisible(
      find.byKey(const ValueKey('player-more-danmaku-row')),
    );
    await tester.tap(find.byKey(const ValueKey('player-more-danmaku-row')));
    await tester.pumpAndSettle();
    expect(danmakuToggles, 1);
    expect(fits, [VideoFit.fillFrame]);
  });

  sheetTest('large text in a short window keeps all local controls reachable', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final mutes = <bool>[];
    var danmakuToggles = 0;
    await tester.pumpWidget(
      app(
        textScaler: TextScaler.linear(2.5),
        onFit: (_) {},
        onMute: mutes.add,
        onDanmaku: () => danmakuToggles++,
      ),
    );
    await tester.pumpAndSettle();
    await openMore(tester);
    await chooseFit(tester, VideoFit.fillFrame);
    expect(find.text('等比铺满'), findsOneWidget);
    for (final id in ['mute', 'danmaku']) {
      final row = find.byKey(ValueKey('player-more-$id-row'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
    }
    expect(mutes, [false]);
    expect(danmakuToggles, 1);
    // 面板里只有倍速「入口行」，没有内联档位：大字号下面板不会被药丸行
    // 撑高到滚不到底，开关行仍都点得到。
    final panel = find.byKey(const ValueKey('player-more-panel'));
    expect(
      find.descendant(of: panel, matching: find.text('倍速')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: panel, matching: find.text('0.75x')),
      findsNothing,
    );
    expect(find.descendant(of: panel, matching: find.text('3x')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test(
    'video fit defaults to automatic and respects explicit legacy choices',
    () async {
      for (final sample in [
        (<String, Object>{}, VideoFit.adaptive),
        ({'is_fill_screen': false}, VideoFit.contain),
        ({'is_fill_screen': true}, VideoFit.fillFrame),
        ({PlayerPanelPreferences.videoFitKey: 'unknown'}, VideoFit.adaptive),
      ]) {
        SharedPreferences.setMockInitialValues(sample.$1);
        PlayerPanelPreferences.loadVideoFit(
          await SharedPreferences.getInstance(),
        );
        expect(PlayerPanelPreferences.videoFit.value, sample.$2);
      }
    },
  );

  test(
    'saved fit survives reload and takes precedence over the legacy switch',
    () async {
      SharedPreferences.setMockInitialValues({'is_fill_screen': true});
      final preferences = await SharedPreferences.getInstance();
      for (final fit in VideoFit.values) {
        expect(await PlayerPanelPreferences.saveVideoFit(fit), isTrue);
        expect(
          preferences.getString(PlayerPanelPreferences.videoFitKey),
          fit.storageName,
        );
        PlayerPanelPreferences.videoFit.value = fit == VideoFit.adaptive
            ? VideoFit.contain
            : VideoFit.adaptive;
        await preferences.reload();
        PlayerPanelPreferences.loadVideoFit(preferences);
        expect(PlayerPanelPreferences.videoFit.value, fit);
      }
    },
  );

  test('default mute is memory-only and starts enabled', () {
    // 官方不落盘（tm3/b 的静态字段），重启回到初始值。
    expect(PlayerPanelPreferences.defaultMute, isTrue);
    PlayerPanelPreferences.setDefaultMute(false);
    expect(PlayerPanelPreferences.defaultMute, isFalse);
  });
}
