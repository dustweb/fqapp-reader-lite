import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../pages/settings_category_page.dart';
import '../home/home_design.dart';
import 'settings_presentation.dart';

/// The phone home and desktop sidebar search the same visible category rows.
class SettingsHomeList extends StatelessWidget {
  const SettingsHomeList({
    super.key,
    required this.categories,
    required this.search,
    required this.onSearchChanged,
    required this.onOpen,
    this.selectedTitle,
  });

  final List<SettingsCategory> categories;
  final TextEditingController search;
  final ValueChanged<String> onSearchChanged;
  final void Function(SettingsCategory category, String? itemTitle) onOpen;
  final String? selectedTitle;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final polished = SettingsPresentation.of(context);
    final query = search.text.trim().toLowerCase();
    final results = <(SettingsCategory, SettingsItem?)>[];
    if (query.isNotEmpty) {
      for (final category in categories) {
        if (category.pageBuilder != null) {
          if (_matches(category.title, category.subtitle, query)) {
            results.add((category, null));
          }
        } else {
          for (final item
              in category.itemsBuilder?.call(context) ?? category.items) {
            if (_matches(item.title, item.subtitle, query)) {
              results.add((category, item));
            }
          }
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: TextField(
            key: const ValueKey('settings-search'),
            controller: search,
            onChanged: onSearchChanged,
            textInputAction: TextInputAction.search,
            style: TextStyle(fontSize: 15, color: palette.ink),
            decoration: InputDecoration(
              hintText: '搜索设置项...',
              hintStyle: TextStyle(color: palette.muted),
              prefixIcon: Icon(
                polished ? LucideIcons.search : Icons.search,
                color: palette.muted,
                size: polished ? 20 : 22,
              ),
              suffixIcon: search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空搜索',
                      icon: Icon(
                        polished ? LucideIcons.x : Icons.close,
                        size: 20,
                      ),
                      onPressed: () {
                        search.clear();
                        onSearchChanged('');
                      },
                    ),
              filled: true,
              fillColor: palette.soft,
              contentPadding: EdgeInsets.symmetric(
                vertical: polished ? 12 : 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(28),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(28),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        Expanded(
          child: query.isNotEmpty && results.isEmpty
              ? Center(
                  child: Text(
                    '未找到匹配的设置项',
                    style: TextStyle(color: palette.muted),
                  ),
                )
              : ListView(
                  key: ValueKey(query.isEmpty ? 'categories' : 'search'),
                  padding: EdgeInsets.fromLTRB(
                    16,
                    0,
                    16,
                    MediaQuery.paddingOf(context).bottom + 16,
                  ),
                  children: [
                    Divider(height: 1, thickness: 0, color: palette.line),
                    if (query.isEmpty)
                      for (final category in categories)
                        SettingsCategoryRow(
                          key: ValueKey('settings-entry-${category.title}'),
                          category: category,
                          selected: category.title == selectedTitle,
                          onTap: () => onOpen(category, null),
                        )
                    else
                      for (final (category, item) in results)
                        SettingsCategoryRow(
                          category: category,
                          title: item?.title,
                          subtitle: item == null
                              ? category.subtitle
                              : '${category.title}${item.subtitle == null ? '' : ' · ${item.subtitle}'}',
                          onTap: () => onOpen(category, item?.title),
                        ),
                  ],
                ),
        ),
      ],
    );
  }

  static bool _matches(String title, String? subtitle, String query) =>
      title.toLowerCase().contains(query) ||
      (subtitle?.toLowerCase().contains(query) ?? false);
}

class SettingsCategoryRow extends StatelessWidget {
  const SettingsCategoryRow({
    super.key,
    required this.category,
    required this.onTap,
    this.title,
    this.subtitle,
    this.selected = false,
  });

  final SettingsCategory category;
  final VoidCallback onTap;
  final String? title;
  final String? subtitle;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final polished = SettingsPresentation.of(context);
    final color = polished
        ? palette.accentText
        : palette.eink
        ? palette.ink
        : _categoryColor(category.title);
    return Material(
      color: selected ? color.withValues(alpha: .07) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: palette.line, width: 0)),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 68),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 16,
                vertical: polished ? 16 : 14,
              ),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: palette.dark ? .18 : .09),
                      borderRadius: BorderRadius.circular(polished ? 8 : 10),
                    ),
                    child: Icon(
                      polished
                          ? settingsPresentationIcon(
                              category.title,
                              category.icon,
                            )
                          : category.icon,
                      size: polished ? 20 : 21,
                      color: color,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title ?? category.title,
                          style: TextStyle(
                            color: palette.ink,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            subtitle!,
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    polished ? LucideIcons.chevron_right : Icons.chevron_right,
                    size: polished ? 20 : 22,
                    color: palette.muted,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Color _categoryColor(String title) => switch (title) {
    '外观设置' => const Color(0xFF009688),
    '阅读设置' => const Color(0xFFFF5722),
    '听书设置' => const Color(0xFF2979A8),
    '短剧设置' => const Color(0xFFE05279),
    '网络设置' => const Color(0xFF607D8B),
    '功能设置' => const Color(0xFF673AB7),
    '数据管理' => const Color(0xFF795548),
    '同步设置' => const Color(0xFF7B4CB4),
    '核心库' => const Color(0xFFB78616),
    _ => const Color(0xFF3F51B5),
  };
}
