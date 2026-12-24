import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../home/home_design.dart';

/// 倍速由播放会话持有，打开面板时不对已保存的倍速取整。
class AudioSpeedControls extends StatelessWidget {
  const AudioSpeedControls({
    super.key,
    required this.rate,
    required this.minRate,
    required this.maxRate,
    required this.onChanged,
  });

  final double rate;
  final double minRate;
  final double maxRate;
  final ValueChanged<double>? onChanged;

  static const _presets = <double>[0.75, 1, 1.2, 1.25, 1.5, 1.75, 2, 2.5];

  static const _ticksPerUnit = 20;

  static String _number(double value) =>
      value.toStringAsFixed((value * 100).round() % 10 == 0 ? 1 : 2);

  static String _label(double value) => '${_number(value)}×';

  void _select(double value) {
    final next = value.clamp(minRate, maxRate);
    if (next != rate) onChanged?.call(next);
  }

  // 历史记录和系统媒体控制可传入 1.23 等非整档值。微调只消除浮点
  // 尾数，不能像拖动滑杆一样把结果吸附到 0.05 的整数倍。
  void _step(int direction) {
    final next = rate + direction / _ticksPerUnit;
    _select(double.parse(next.toStringAsFixed(12)));
  }

  int get _divisions => ((maxRate - minRate) * _ticksPerUnit).round();

  String _sliderLabel(double value) {
    // 离散滑杆会先量化当前值，且用同一回调生成相邻档位的读屏提示。
    // 仅当前档位回读真实倍速，保留相邻档位的实际目标值。
    final span = maxRate - minRate;
    int tick(double v) => ((v - minRate) / span * _divisions).round();
    return '${_number(tick(value) == tick(rate) ? rate : value)} 倍';
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final enabled = onChanged != null;
    final background = palette.eink
        ? Colors.white
        : palette.ink.withValues(alpha: palette.dark ? 0.09 : 0.055);
    final stepStyle = IconButton.styleFrom(
      backgroundColor: background,
      foregroundColor: palette.ink,
      disabledForegroundColor: palette.ink.withValues(alpha: 0.32),
      side: palette.eink ? BorderSide(color: palette.line) : null,
      fixedSize: const Size.square(46),
    );
    final presetStyle = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 10),
      minimumSize: const Size(0, 48),
      foregroundColor: palette.ink,
      backgroundColor: background,
      side: palette.eink ? BorderSide(color: palette.line) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          HomePalette.panelRadiusOf(context).clamp(4, 14),
        ),
      ),
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
    );
    final selectedStyle = presetStyle.copyWith(
      foregroundColor: WidgetStatePropertyAll(palette.onAccent),
      backgroundColor: WidgetStatePropertyAll(
        HomePalette.accentStrongOf(context),
      ),
    );
    final caption = TextStyle(color: palette.muted, fontSize: 13);
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: '减慢 0.05 倍',
              style: stepStyle,
              onPressed: enabled && rate > minRate ? () => _step(-1) : null,
              icon: const Icon(LucideIcons.minus, size: 21),
            ),
            Flexible(
              child: SizedBox(
                width: 148,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    _label(rate),
                    key: const ValueKey('audio-speed-value'),
                    semanticsLabel: '当前倍速 ${_number(rate)} 倍',
                    style: TextStyle(
                      fontSize: 36,
                      fontWeight: FontWeight.w700,
                      color: palette.ink,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: '加快 0.05 倍',
              style: stepStyle,
              onPressed: enabled && rate < maxRate ? () => _step(1) : null,
              icon: const Icon(LucideIcons.plus, size: 21),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(_label(minRate), style: caption),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 5,
                  tickMarkShape: SliderTickMarkShape.noTickMark,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 9,
                  ),
                ),
                child: Slider(
                  key: const ValueKey('audio-speed-slider'),
                  value: rate,
                  min: minRate,
                  max: maxRate,
                  divisions: _divisions,
                  activeColor: palette.accentFill,
                  inactiveColor: palette.line,
                  semanticFormatterCallback: _sliderLabel,
                  onChanged: enabled ? _select : null,
                ),
              ),
            ),
            Text(_label(maxRate), style: caption),
          ],
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 10.0;
            final scaled = MediaQuery.textScalerOf(context).scale(15);
            // 为最长的 1.25× 预留宽度，大字号下换为两列。
            final columns = constraints.maxWidth >= 4 * scaled * 3.6 + 3 * gap
                ? 4
                : 2;
            final width =
                (constraints.maxWidth - (columns - 1) * gap) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final value in _presets)
                  SizedBox(
                    width: width,
                    child: MergeSemantics(
                      child: Semantics(
                        selected: value == rate,
                        child: TextButton(
                          style: value == rate ? selectedStyle : presetStyle,
                          onPressed: enabled ? () => _select(value) : null,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              value == 1 ? '原速' : _label(value),
                              semanticsLabel: value == 1
                                  ? '恢复原速'
                                  : '${_number(value)} 倍',
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 6),
      ],
    );
  }
}
