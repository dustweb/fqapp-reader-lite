import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../pages/settings_category_page.dart';
import '../../services/app_locale_service.dart';
import '../../services/app_theme_style.dart';
import '../home/home_design.dart';
import 'settings_presentation.dart';
import 'settings_widgets.dart';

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
          padding: polished
              ? const EdgeInsets.fromLTRB(16, 8, 16, 12)
              : const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: TextField(
            key: const ValueKey('settings-search'),
            controller: search,
            onChanged: onSearchChanged,
            textInputAction: TextInputAction.search,
            style: TextStyle(
              fontSize: 15,
              height: polished ? 1.3 : null,
              color: palette.ink,
            ),
            decoration: polished
                ? _polishedSearchDecoration(palette)
                : _desktopSearchDecoration(palette),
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
              : polished
              ? _buildMobileList(context, palette, query, results)
              : _buildDesktopList(context, palette, query, results),
        ),
      ],
    );
  }

  InputDecoration _polishedSearchDecoration(HomePalette palette) {
    final radius = switch (palette.style) {
      AppThemeStyle.classic => 24.0,
      AppThemeStyle.minimal => 16.0,
      AppThemeStyle.study => 12.0,
      AppThemeStyle.archive => 4.0,
    };
    final baseBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(radius),
      borderSide: BorderSide(
        color: palette.line,
        width: palette.eink ? 1.0 : 0.6,
      ),
    );
    final focusColor = palette.eink
        ? Colors.black
        : palette.isArchive
        ? palette.ink.withValues(alpha: 0.7)
        : palette.accentText.withValues(alpha: 0.6);
    return InputDecoration(
      hintText: '搜索设置项...',
      hintStyle: TextStyle(fontSize: 15, color: palette.muted),
      isDense: true,
      prefixIcon: Padding(
        padding: EdgeInsets.only(
          left: palette.isArchive ? 14 : 16,
          right: palette.isArchive ? 10 : 12,
        ),
        child: Icon(LucideIcons.search, color: palette.muted, size: 20),
      ),
      prefixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      suffixIcon: search.text.isEmpty
          ? null
          : IconButton(
              tooltip: '清空搜索',
              icon: Icon(LucideIcons.x, size: 18, color: palette.muted),
              onPressed: () {
                search.clear();
                onSearchChanged('');
              },
            ),
      suffixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      filled: true,
      fillColor: palette.surface,
      contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      border: baseBorder,
      enabledBorder: baseBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(
          color: focusColor,
          width: palette.eink ? 1.2 : 1.0,
        ),
      ),
    );
  }

  InputDecoration _desktopSearchDecoration(HomePalette palette) {
    if (palette.isMinimal || palette.isArchive) {
      final radius = palette.isMinimal ? 14.0 : 4.0;
      final border = OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(
          color: palette.line,
          width: palette.eink ? 1.0 : 0.6,
        ),
      );
      return InputDecoration(
        hintText: '搜索设置项...',
        hintStyle: TextStyle(fontSize: 13.5, color: palette.muted),
        isDense: true,
        prefixIcon: Icon(LucideIcons.search, color: palette.muted, size: 18),
        suffixIcon: search.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清空搜索',
                icon: Icon(LucideIcons.x, size: 16, color: palette.muted),
                onPressed: () {
                  search.clear();
                  onSearchChanged('');
                },
              ),
        filled: true,
        fillColor: palette.surface,
        contentPadding: const EdgeInsets.symmetric(
          vertical: 11,
          horizontal: 12,
        ),
        border: border,
        enabledBorder: border,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(
            color: palette.isArchive
                ? palette.ink.withValues(alpha: 0.7)
                : palette.accentText.withValues(alpha: 0.6),
            width: 1.0,
          ),
        ),
      );
    }
    return InputDecoration(
      hintText: '搜索设置项...',
      hintStyle: TextStyle(color: palette.muted),
      prefixIcon: Icon(Icons.search, color: palette.muted, size: 22),
      suffixIcon: search.text.isEmpty
          ? null
          : IconButton(
              tooltip: '清空搜索',
              icon: const Icon(Icons.close, size: 20),
              onPressed: () {
                search.clear();
                onSearchChanged('');
              },
            ),
      filled: true,
      fillColor: palette.soft,
      contentPadding: const EdgeInsets.symmetric(vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide.none,
      ),
    );
  }

  Widget _buildMobileList(
    BuildContext context,
    HomePalette palette,
    String query,
    List<(SettingsCategory, SettingsItem?)> results,
  ) {
    if (palette.isArchive) {
      return _buildArchiveList(context, palette, query, results);
    }
    final isClassicStyle = palette.style == AppThemeStyle.classic;
    final dividerIndent = isClassicStyle
        ? SettingsGroupCard.dividerIndent
        : 48.0;
    final bottom = MediaQuery.paddingOf(context).bottom + 24;
    if (query.isNotEmpty) {
      return ListView(
        key: const ValueKey('search'),
        padding: EdgeInsets.fromLTRB(16, 4, 16, bottom),
        children: [
          SettingsGroupCard(
            indent: dividerIndent,
            children: [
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
        ],
      );
    }
    final groups = _groupCategories(categories);
    return ListView(
      key: const ValueKey('categories'),
      padding: EdgeInsets.fromLTRB(16, 4, 16, bottom),
      children: [
        for (var i = 0; i < groups.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          SettingsGroupCard(
            indent: dividerIndent,
            children: [
              for (final category in groups[i])
                SettingsCategoryRow(
                  key: ValueKey('settings-entry-${category.title}'),
                  category: category,
                  subtitle: isClassicStyle ? category.subtitle : null,
                  selected: category.title == selectedTitle,
                  onTap: () => onOpen(category, null),
                ),
            ],
          ),
        ],
      ],
    );
  }

  /// 档案主题：温润纸面无大圆角外框，按分组小标题 + 发丝缩进线切分层级。
  Widget _buildArchiveList(
    BuildContext context,
    HomePalette palette,
    String query,
    List<(SettingsCategory, SettingsItem?)> results,
  ) {
    final bottom = MediaQuery.paddingOf(context).bottom + 24;
    if (query.isNotEmpty) {
      return ListView(
        key: const ValueKey('search'),
        padding: EdgeInsets.only(top: 4, bottom: bottom),
        children: [
          for (var i = 0; i < results.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 48,
                endIndent: 16,
                color: palette.line,
              ),
            SettingsCategoryRow(
              category: results[i].$1,
              title: results[i].$2?.title,
              subtitle: results[i].$2 == null
                  ? results[i].$1.subtitle
                  : '${results[i].$1.title}${results[i].$2!.subtitle == null ? '' : ' · ${results[i].$2!.subtitle}'}',
              onTap: () => onOpen(results[i].$1, results[i].$2?.title),
            ),
          ],
        ],
      );
    }
    final groups = _groupCategories(categories);
    return ListView(
      key: const ValueKey('categories'),
      padding: EdgeInsets.only(top: 4, bottom: bottom),
      children: [
        for (var g = 0; g < groups.length; g++) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(16, g == 0 ? 4 : 18, 16, 4),
            child: Text(
              _archiveGroupLabel(groups[g].first.group),
              style: TextStyle(
                fontSize: 11.5,
                height: 1.3,
                letterSpacing: 0.6,
                color: palette.muted,
              ),
            ),
          ),
          for (var i = 0; i < groups[g].length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 48,
                endIndent: 16,
                color: palette.line,
              ),
            SettingsCategoryRow(
              key: ValueKey('settings-entry-${groups[g][i].title}'),
              category: groups[g][i],
              selected: groups[g][i].title == selectedTitle,
              onTap: () => onOpen(groups[g][i], null),
            ),
          ],
        ],
      ],
    );
  }

  static List<List<SettingsCategory>> _groupCategories(
    List<SettingsCategory> categories,
  ) {
    final groups = <List<SettingsCategory>>[];
    for (final category in categories) {
      if (groups.isEmpty || groups.last.first.group != category.group) {
        groups.add([category]);
      } else {
        groups.last.add(category);
      }
    }
    return groups;
  }

  static String _archiveGroupLabel(SettingsCategoryGroup group) =>
      switch (group) {
        SettingsCategoryGroup.experience => '核心偏好',
        SettingsCategoryGroup.dataAndNetwork => '数据与连接',
        SettingsCategoryGroup.system => '系统',
      };

  Widget _buildDesktopList(
    BuildContext context,
    HomePalette palette,
    String query,
    List<(SettingsCategory, SettingsItem?)> results,
  ) {
    if (palette.isMinimal || palette.isArchive) {
      final groups = _groupCategories(categories);
      return ListView(
        key: ValueKey(query.isEmpty ? 'categories' : 'search'),
        padding: EdgeInsets.fromLTRB(
          12,
          2,
          12,
          MediaQuery.paddingOf(context).bottom + 16,
        ),
        children: [
          if (query.isEmpty)
            for (var g = 0; g < groups.length; g++) ...[
              if (g > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Divider(
                    height: 1,
                    thickness: 0.6,
                    color: palette.line,
                  ),
                ),
              for (final category in groups[g])
                SettingsCategoryRow(
                  key: ValueKey('settings-entry-${category.title}'),
                  category: category,
                  selected: category.title == selectedTitle,
                  onTap: () => onOpen(category, null),
                ),
            ]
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
      );
    }
    return ListView(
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
    );
  }

  static bool _matches(String title, String? subtitle, String query) =>
      AppLocaleService.instance.matchesQuery(title, query) ||
      (subtitle != null &&
          AppLocaleService.instance.matchesQuery(subtitle, query));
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
    if (polished) {
      return _buildPolishedRow(palette);
    }
    if (palette.isMinimal || palette.isArchive) {
      return _buildDesktopThemedRow(palette);
    }
    final color = palette.eink
        ? palette.ink
        : palette.custom != null
        ? palette.accentText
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: palette.dark ? .18 : .09),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(category.icon, size: 21, color: color),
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
                  Icon(Icons.chevron_right, size: 22, color: palette.muted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopThemedRow(HomePalette palette) {
    final radius = BorderRadius.circular(palette.isMinimal ? 12 : 4);
    final selectedBg = palette.isMinimal ? palette.surface : palette.soft;
    final selectedColor = palette.isMinimal ? palette.accentText : palette.ink;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? selectedBg : Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: selected
              ? BorderSide(color: palette.line, width: palette.eink ? 1 : 0.6)
              : BorderSide.none,
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          splashColor: palette.accentText.withValues(alpha: 0.08),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: subtitle == null ? 44 : 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  Icon(
                    settingsPresentationIcon(category.title, category.icon),
                    size: 18,
                    color: selected ? selectedColor : palette.muted,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title ?? category.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: selected ? palette.ink : palette.ink,
                            fontSize: 14,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPolishedRow(HomePalette palette) {
    if (palette.style == AppThemeStyle.classic) {
      return _buildClassicRow(palette);
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: palette.accentText.withValues(alpha: .08),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: subtitle == null ? 52 : 64),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: subtitle == null ? 14 : 12,
            ),
            child: Row(
              children: [
                Icon(
                  settingsPresentationIcon(category.title, category.icon),
                  size: 20,
                  color: palette.muted,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title ?? category.title,
                        style: TextStyle(
                          color: palette.ink,
                          fontSize: 15,
                          height: 1.3,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: palette.muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Icon(
                  LucideIcons.chevron_right,
                  size: 18,
                  color: palette.eink
                      ? palette.ink
                      : palette.muted.withValues(alpha: 0.65),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 经典主题设置行：与经典二级页 `SettingsRow(iconTile: true)` 同款的
  /// 40dp soft 图标砖 + 强调色图标 + w600 标题 + 副标题。
  Widget _buildClassicRow(HomePalette palette) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      splashColor: palette.accentText.withValues(alpha: .08),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: subtitle == null ? 56 : 64),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: palette.soft,
                  borderRadius: BorderRadius.circular(10),
                  border: palette.eink
                      ? Border.all(color: Colors.black, width: 0.6)
                      : null,
                ),
                child: Icon(
                  settingsPresentationIcon(category.title, category.icon),
                  size: 20,
                  color: palette.accentText,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title ?? category.title,
                      style: TextStyle(
                        color: palette.ink,
                        fontSize: 15,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle!,
                        maxLines: title == null ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: palette.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(LucideIcons.chevron_right, size: 18, color: palette.muted),
            ],
          ),
        ),
      ),
    ),
  );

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
