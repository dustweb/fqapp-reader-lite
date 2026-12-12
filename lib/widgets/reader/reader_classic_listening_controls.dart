import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/reader_preferences.dart';
import 'reader_listen_capsule.dart';
import 'reader_theme.dart';

/// The transport and speed layers replace classic chapter selection together.
class ReaderClassicListeningControls extends StatefulWidget {
  const ReaderClassicListeningControls({
    super.key,
    required this.preset,
    required this.playback,
  });

  final ReaderThemePreset preset;
  final ReaderMenuPlayback playback;

  @override
  State<ReaderClassicListeningControls> createState() =>
      _ReaderClassicListeningControlsState();
}

class _ReaderClassicListeningControlsState
    extends State<ReaderClassicListeningControls> {
  double? _seek;

  @override
  Widget build(BuildContext context) {
    final playback = widget.playback;
    final rate = playback.rate.clamp(.5, 3.0);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Column(
          key: const ValueKey('reader-classic-playback-layer'),
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _button(
                  'previous-sentence',
                  LucideIcons.skip_back,
                  '上一句',
                  playback.onPreviousSentence,
                ),
                _button(
                  'toggle',
                  playback.playing ? LucideIcons.pause : LucideIcons.play,
                  playback.playing ? '暂停朗读' : '继续朗读',
                  playback.onToggle,
                ),
                _button('stop', LucideIcons.square, '停止朗读', playback.onStop),
                _button(
                  'next-sentence',
                  LucideIcons.skip_forward,
                  '下一句',
                  playback.onNextSentence,
                ),
                _button('more', LucideIcons.ellipsis, '朗读选项', playback.onMore),
              ],
            ),
            Row(
              children: [
                _button(
                  'listen-previous-chapter',
                  LucideIcons.chevron_first,
                  '上一章',
                  playback.onPreviousChapter,
                ),
                Expanded(
                  child: SizedBox(
                    height: 40,
                    child: Slider(
                      key: const ValueKey('reader-classic-listen-seek'),
                      value: (_seek ?? playback.progress).clamp(0, 1),
                      semanticFormatterCallback: (value) =>
                          '朗读进度 ${(value * 100).round()}%',
                      onChanged: playback.onSeek == null
                          ? null
                          : (value) => setState(() => _seek = value),
                      onChangeEnd: playback.onSeek == null
                          ? null
                          : (value) {
                              setState(() => _seek = null);
                              playback.onSeek!(value);
                            },
                    ),
                  ),
                ),
                _button(
                  'listen-next-chapter',
                  LucideIcons.chevron_last,
                  '下一章',
                  playback.onNextChapter,
                ),
              ],
            ),
          ],
        ),
        Column(
          key: const ValueKey('reader-classic-speed-layer'),
          children: [
            Row(
              children: [
                _button(
                  'rate-minus',
                  LucideIcons.minus,
                  '降低语速',
                  playback.onRate != null && rate > .5
                      ? () => playback.onRate!(_stepRate(rate, -1))
                      : null,
                ),
                Expanded(
                  child: SizedBox(
                    height: 40,
                    child: Slider(
                      key: const ValueKey('reader-classic-rate-slider'),
                      min: .5,
                      max: 3,
                      divisions: 25,
                      value: rate,
                      semanticFormatterCallback: (value) =>
                          '语速 ${value.toStringAsFixed(1)} 倍',
                      onChanged: playback.onRate,
                    ),
                  ),
                ),
                _button(
                  'rate-plus',
                  LucideIcons.plus,
                  '提高语速',
                  playback.onRate != null && rate < 3
                      ? () => playback.onRate!(_stepRate(rate, 1))
                      : null,
                ),
              ],
            ),
            Text(
              '语速 ${rate.toStringAsFixed(1)}×',
              key: const ValueKey('reader-classic-rate-value'),
              style: TextStyle(
                color: widget.preset.paletteOf(context).textColor,
                fontSize: 12,
              ),
            ),
            if (playback.onSleepMinutes != null)
              Row(
                key: const ValueKey('reader-classic-sleep-layer'),
                children: [
                  Icon(
                    LucideIcons.timer,
                    size: 20,
                    color: widget.preset.paletteOf(context).textColor,
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 40,
                      child: Slider(
                        key: const ValueKey('reader-classic-sleep-slider'),
                        max: 180,
                        divisions: 180,
                        value: playback.sleepMinutes.clamp(0, 180).toDouble(),
                        semanticFormatterCallback: (value) =>
                            value == 0 ? '关闭定时' : '${value.round()} 分钟后关闭',
                        onChanged: (value) =>
                            playback.onSleepMinutes!(value.round()),
                      ),
                    ),
                  ),
                  Text(
                    playback.sleepAtChapterEnd
                        ? '听完本章'
                        : playback.sleepMinutes == 0
                        ? '定时关闭'
                        : '${playback.sleepMinutes} 分钟',
                    style: TextStyle(
                      color: widget.preset.paletteOf(context).textColor,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }

  double _stepRate(double rate, int direction) =>
      ((rate * 10).round() + direction).clamp(5, 30) / 10;

  Widget _button(
    String key,
    IconData icon,
    String label,
    VoidCallback? onTap,
  ) => IconButton(
    key: ValueKey('reader-classic-$key'),
    tooltip: label,
    onPressed: onTap,
    icon: Icon(icon, size: 24),
    style: IconButton.styleFrom(
      foregroundColor: widget.preset.paletteOf(context).textColor,
      disabledForegroundColor: widget.preset.paletteOf(context).mutedTextColor,
      minimumSize: const Size(40, 40),
      padding: const EdgeInsets.all(8),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );
}
