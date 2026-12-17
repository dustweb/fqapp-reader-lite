// Legacy presentation from issue #288, fqapp-backup@f329399.
// Reads the current application stores; no legacy data or networking is copied.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../pages/about_page.dart';
import '../../pages/cached_library_page.dart';
import '../../pages/library_backup_page.dart';
import '../../pages/rss_subscriptions_page.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';

/// 手机「我的」的主要工具入口。
///
/// 复用桌面入口相同的路由，进入统一离线缓存清单。
class ClassicMinePrimaryTools extends StatelessWidget {
  const ClassicMinePrimaryTools({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        homeGutter,
        homeSectionGap,
        homeGutter,
        0,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: palette.line, width: 0.8),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Expanded(
              child: _PrimaryTool(
                icon: LucideIcons.hard_drive_download,
                label: '离线缓存',
                onTap: () => _showCacheChoices(context),
              ),
            ),
            Container(width: 0.8, height: 24, color: palette.line),
            Expanded(
              child: _PrimaryTool(
                icon: LucideIcons.archive_restore,
                label: '备份与导入',
                onTap: () => _push(context, const LibraryBackupPage()),
              ),
            ),
            Container(width: 0.8, height: 24, color: palette.line),
            Expanded(
              child: _PrimaryTool(
                icon: LucideIcons.rss,
                label: 'RSS 订阅',
                onTap: () => _push(context, const RssSubscriptionsPage()),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrimaryTool extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _PrimaryTool({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return HomePressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      semanticLabel: label,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: palette.ink),
              const SizedBox(height: 4),
              Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, height: 1.3, color: palette.ink),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 我的 页底部的入口列表。应用设置在标题栏齿轮。
///
/// [showTools] 为 false 时只留「关于」，供手机把两个工具提到摘要下方。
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
          if (showTools) ...[
            ClassicMineEntryRow(
              icon: LucideIcons.rss,
              label: 'RSS 订阅',
              onTap: () => _push(context, const RssSubscriptionsPage()),
            ),
            ClassicMineEntryRow(
              icon: LucideIcons.hard_drive_download,
              label: '离线缓存',
              onTap: () => _showCacheChoices(context),
            ),
            ClassicMineEntryRow(
              icon: LucideIcons.archive_restore,
              label: '备份与导入',
              onTap: () => _push(context, const LibraryBackupPage()),
            ),
          ],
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
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: homeGutter),
          child: Row(
            children: [
              Icon(icon, size: 19, color: palette.ink),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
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
