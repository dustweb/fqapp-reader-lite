import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../models/video_fit.dart';

export '../../models/video_fit.dart';

/// All rectangles use the player's root Stack coordinates. Vertical insets are
/// applied here once, rather than combining a SafeArea with another inset
/// subtraction; the picture deliberately keeps the full window width (see
/// [calculate]).
class PlayerVideoLayout {
  final Rect viewport;
  final Rect video;
  final double availableHeight;

  const PlayerVideoLayout._(this.viewport, this.video, this.availableHeight);

  /// Official `ShortVideoCropConfig.landscapeRatio` default
  /// (`ShortVideoCropConfig.java:105-109`). At or above this width/height ratio
  /// the client stops filling the frame and pins the picture to the frame's
  /// width instead (`cq3/o.java:201-226`, logged as 「DisplayMode@横版片源」).
  static const double landscapeRatio = 1.666;

  /// 横版片源的视频盒一律按 16:9 排，不跟 20:9 / 4:3 的真实比例走：否则每条
  /// 剧的盒子高矮不一，分屏上下两块还跟着跳。尺寸未知时也按它占位。
  /// 这只管**分屏盒子**的形状；整屏画面在尺寸未知时铺满视口（见 [calculate]），
  /// 两者口径不同，不是同一层兜底。
  static const double landscapeBoxRatio = 16 / 9;

  static const double splitDividerExtent = 18;
  static const double _sidePanelWidth = 390;
  static const double _minimumSidePanelWidth = 320;
  static const double _minimumSideVideoWidth = 360;

  /// Whether the Flutter window is substantially smaller than its display.
  /// Compare long/short edges so the result is independent of display rotation;
  /// the 10% margin avoids treating status/navigation-bar insets as freeform.
  static bool isWindowed({required Size window, required Size display}) {
    if (!window.width.isFinite ||
        !window.height.isFinite ||
        !display.width.isFinite ||
        !display.height.isFinite ||
        window.width <= 0 ||
        window.height <= 0 ||
        display.width <= 0 ||
        display.height <= 0) {
      return false;
    }
    final windowLong = math.max(window.width, window.height);
    final windowShort = math.min(window.width, window.height);
    final displayLong = math.max(display.width, display.height);
    final displayShort = math.min(display.width, display.height);
    return windowLong < displayLong * .9 || windowShort < displayShort * .9;
  }

  /// Both panes need usable space; a short landscape phone is not a tablet.
  static bool canAutoSplitSideways({
    required Size window,
    required EdgeInsets insets,
  }) =>
      window.width > window.height &&
      window.width - insets.horizontal >=
          _minimumSideVideoWidth +
              splitDividerExtent +
              _minimumSidePanelWidth &&
      window.height - insets.vertical >= 480;

  static double clampSideSplitRatio(double ratio, double availableWidth) {
    if (availableWidth <= splitDividerExtent) return .5;
    final space = availableWidth - splitDividerExtent;
    final videoMinimum = math.min(_minimumSideVideoWidth, space * .45);
    final panelMinimum = math.min(_minimumSidePanelWidth, space * .4);
    return ratio.clamp(
      (videoMinimum + splitDividerExtent) / availableWidth,
      (availableWidth - panelMinimum) / availableWidth,
    );
  }

  /// The size to lay out with: the decoder's own once it is known, otherwise
  /// the 9:16 fallback the feed card shows its cover at. Only [fillsFrame]
  /// still asks for it; the boxes no longer do (see [splitTopHeight]).
  static Size sourceSize(Size videoSize) =>
      videoSize.width > 0 && videoSize.height > 0
      ? videoSize
      : const Size(9, 16);

  /// Whether [VideoFit.fillFrame] actually fills (and crops) for this source.
  ///
  /// A wide source is demoted to fit-width, so the whole picture — including
  /// its burnt in captions — stays visible. An unknown size resolves to 9:16
  /// through [sourceSize]: until the decoder reports its own geometry the source
  /// is assumed portrait, which only decides *this* predicate (the stage box in
  /// [calculate] still fills the viewport).
  static bool fillsFrame(Size videoSize) {
    final source = sourceSize(videoSize);
    return source.width / source.height < landscapeRatio;
  }

  /// 自动适配最多裁掉画面左右合计 12%，始终保留完整高度。
  static const double maxHorizontalCrop = .12;

  /// 竖屏短剧最少留一行操作区，进度条和原著卡等额外占位由底栏提供。
  static const double _catalogHeight = 64;

  /// 面板展开时占整窗的比例。未知尺寸按 16:9 占位，所以跟横版一样给 .64。
  static double panelFractionFor(Size videoSize) =>
      videoSize.width <= 0 ||
          videoSize.height <= 0 ||
          videoSize.height <= videoSize.width
      ? .64
      : .55;

  /// 上下分屏时上半区（视频盒）的高度。
  ///
  /// 横版片源（含尺寸未知）一律按 [landscapeBoxRatio] 排：盒高只取决于
  /// 宽度，20:9 与 4:3 的片子也落在同一个盒里（画面自己留黑边），不会
  /// 因为真实比例不同而高矮不一。竖屏片源最多 4:3，给下半区留出足够
  /// 空间。最终再夹到可用高度的 22%–50%，保证画面和面板都可用。
  static double splitTopHeight({
    required Size window,
    required EdgeInsets insets,
    required Size videoSize,
  }) {
    final availableWidth = math.max(0.0, window.width - insets.horizontal);
    final availableHeight = math.max(
      0.0,
      window.height - insets.top - insets.bottom,
    );
    if (availableWidth <= 0 || availableHeight <= 0) return 0;
    final known = videoSize.width > 0 && videoSize.height > 0;
    final aspect = known
        ? videoSize.width / videoSize.height
        : landscapeBoxRatio;
    final desired = aspect >= 1
        ? availableWidth / landscapeBoxRatio
        : math.min(availableWidth * 4 / 3, availableHeight * .42);
    final minimum = math.min(
      availableHeight * .5,
      math.max(96.0, availableHeight * .22),
    );
    return desired.clamp(minimum, availableHeight * .5);
  }

  /// 左右分栏时左侧视频区的宽度。
  ///
  /// Prefer the official detail pane's 390dp, while keeping both panes usable.
  static double splitLeftWidth({
    required Size window,
    required EdgeInsets insets,
  }) {
    final availableWidth = math.max(0.0, window.width - insets.horizontal);
    if (availableWidth <= 0) return 0;
    // Explicit split on a short phone keeps its compact pane proportions.
    if (!canAutoSplitSideways(window: window, insets: insets)) {
      final panelFraction = availableWidth < 720 ? .44 : .38;
      final panelWidth = math.min(360.0, availableWidth * panelFraction);
      return (availableWidth - panelWidth).clamp(
        availableWidth * .45,
        availableWidth * .68,
      );
    }
    final ratio = clampSideSplitRatio(
      (availableWidth - _sidePanelWidth) / availableWidth,
      availableWidth,
    );
    return math.max(0.0, availableWidth * ratio - splitDividerExtent);
  }

  static PlayerVideoLayout calculate({
    required Size window,
    required EdgeInsets insets,
    required Size videoSize,
    required VideoFit fit,
    double panelFraction = 0,
    double? restingPanelFraction,
    bool fullScreen = false,
    bool compact = false,
    bool shortSeries = false,
    bool windowed = false,
    double portraitBottomInset = 0,
  }) {
    final availableHeight = math.max(0.0, window.height - insets.top);
    final fraction = panelFraction.clamp(0.0, 1.0);
    final rest = (restingPanelFraction ?? panelFractionFor(videoSize)).clamp(
      .1,
      1.0,
    );
    final transition = (fraction / rest).clamp(0.0, 1.0);
    final known = videoSize.width > 0 && videoSize.height > 0;
    // 只扩展竖屏短剧。横版、横屏全屏（#59）、分屏和小窗都保留完整画面。
    final portraitSeries =
        shortSeries &&
        !compact &&
        !windowed &&
        window.height > window.width &&
        (!known || videoSize.height > videoSize.width);
    final bare = fullScreen || compact;
    // 打开选集时，画面上沿逐渐退回安全区，下沿跟随抽屉。
    final restingTop = portraitSeries ? 0.0 : insets.top + (bare ? 0 : 44);
    final restingBottom =
        insets.bottom +
        (bare
            ? 0
            : portraitSeries
            ? math.max(_catalogHeight, portraitBottomInset)
            : 163);
    final top = restingTop * (1 - transition) + insets.top * transition;
    final bottom =
        restingBottom * (1 - transition) + availableHeight * fraction;
    // 画面按**整窗宽度**居中：横握时挖孔/摄像头那一侧只占掉控件的安全区，
    // 不能从画面里挖掉一条——否则画面会被推到另一侧、黑边一宽一窄（B站
    // 的横屏画面同样铺满整屏，只有控件让开安全区）。竖屏 left/right 恒为
    // 0，这条只在横屏带挖孔的设备上有差别。
    final viewport = Rect.fromLTWH(
      0,
      top,
      window.width,
      math.max(0.0, window.height - top - bottom),
    );
    // 解码尺寸未知时保留原有占位方式，避免把未知横版片源强行排成竖版。
    if (!known) {
      return PlayerVideoLayout._(viewport, viewport, availableHeight);
    }
    final source = videoSize;
    final byWidth = viewport.width / source.width;
    final byHeight = viewport.height / source.height;
    final contain = math.min(byWidth, byHeight);
    final effectiveFit = shortSeries && !portraitSeries
        ? VideoFit.contain
        : fit;
    final scale = switch (effectiveFit) {
      // 按可接受的最大宽度连续限幅，超长屏仍会适度放大，不会跳回原尺寸。
      VideoFit.adaptive => math.min(
        byHeight,
        byWidth / (1 - maxHorizontalCrop),
      ),
      VideoFit.fillFrame when fillsFrame(source) => math.max(byWidth, byHeight),
      _ => contain,
    };
    // 拖出选集面板时平滑过渡到完整显示，避免窄小视口继续放大画面。
    final displayScale = portraitSeries
        ? scale + (contain - scale) * transition
        : scale;
    final size = Size(
      source.width * displayScale,
      source.height * displayScale,
    );
    return PlayerVideoLayout._(
      viewport,
      Rect.fromCenter(
        center: viewport.center,
        width: size.width,
        height: size.height,
      ),
      availableHeight,
    );
  }
}
