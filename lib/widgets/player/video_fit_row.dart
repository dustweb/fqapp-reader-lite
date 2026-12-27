import 'package:material_ui/material_ui.dart';

import '../../models/video_fit.dart';

/// 「更多」是独立路由，在面板内即时更新当前档，不等播放器重建。
class VideoFitRow extends StatefulWidget {
  const VideoFitRow({
    super.key,
    required this.initialFit,
    required this.onChanged,
    this.dark = false,
  });

  final VideoFit initialFit;
  final ValueChanged<VideoFit> onChanged;
  final bool dark;

  @override
  State<VideoFitRow> createState() => _VideoFitRowState();
}

class _VideoFitRowState extends State<VideoFitRow> {
  late VideoFit _fit = widget.initialFit;

  @override
  void didUpdateWidget(VideoFitRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialFit != widget.initialFit) _fit = widget.initialFit;
  }

  Future<void> _choose() async {
    final selected = await showDialog<VideoFit>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('画幅'),
        children: [
          for (final fit in VideoFit.values)
            ListTile(
              key: ValueKey('video-fit-${fit.storageName}'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(fit.label),
              subtitle: Text(switch (fit) {
                VideoFit.adaptive => '保留完整高度，左右最多各裁 6%',
                VideoFit.contain => '显示全部画面，可能留黑边',
                VideoFit.fillFrame => '铺满播放区域，可能裁掉字幕',
              }),
              selected: fit == _fit,
              // ListTile 默认会把标题和说明也染成主色，浅色底上小字对比度不足。
              selectedColor: Theme.of(context).colorScheme.onSurface,
              trailing: fit == _fit
                  ? Icon(
                      Icons.check_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    )
                  : null,
              onTap: () => Navigator.pop(context, fit),
            ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
            child: Text(
              '仅对竖屏播放的竖版短剧生效。横屏、分屏和小窗均完整显示。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
    if (!mounted || selected == null || selected == _fit) return;
    setState(() => _fit = selected);
    widget.onChanged(selected);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ink = widget.dark ? Colors.white : colors.onSurface;
    final muted = widget.dark
        ? Colors.white.withValues(alpha: .6)
        : colors.onSurfaceVariant;
    return Semantics(
      key: const ValueKey('player-more-video-fit-row'),
      button: true,
      label: '画幅',
      value: _fit.label,
      onTap: _choose,
      excludeSemantics: true,
      child: InkWell(
        onTap: _choose,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.aspect_ratio_rounded, size: 22, color: ink),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '画幅',
                    style: TextStyle(
                      fontSize: 16,
                      color: ink,
                      fontWeight: widget.dark
                          ? FontWeight.normal
                          : FontWeight.bold,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    _fit.label,
                    textAlign: TextAlign.end,
                    style: TextStyle(fontSize: 14, color: muted),
                  ),
                ),
                Icon(Icons.chevron_right, size: 22, color: muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
