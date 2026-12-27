part of 'library_page.dart';

/// 封面只呈现数字，读屏仍能听到单位。明确完结的作品用灰色。
Widget? _unreadBadge(_ShelfEntry entry) {
  final count = entry.unreadCount;
  if (count == null || count <= 0) return null;
  final action = switch (entry.kind) {
    'video' || 'manju' => '未看',
    'audio' => '未听',
    _ => '未读',
  };
  return Builder(
    builder: (context) => expressiveControls(context)
        ? ExpressiveStatus(
            count: count,
            description: '$count${entry._unit}$action',
            muted: entry.item.creationStatus == 0,
          )
        : Container(
            constraints: const BoxConstraints(minWidth: 22),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: HomePalette.of(context).eink
                  ? Colors.black
                  : entry.item.creationStatus == 0
                  ? const Color(0xFF62656B)
                  : const Color(0xFFD93232),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              '$count',
              semanticsLabel: '$count${entry._unit}$action',
              textAlign: TextAlign.center,
              maxLines: 1,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                height: 1.15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
  );
}

/// 收藏 tab 的 video/manju 类型筛选行。
///
/// 类型筛选是 fqapp 专有行为（官方收藏页按类型分频道），Key 与文案保持
/// 不变；视觉换成上游 `GlassTextButton` 选中态。
class _CollectionTypeFilter extends StatelessWidget {
  const _CollectionTypeFilter({
    required this.selected,
    required this.onChanged,
  });

  final String? selected;
  final ValueChanged<String?> onChanged;

  static const _options = <({String key, String label, String? value})>[
    (key: 'all', label: '全部', value: null),
    (key: 'video', label: '短剧', value: 'video'),
    (key: 'manju', label: '漫剧', value: 'manju'),
  ];

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (final option in _options)
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Semantics(
            key: Key('library-collection-filter-${option.key}'),
            selected: selected == option.value,
            inMutuallyExclusiveGroup: true,
            child: GlassTextButton(
              compact: true,
              selected: selected == option.value,
              onPressed: () => onChanged(option.value),
              child: AppText(option.label),
            ),
          ),
        ),
    ],
  );
}

class _ShelfBottomAction extends StatelessWidget {
  const _ShelfBottomAction({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = onTap == null ? color.withValues(alpha: .35) : color;
    return Expanded(
      child: JellyPress(
        enabled: onTap != null,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(ShelfTokens.radiusButton),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 24, color: foreground),
                const SizedBox(height: 3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      height: 1.2,
                      color: foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
