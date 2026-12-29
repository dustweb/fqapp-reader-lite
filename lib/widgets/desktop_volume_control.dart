import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/desktop_volume_boost.dart';
import '../services/player_panel_preferences.dart';

/// Desktop volume affects only the active player. The popup lives outside
/// the transport so it stays usable inside clipped bars and mini windows.
class DesktopVolumeControl extends StatefulWidget {
  const DesktopVolumeControl({
    super.key,
    required this.value,
    required this.onChanged,
    required this.unmute,
    this.onRestore,
    this.videoPlaying = false,
    this.color,
    this.boost,
    this.size = 40,
    this.autofocus = false,
    this.onOpenChanged,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final double Function() unmute;
  // Some engines have a local default distinct from the shared slider.
  final VoidCallback? onRestore;
  final bool videoPlaying;
  final Color? color;
  final DesktopVolumeBoost? boost;
  final double size;
  final bool autofocus;
  final ValueChanged<bool>? onOpenChanged;

  static double step(double from, bool up) =>
      ((from * 100).round() + (up ? 5 : -5)).clamp(0, 100) / 100;

  static KeyEventResult handleArrow(KeyEvent event, ValueChanged<bool> step) {
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyUpEvent ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.ignored;
    }
    step(key == LogicalKeyboardKey.arrowUp);
    return KeyEventResult.handled;
  }

  @override
  State<DesktopVolumeControl> createState() => _DesktopVolumeControlState();
}

class _DesktopVolumeControlState extends State<DesktopVolumeControl> {
  final _popup = OverlayPortalController();
  Timer? _close;
  bool _hovered = false;
  bool _dragging = false;
  // OverlayPortal detaches its controller before this State is disposed.
  bool _shown = false;
  bool _hint = false;

  bool get _audibleVideo =>
      widget.videoPlaying &&
      widget.value == .5 &&
      _input == .5 &&
      widget.boost?.enabled != true &&
      widget.boost?.busy != true;

  void _checkVolumeHint() {
    if (!_audibleVideo || !PlayerPanelPreferences.needsVolumeHint) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _shown ||
          !_audibleVideo ||
          ModalRoute.isCurrentOf(context) == false ||
          !TickerMode.valuesOf(context).enabled ||
          !PlayerPanelPreferences.claimVolumeHint()) {
        return;
      }
      _hint = true;
      _shown = true;
      _popup.show();
      widget.onOpenChanged?.call(true);
      _close = Timer(const Duration(seconds: 12), _hide);
    });
  }

  @override
  void initState() {
    super.initState();
    _checkVolumeHint();
  }

  // Wheel/key events can arrive faster than the parent rebuilds.
  late double _input = widget.value;

  @override
  void didUpdateWidget(DesktopVolumeControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    _input = widget.value;
    if (_hint && (!_audibleVideo || oldWidget.boost != widget.boost)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hint) _hide();
      });
    }
    _checkVolumeHint();
  }

  void _toggleMute() {
    if (_input != 0) {
      _change(0);
      return;
    }
    _input = widget.unmute();
    final restore = widget.onRestore;
    if (restore == null) {
      widget.onChanged(_input);
    } else {
      restore();
    }
  }

  void _change(double value) {
    if (_hint) _hide();
    _input = value;
    widget.onChanged(value);
  }

  @override
  void dispose() {
    _close?.cancel();
    if (_shown) {
      final notify = widget.onOpenChanged;
      WidgetsBinding.instance.addPostFrameCallback((_) => notify?.call(false));
    }
    super.dispose();
  }

  void _open() {
    _close?.cancel();
    if (_hint) {
      setState(() => _hint = false);
      return;
    }
    if (_shown) return;
    _shown = true;
    _popup.show();
    widget.onOpenChanged?.call(true);
  }

  void _scheduleClose() {
    _close?.cancel();
    if (_hovered || _dragging) return;
    _close = Timer(const Duration(milliseconds: 260), _hide);
  }

  void _hide() {
    if (!_shown) return;
    _close?.cancel();
    _shown = false;
    _hint = false;
    _popup.hide();
    widget.onOpenChanged?.call(false);
  }

  void _step(bool up) {
    _change(DesktopVolumeControl.step(_input, up));
  }

  Widget _region(Widget child, {bool anchor = false}) => TapRegion(
    groupId: _popup,
    onTapOutside: anchor
        ? (_) {
            if (!_dragging) _hide();
          }
        : null,
    child: MouseRegion(
      onEnter: (_) {
        _hovered = true;
        _open();
      },
      onExit: (_) {
        _hovered = false;
        _scheduleClose();
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: (event) {
          if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
          // Claim just the wheel events on the speaker or slider, never the
          // surrounding episode pager or chapter list.
          GestureBinding.instance.pointerSignalResolver.register(event, (_) {
            _step(event.scrollDelta.dy < 0);
          });
        },
        child: child,
      ),
    ),
  );

  Future<void> _toggleBoost(DesktopVolumeBoost boost) async {
    if (_hint) _hide();
    if (boost.busy) return;
    final disabling = boost.enabled || boost.gainDb == null;
    final ok = await boost.toggle();
    if (ok || !mounted || widget.boost != boost) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(disabling ? '关闭音量增强失败，请重试' : '当前播放器无法开启音量增强')),
    );
  }

  Widget _boostButton(DesktopVolumeBoost boost) => ListenableBuilder(
    listenable: boost,
    builder: (context, _) => Padding(
      padding: const EdgeInsets.fromLTRB(5, 0, 5, 5),
      child: Semantics(
        toggled: boost.gainDb == null ? null : boost.enabled,
        label: '音量增强',
        child: Tooltip(
          message: boost.gainDb == null
              ? '音量增强状态未确认，点击重试关闭'
              : '音量增强 +${boost.quickDb} dB（聚焦喇叭后按 B 临时切换）\n在设置 → 听书与短剧中调整默认增益',
          child: TextButton(
            key: const ValueKey('desktop-volume-boost'),
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(30),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: boost.enabled
                  ? Theme.of(context).colorScheme.onPrimary
                  : Colors.white,
              backgroundColor: boost.enabled
                  ? Theme.of(context).colorScheme.primary
                  : Colors.white12,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            onPressed: boost.busy ? null : () => _toggleBoost(boost),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                boost.gainDb == null
                    ? '未确认'
                    : boost.enabled
                    ? '+${boost.gainDb} dB'
                    : '增强',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _volumeHint(Rect anchor, Size space, bool above) {
    final width = math.min(264.0, space.width);
    final height = math.min(88.0, space.height);
    return Positioned(
      left: (anchor.center.dx - width / 2).clamp(0.0, space.width - width),
      top: (above ? anchor.top - height - 6 : anchor.bottom + 6).clamp(
        0.0,
        space.height - height,
      ),
      width: width,
      height: height,
      child: TapRegion(
        groupId: _popup,
        child: Material(
          color: const Color(0xf5252529),
          borderRadius: BorderRadius.circular(14),
          elevation: 3,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '视频音量为 50%，声音偏小？',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton(
                      onPressed: _hide,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white70,
                      ),
                      child: const Text('保留 50%'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () {
                        if (!_hint ||
                            !_audibleVideo ||
                            PlayerPanelPreferences.playbackVolume != .5) {
                          return;
                        }
                        _change(1);
                      },
                      child: const Text('恢复到 100%'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _panel(BuildContext context, OverlayChildLayoutInfo info) {
    final anchor = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    final space = info.overlaySize;
    final above = anchor.top >= space.height - anchor.bottom;
    final boost = widget.boost;
    if (_hint) return _volumeHint(anchor, space, above);
    final width = boost == null ? 54.0 : 62.0;
    final height = math.min(
      boost == null ? 164.0 : 199.0,
      math.max(0.0, (above ? anchor.top : space.height - anchor.bottom) - 6),
    );
    final showBoost = boost != null && height >= 82;
    final left = (anchor.center.dx - width / 2).clamp(
      0.0,
      math.max(0.0, space.width - width),
    );
    return Positioned(
      left: left.toDouble(),
      top: above ? anchor.top - height - 3 : anchor.bottom + 3,
      width: width,
      height: height,
      child: _region(
        Material(
          key: const ValueKey('desktop-volume-popup'),
          elevation: 3,
          shadowColor: Colors.black26,
          color: const Color(0xf5252529),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Colors.white12),
          ),
          child: Column(
            children: [
              if (height >= (showBoost ? 111 : 76))
                SizedBox(
                  height: 32,
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${(widget.value * 100).round()}%',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: RotatedBox(
                  quarterTurns: 3,
                  child: ExcludeFocus(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 4,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 14,
                        ),
                      ),
                      child: Slider(
                        key: const ValueKey('desktop-volume-slider'),
                        activeColor: Colors.white,
                        inactiveColor: Colors.white24,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        value: widget.value,
                        onChangeStart: (_) {
                          _dragging = true;
                          _close?.cancel();
                        },
                        onChanged: (value) =>
                            _change((value * 100).round() / 100),
                        onChangeEnd: (_) {
                          _dragging = false;
                          _scheduleClose();
                        },
                      ),
                    ),
                  ),
                ),
              ),
              if (showBoost) SizedBox(height: 35, child: _boostButton(boost)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final muted = widget.value == 0;
    final boost = widget.boost;
    final speaker = Icon(
      muted
          ? Icons.volume_off
          : widget.value < .5
          ? Icons.volume_down
          : Icons.volume_up,
    );
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _popup,
      overlayChildBuilder: _panel,
      child: _region(
        Focus(
          skipTraversal: true,
          onKeyEvent: (_, event) {
            final keyboard = HardwareKeyboard.instance;
            if (boost != null &&
                event is KeyDownEvent &&
                event.logicalKey == LogicalKeyboardKey.keyB &&
                !keyboard.isAltPressed &&
                !keyboard.isControlPressed &&
                !keyboard.isMetaPressed &&
                !keyboard.isShiftPressed) {
              if (!boost.busy) unawaited(_toggleBoost(boost));
              return KeyEventResult.handled;
            }
            return DesktopVolumeControl.handleArrow(event, _step);
          },
          child: SizedBox.square(
            dimension: widget.size,
            child: Semantics(
              label: muted ? '取消静音' : '静音',
              hint: boost == null
                  ? '长按打开音量条，滚轮或上下键调节音量'
                  : '长按打开音量条，滚轮或上下键调节音量，按 B 切换音量增强',
              value: '${(widget.value * 100).round()}%',
              increasedValue:
                  '${(DesktopVolumeControl.step(widget.value, true) * 100).round()}%',
              decreasedValue:
                  '${(DesktopVolumeControl.step(widget.value, false) * 100).round()}%',
              onIncrease: () => _step(true),
              onDecrease: () => _step(false),
              child: IconButton(
                key: const ValueKey('desktop-volume-button'),
                padding: EdgeInsets.zero,
                iconSize: widget.size <= 34 ? 18 : 21,
                color: widget.color,
                autofocus: widget.autofocus,
                onLongPress: _open,
                onPressed: _toggleMute,
                icon: boost == null
                    ? speaker
                    : ListenableBuilder(
                        listenable: boost,
                        builder: (_, _) => Badge(
                          isLabelVisible: boost.enabled || boost.gainDb == null,
                          largeSize: 10,
                          offset: const Offset(5, -7),
                          padding: EdgeInsets.zero,
                          label: Text(
                            boost.gainDb == null ? '?' : '+',
                            semanticsLabel: boost.gainDb == null
                                ? '音量增强状态未确认'
                                : '音量增强已开启',
                            textScaler: TextScaler.noScaling,
                            style: const TextStyle(
                              fontSize: 10,
                              height: 1,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          child: speaker,
                        ),
                      ),
              ),
            ),
          ),
        ),
        anchor: true,
      ),
    );
  }
}

/// Inline feed volume, independent of the full player transport.
class DesktopVideoVolumeButton extends StatefulWidget {
  const DesktopVideoVolumeButton({
    super.key,
    required this.muted,
    this.playing = false,
    this.boost,
    required this.onChanged,
    this.onOpenChanged,
  });

  final bool muted;
  final bool playing;
  final DesktopVolumeBoost? boost;
  final Future<void> Function(double) onChanged;
  final ValueChanged<bool>? onOpenChanged;

  @override
  State<DesktopVideoVolumeButton> createState() =>
      _DesktopVideoVolumeButtonState();
}

class _DesktopVideoVolumeButtonState extends State<DesktopVideoVolumeButton> {
  late double _value = widget.muted
      ? 0
      : PlayerPanelPreferences.sessionVolumeLevel;

  @override
  void didUpdateWidget(DesktopVideoVolumeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.boost != oldWidget.boost ||
        (widget.muted != oldWidget.muted && widget.muted != (_value == 0))) {
      _value = widget.muted ? 0 : PlayerPanelPreferences.sessionVolumeLevel;
    }
  }

  @override
  Widget build(BuildContext context) => DesktopVolumeControl(
    value: _value,
    videoPlaying: widget.playing,
    boost: widget.boost,
    color: Colors.white,
    autofocus: true,
    unmute: PlayerPanelPreferences.takeUnmuteLevel,
    onOpenChanged: widget.onOpenChanged,
    onChanged: (value) {
      setState(() => _value = value);
      unawaited(widget.onChanged(value).catchError((Object _) {}));
    },
  );
}
