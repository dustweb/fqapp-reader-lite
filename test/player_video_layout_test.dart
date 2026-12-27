import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/widgets/player/player_video_layout.dart';

/// The official feed card fills its frame (`cq3/o.java:181`, mode 4) and only
/// demotes a source whose width/height ratio reaches `landscapeRatio`
/// (`:201-226`, default 1.666 — `ShortVideoCropConfig.java:105-109`).
void main() {
  const window = Size(400, 800);
  const insets = EdgeInsets.zero;

  PlayerVideoLayout layout(Size source, {VideoFit fit = VideoFit.fillFrame}) =>
      PlayerVideoLayout.calculate(
        window: window,
        insets: insets,
        videoSize: source,
        fit: fit,
        fullScreen: true,
      );

  test('a portrait source fills the frame and keeps its ratio', () {
    final result = layout(const Size(1080, 1920));
    expect(result.video.width / result.video.height, closeTo(9 / 16, .0001));
    // Fill: at least the frame on both axes, so the caller clips the overflow.
    expect(result.video.width, greaterThanOrEqualTo(result.viewport.width));
    expect(result.video.height, greaterThanOrEqualTo(result.viewport.height));
    expect(result.video.center, result.viewport.center);
  });

  test('a wide source is pinned to the frame width instead', () {
    for (final source in [const Size(1920, 1080), const Size(1280, 720)]) {
      final result = layout(source);
      expect(
        result.video.width / result.video.height,
        closeTo(source.aspectRatio, .0001),
      );
      // Fit width: the whole picture stays inside, letterboxed vertically.
      expect(
        result.video.width,
        lessThanOrEqualTo(result.viewport.width + .01),
      );
      expect(
        result.video.height,
        lessThanOrEqualTo(result.viewport.height + .01),
      );
      expect(result.video.center, result.viewport.center);
    }
  });

  test('the 1.666 boundary decides between fill and fit width', () {
    // 官方 `cq3/o.java:204` 是 `f >= landscapeRatio` 才降级，所以恰好等于
    // 阈值时已经算横版片源，只有严格小于才继续 fill。
    expect(PlayerVideoLayout.fillsFrame(const Size(1665, 1000)), isTrue);
    expect(PlayerVideoLayout.fillsFrame(const Size(1666, 1000)), isFalse);
    expect(PlayerVideoLayout.landscapeRatio, 1.666);
    final below = layout(const Size(1665, 1000));
    expect(below.video.height, greaterThanOrEqualTo(below.viewport.height));
    final above = layout(const Size(1666, 1000));
    expect(above.video.height, lessThan(below.viewport.height));
  });

  test('an unknown size covers the viewport until the decoder reports', () {
    // 首帧前没有解码尺寸：盒子按屏幕排（封面铺满整块），不能按 9:16 兜底
    // 先摆一条竖图——那样横版剧一进页就按竖版排，出画面再改大小。
    final result = layout(Size.zero);
    expect(result.video, result.viewport);
  });
  test('fit contain always keeps the picture inside', () {
    // The full page player keeps this behaviour: its panel shrinks the
    // viewport, and a filled picture would be cropped under the sheet.
    final result = layout(const Size(1080, 1920), fit: VideoFit.contain);
    expect(result.video.width, lessThanOrEqualTo(result.viewport.width + .01));
    expect(
      result.video.height,
      lessThanOrEqualTo(result.viewport.height + .01),
    );
    expect(result.video.width / result.video.height, closeTo(9 / 16, .0001));
    // A wide source fits the same way, so the two modes only differ on the
    // sources the official client fills.
    final wide = layout(const Size(1920, 1080), fit: VideoFit.contain);
    expect(wide.video.width, lessThanOrEqualTo(wide.viewport.width + .01));
    expect(wide.video.height, lessThanOrEqualTo(wide.viewport.height + .01));
  });

  test('an extreme narrow source stays finite', () {
    // A decoder is free to report something absurd; filling multiplies the
    // frame by the source ratio, so this must not produce NaN or an exception.
    final result = layout(const Size(16, 4096));
    expect(result.video.width, greaterThanOrEqualTo(result.viewport.width));
    expect(result.video.height, greaterThanOrEqualTo(result.viewport.height));
    expect(result.video.width.isFinite && result.video.height.isFinite, isTrue);
    expect(result.video.width / result.video.height, closeTo(16 / 4096, .0001));
  });

  test('an unknown size answers fill the same way in both entry points', () {
    // `calculate` 把未知尺寸直接铺满视口（= fill），所以 `fillsFrame` 的
    // 9:16 兜底不能反着答：调用方用它判「要不要裁切」时两者得一致。
    expect(PlayerVideoLayout.fillsFrame(Size.zero), isTrue);
    expect(PlayerVideoLayout.sourceSize(Size.zero), const Size(9, 16));
    final result = layout(Size.zero);
    expect(result.video.width, result.viewport.width);
  });

  test('the square source fills like any other non-wide source', () {
    final result = layout(const Size(1080, 1080));
    expect(result.video.width, closeTo(result.video.height, .0001));
    expect(result.video.height, greaterThanOrEqualTo(result.viewport.height));
  });

  group('短剧画幅', () {
    PlayerVideoLayout drama({
      Size window = const Size(360, 800),
      Size source = const Size(1080, 1920),
      VideoFit fit = VideoFit.adaptive,
      EdgeInsets insets = EdgeInsets.zero,
      bool fullScreen = false,
      bool windowed = false,
      bool compact = false,
      double panel = 0,
    }) => PlayerVideoLayout.calculate(
      window: window,
      videoSize: source,
      insets: insets,
      fit: fit,
      fullScreen: fullScreen,
      windowed: windowed,
      compact: compact,
      panelFraction: panel,
      shortSeries: true,
    );

    test('浏览时让出底栏，顶部延伸到屏幕边缘，自动在上限内等比铺满', () {
      const safe = EdgeInsets.only(top: 32, bottom: 10);
      final result = drama(insets: safe);
      expect(result.viewport, const Rect.fromLTWH(0, 0, 360, 726));
      expect(result.video.height, closeTo(726, .001));
      expect(result.video.width, closeTo(726 * 9 / 16, .001));
      expect(result.video.center, result.viewport.center);
      expect(1 - 360 / result.video.width, lessThan(.12));
      final complete = drama(insets: safe, fit: VideoFit.contain);
      expect(complete.video, const Rect.fromLTWH(0, 43, 360, 640));
    });

    test('1260×2800 全屏自动最多裁两侧各 6%，手动铺满可以超出上限', () {
      const screen = Size(1260, 2800);
      final auto = drama(window: screen, fullScreen: true);
      expect(auto.video.width, closeTo(1260 / .88, .001));
      expect(auto.video.height, closeTo(2240 / .88, .001));
      expect(auto.video.left / auto.video.width, closeTo(-.06, .0001));
      expect(auto.video.center, auto.viewport.center);
      final cover = drama(
        window: screen,
        fit: VideoFit.fillFrame,
        fullScreen: true,
      );
      expect(cover.video.size, const Size(1575, 2800));
      expect(cover.video.center, auto.video.center);
      final complete = drama(
        window: screen,
        fit: VideoFit.contain,
        fullScreen: true,
      );
      expect(complete.video.size, const Size(1260, 2240));
    });

    test('跨过裁切上限时连续缩放，窄片源自动始终保留完整高度', () {
      for (final h in [727.0, 727.3, 728.0, 950.0]) {
        final result = drama(window: Size(360, h), fullScreen: true);
        expect(
          result.video.height,
          closeTo(h < 640 / .88 ? h : 640 / .88, .001),
        );
      }
      final narrow = drama(source: const Size(720, 1920));
      expect(narrow.video.height, narrow.viewport.height);
      expect(narrow.video.width, lessThan(narrow.viewport.width));
    });

    test('即使手动铺满，横版片源、横屏、小窗和分屏都完整显示', () {
      for (final fit in VideoFit.values) {
        for (final layout in [
          drama(fit: fit, source: const Size(1000, 900)),
          drama(fit: fit, source: const Size(1080, 1080)),
          drama(fit: fit, window: const Size(800, 400), fullScreen: true),
          drama(fit: fit, windowed: true, fullScreen: true),
          drama(fit: fit, compact: true),
        ]) {
          expect(
            layout.video.width,
            lessThanOrEqualTo(layout.viewport.width + .01),
          );
          expect(
            layout.video.height,
            lessThanOrEqualTo(layout.viewport.height + .01),
          );
          expect(layout.video.center, layout.viewport.center);
        }
      }
    });

    test('面板展开后画面完整退到安全区和抽屉之间', () {
      final result = drama(
        fit: VideoFit.fillFrame,
        panel: .55,
        insets: const EdgeInsets.only(top: 32),
      );
      expect(result.viewport.top, 32);
      expect(result.video.bottom, closeTo(800 - .55 * 768, .001));
      expect(result.video.width, lessThan(360));
    });
  });

  test(
    'a resized system window contains the full source at any aspect ratio',
    () {
      const display = Size(1600, 900);
      const windows = [
        Size(800, 450), // half-width landscape window
        Size(1600 / 3, 300), // one-third width
        Size(620, 420), // non-16:9 freeform bounds
      ];
      const sources = [Size(1920, 1080), Size(2560, 1080), Size(1440, 1080)];

      for (final window in windows) {
        expect(
          PlayerVideoLayout.isWindowed(window: window, display: display),
          isTrue,
          reason: 'window=$window display=$display',
        );
        for (final source in sources) {
          final result = PlayerVideoLayout.calculate(
            window: window,
            insets: EdgeInsets.zero,
            videoSize: source,
            fit: VideoFit.fillFrame,
            shortSeries: true,
            windowed: true,
            fullScreen: false,
          );
          expect(
            result.video.width / result.video.height,
            closeTo(source.aspectRatio, .0001),
            reason: 'window=$window source=$source',
          );
          expect(
            result.video.width,
            lessThanOrEqualTo(result.viewport.width + .01),
            reason: 'window=$window source=$source',
          );
          expect(
            result.video.height,
            lessThanOrEqualTo(result.viewport.height + .01),
            reason: 'window=$window source=$source',
          );
        }
      }
    },
  );

  test('display-sized portrait with system insets is not a small window', () {
    expect(
      PlayerVideoLayout.isWindowed(
        window: const Size(900, 1550),
        display: const Size(900, 1600),
      ),
      isFalse,
    );
  });

  test(
    'a portrait source in a landscape fullscreen keeps its whole picture',
    () {
      // 修复前会走 fillFrame：9:16 的片子被放大到铺满横屏、两轴都溢出并被裁切
      // （720P 拉大近 3 倍，画面一片糊）。修复后按 contain 居中：高度贴满、
      // 宽度留黑边，比例不变。
      final result = PlayerVideoLayout.calculate(
        window: const Size(800, 400),
        insets: EdgeInsets.zero,
        videoSize: const Size(1080, 1920),
        fit: VideoFit.fillFrame,
        shortSeries: true,
        fullScreen: true,
      );
      expect(result.video.height, closeTo(result.viewport.height, .5));
      expect(result.video.width, lessThan(result.viewport.width));
      expect(result.video.width / result.video.height, closeTo(9 / 16, .0001));
      expect(result.video.center, result.viewport.center);
    },
  );

  test('a side cutout never pushes the picture off center', () {
    // 横握时摄像头/挖孔只在屏幕一侧（`insets.left` 或 `insets.right`）：
    // 画面必须按整窗居中、黑边左右等宽，否则整块画面会被推向另一侧。
    for (final insets in [
      const EdgeInsets.only(left: 44),
      const EdgeInsets.only(right: 44),
      const EdgeInsets.symmetric(horizontal: 32),
    ]) {
      final result = PlayerVideoLayout.calculate(
        window: const Size(800, 400),
        insets: insets,
        videoSize: const Size(1080, 1920),
        fit: VideoFit.contain,
        fullScreen: true,
      );
      expect(result.viewport, Offset.zero & const Size(800, 400));
      expect(result.video.center.dx, closeTo(400, .01));
      expect(
        result.video.left,
        closeTo(800 - result.video.right, .01),
        reason: '左右黑边必须等宽（insets: $insets）',
      );
    }
  });

  group('split geometry', () {
    const phone = Size(407, 904);
    const phoneInsets = EdgeInsets.only(top: 39, bottom: 16);

    test('a wide source always gets the same 16:9 box', () {
      // 16:9、20:9、4:3 都落进同一个盒子：画面自己留黑边，盒子不跟着真实
      // 比例高矮不一（用户抱怨的「20:9 / 4:3 大小看着不美观」）。
      for (final source in [
        const Size(1920, 1080),
        const Size(2560, 1080),
        const Size(1440, 1080),
      ]) {
        final height = PlayerVideoLayout.splitTopHeight(
          window: phone,
          insets: phoneInsets,
          videoSize: source,
        );
        expect(height, closeTo(407 / (16 / 9), .5), reason: '$source');
      }
    });

    test('an unknown source assumes the 16:9 box', () {
      // 首次进入还没有解码尺寸：直接按横版占位，横版剧首帧到达时盒子不动
      // （竖版剧会从这里收到 4:3 一次）。
      final height = PlayerVideoLayout.splitTopHeight(
        window: phone,
        insets: phoneInsets,
        videoSize: Size.zero,
      );
      expect(height, closeTo(407 / (16 / 9), .5));
      expect(PlayerVideoLayout.panelFractionFor(Size.zero), .64);
    });

    test('a portrait source leaves at least half the height to the panel', () {
      final height = PlayerVideoLayout.splitTopHeight(
        window: phone,
        insets: phoneInsets,
        videoSize: const Size(1080, 1920),
      );
      final available = 904 - phoneInsets.vertical;
      // 竖屏片源最多 4:3 高，且不超过可用高度的 50%。
      expect(height, closeTo(available * .42, .5));
      expect(height, lessThanOrEqualTo(available * .5));
    });

    test('a short window still leaves a usable video box', () {
      final height = PlayerVideoLayout.splitTopHeight(
        window: const Size(320, 260),
        insets: EdgeInsets.zero,
        videoSize: const Size(1920, 1080),
      );
      expect(height, greaterThanOrEqualTo(96));
      expect(height, lessThanOrEqualTo(130));
    });

    test('an empty window yields no split boxes', () {
      expect(
        PlayerVideoLayout.splitTopHeight(
          window: Size.zero,
          insets: EdgeInsets.zero,
          videoSize: const Size(1920, 1080),
        ),
        0,
      );
      expect(
        PlayerVideoLayout.splitLeftWidth(
          window: Size.zero,
          insets: EdgeInsets.zero,
        ),
        0,
      );
    });

    test('left-right split keeps the panel between 32% and 45% wide', () {
      final video = PlayerVideoLayout.splitLeftWidth(
        window: const Size(900, 420),
        insets: EdgeInsets.zero,
      );
      // 900 宽：面板 38% = 342，视频 558。
      expect(video, closeTo(558, .5));
      expect(900 - video, closeTo(342, .5));

      final narrow = PlayerVideoLayout.splitLeftWidth(
        window: const Size(600, 360),
        insets: EdgeInsets.zero,
      );
      // 窄屏面板 44% = 264，视频 336。
      expect(narrow, closeTo(336, .5));
      expect(600 - narrow, closeTo(264, .5));
    });

    test('left-right split measures the window without the safe insets', () {
      final video = PlayerVideoLayout.splitLeftWidth(
        window: const Size(900, 420),
        insets: const EdgeInsets.symmetric(horizontal: 44),
      );
      // 可用宽 812，面板 38% = 308.56，视频 503.44。
      expect(video, closeTo(812 - 812 * .38, .5));
    });

    test('compact layout does not reserve the portrait chrome margins', () {
      const window = Size(407, 229);
      final compact = PlayerVideoLayout.calculate(
        window: window,
        insets: EdgeInsets.zero,
        videoSize: const Size(1920, 1080),
        fit: VideoFit.contain,
        compact: true,
      );
      final immersive = PlayerVideoLayout.calculate(
        window: window,
        insets: EdgeInsets.zero,
        videoSize: const Size(1920, 1080),
        fit: VideoFit.contain,
      );
      expect(compact.viewport, Offset.zero & window);
      // 整屏形态给信息层/运输条留 44 + 163，分屏盒子里全部还给画面。
      expect(immersive.viewport.height, lessThan(compact.viewport.height));
      expect(compact.video.height, closeTo(window.height, .5));
    });
  });
}
