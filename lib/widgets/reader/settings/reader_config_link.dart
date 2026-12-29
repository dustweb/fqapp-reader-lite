import 'package:material_ui/material_ui.dart';

import '../../../services/reader_preferences.dart';
import '../reader_theme.dart';
import 'reader_settings_widgets.dart';

class ReaderConfigLink extends StatelessWidget {
  const ReaderConfigLink({
    super.key,
    required this.title,
    this.icon,
    this.value,
    this.onTap,
  });

  final String title;
  final IconData? icon;
  final String? value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = ReaderSettingsTheme.of(context).paletteOf(context);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 21, color: palette.textColor),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    Text(
                      title,
                      style: TextStyle(fontSize: 15, color: palette.textColor),
                    ),
                    if (value != null)
                      Text(
                        value!,
                        style: TextStyle(
                          fontSize: 13,
                          color: palette.mutedTextColor,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                onTap == null ? Icons.expand_more : Icons.chevron_right,
                size: 19,
                color: palette.mutedTextColor,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ReaderOptionRow extends StatelessWidget {
  const ReaderOptionRow({
    super.key,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final String title;
  final String value;
  final Map<String, String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final selected = options.containsKey(value) ? value : options.keys.first;
    return PopupMenuButton<String>(
      initialValue: selected,
      onSelected: onChanged,
      tooltip: title,
      itemBuilder: (_) => [
        for (final entry in options.entries)
          CheckedPopupMenuItem(
            value: entry.key,
            checked: selected == entry.key,
            child: Text(entry.value),
          ),
      ],
      child: ReaderConfigLink(title: title, value: options[selected]),
    );
  }
}

/// Show the active layout in one row, including older width-based modes.
class ReaderPageSpreadRow extends StatelessWidget {
  const ReaderPageSpreadRow({
    super.key,
    this.title = '双页模式',
    required this.value,
    required this.onChanged,
  });

  final String title;
  final ReaderPageSpread value;
  final ValueChanged<ReaderPageSpread> onChanged;

  @override
  Widget build(BuildContext context) => ReaderOptionRow(
    title: title,
    value: value.name,
    options: {
      ReaderPageSpread.auto.name: '自动（大屏横向双页）',
      ReaderPageSpread.single.name: '始终单页',
      ReaderPageSpread.dual.name: '始终双页',
      ReaderPageSpread.landscape.name: '横屏双页',
      ReaderPageSpread.tablet.name: '平板或横屏双页',
      ReaderPageSpread.wide.name: '宽屏双页',
    },
    onChanged: (name) => onChanged(ReaderPageSpread.values.byName(name)),
  );
}
