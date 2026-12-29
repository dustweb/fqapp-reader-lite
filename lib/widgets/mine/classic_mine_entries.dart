// Legacy presentation from issue #288, fqapp-backup@f329399.
// Reads the current application stores; no legacy data or networking is copied.
import 'package:material_3_expressive/material_3_expressive.dart'
    show M3ECard, M3ECardVariant, M3EShapeContainer, M3EShapeKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../pages/about_page.dart';
import '../../pages/cached_library_page.dart';
import '../../pages/library_backup_page.dart';
import '../../pages/rss_subscriptions_page.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';
import '../settings/settings_widgets.dart';

/// 手机「我的」的主要工具入口。
///
/// 复用桌面入口相同的路由，进入统一离线缓存清单。
class ClassicMinePrimaryTools extends StatelessWidget {
  const ClassicMinePrimaryTools({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 18, homeGutter, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 5, bottom: 8),
            child: Text(
              '常用工具',
              style: TextStyle(
                color: palette.builtInExpressive ? palette.ink : palette.muted,
                fontSize: palette.builtInExpressive ? 16 : 13,
                fontWeight: palette.builtInExpressive
                    ? FontWeight.w600
                    : FontWeight.w500,
              ),
            ),
          ),
          const _MineTools(phone: true),
        ],
      ),
    );
  }
}

/// 我的 页底部的入口列表。应用设置在标题栏齿轮。
///
/// 手机把常用工具提到历史记录下方，这里只留「关于」。
class ClassicMineEntries extends StatelessWidget {
  final bool showTools;

  const ClassicMineEntries({super.key, this.showTools = true});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: homeSectionGap),
      child: Column(
        children: [
          Divider(height: 1, thickness: 0.6, color: palette.line),
          if (showTools) const _MineTools(phone: false),
          ClassicMineEntryRow(
            icon: LucideIcons.info,
            label: '关于',
            onTap: () => _push(context, const AboutPage()),
          ),
        ],
      ),
    );
  }
}

class _MineTools extends StatelessWidget {
  const _MineTools({required this.phone});

  final bool phone;

  @override
  Widget build(BuildContext context) {
    final cache = ClassicMineEntryRow(
      icon: LucideIcons.hard_drive_download,
      label: '离线缓存',
      onTap: () => _showCacheChoices(context),
    );
    final backup = ClassicMineEntryRow(
      icon: LucideIcons.archive_restore,
      label: '备份与导入',
      onTap: () => _push(context, const LibraryBackupPage()),
    );
    final rss = ClassicMineEntryRow(
      icon: LucideIcons.rss,
      label: 'RSS 订阅',
      onTap: () => _push(context, const RssSubscriptionsPage()),
    );
    Widget rows() => phone
        ? SettingsGroupCard(indent: 16, children: [cache, backup, rss])
        : Column(children: [rss, cache, backup]);
    if (!HomePalette.of(context).builtInExpressive) return rows();

    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Allow room for the longest label and keep the list at large font sizes.
        final gutter = phone ? 0.0 : homeGutter;
        final tileWidth = (constraints.maxWidth - 2 * gutter - 16) / 3;
        if (tileWidth < 12 + 5 * MediaQuery.textScalerOf(context).scale(14)) {
          return rows();
        }
        Widget tool(
          ClassicMineEntryRow entry,
          M3EShapeKind shape,
          Color fill,
          Color ink,
        ) => Expanded(
          child: M3ECard(
            variant: M3ECardVariant.filled,
            color: HomePalette.of(context).surface,
            borderRadius: BorderRadius.circular(18),
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
            onPressed: entry.onTap,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                M3EShapeContainer(
                  kind: shape,
                  width: 40,
                  height: 40,
                  color: fill,
                  child: Center(child: Icon(entry.icon, size: 20, color: ink)),
                ),
                const SizedBox(height: 8),
                Text(
                  entry.label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        );
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: gutter,
            vertical: phone ? 0 : 12,
          ),
          child: Row(
            children: [
              tool(
                cache,
                M3EShapeKind.cookie9Sided,
                colors.primaryContainer,
                colors.onPrimaryContainer,
              ),
              const SizedBox(width: 8),
              tool(
                backup,
                M3EShapeKind.gem,
                colors.secondaryContainer,
                colors.onSecondaryContainer,
              ),
              const SizedBox(width: 8),
              tool(
                rss,
                M3EShapeKind.clover4Leaf,
                colors.tertiaryContainer,
                colors.onTertiaryContainer,
              ),
            ],
          ),
        );
      },
    );
  }
}

void _push(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

void _showCacheChoices(BuildContext context) =>
    _push(context, const CachedLibraryPage());

class ClassicMineEntryRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const ClassicMineEntryRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return HomePressable(
      onTap: onTap,
      borderRadius: BorderRadius.zero,
      semanticLabel: label,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: homeGutter),
          child: Row(
            children: [
              Icon(
                icon,
                size: palette.isExpressive ? 22 : 18,
                color: palette.isExpressive
                    ? palette.accentText
                    : palette.muted,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                    color: palette.ink,
                  ),
                ),
              ),
              Icon(LucideIcons.chevron_right, size: 16, color: palette.muted),
            ],
          ),
        ),
      ),
    );
  }
}
