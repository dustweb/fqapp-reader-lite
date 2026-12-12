import 'package:material_ui/material_ui.dart';

import '../pages/plugin_manager_page.dart';
import '../pages/plugin_store_page.dart';
import '../services/plugin_manager.dart';

/// Compact first-class book source switcher chip for the home top bar.
class BookSourceSwitcherChip extends StatelessWidget {
  const BookSourceSwitcherChip({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: PluginManager.instance,
      builder: (context, _) {
        final active = PluginManager.instance.activePlugin;
        final cs = Theme.of(context).colorScheme;
        final label = active == null ? '默认书源' : active.name;
        final isPlugin = active != null;
        return Material(
          color: isPlugin
              ? cs.primaryContainer
              : cs.surfaceContainerHighest.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => showBookSourceSwitcherSheet(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isPlugin
                        ? (active.isOfficial
                              ? Icons.verified_outlined
                              : Icons.extension_outlined)
                        : Icons.menu_book_outlined,
                    size: 14,
                    color: isPlugin
                        ? cs.onPrimaryContainer
                        : cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 112),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: isPlugin
                            ? cs.onPrimaryContainer
                            : cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down,
                    size: 15,
                    color: isPlugin
                        ? cs.onPrimaryContainer
                        : cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Modal bottom sheet allowing first-class switching between the built-in
/// default source and any installed & enabled book source plugin.
Future<void> showBookSourceSwitcherSheet(BuildContext context) async {
  await PluginManager.instance.init();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetCtx) {
      return ListenableBuilder(
        listenable: PluginManager.instance,
        builder: (ctx, _) {
          final active = PluginManager.instance.activePlugin;
          final enabledPlugins = PluginManager.instance.plugins
              .where(
                (p) =>
                    p.enabled &&
                    !p.isRevoked &&
                    (p.supportsNovelFullChain ||
                        p.supportsAudio ||
                        p.hasCapability('home')),
              )
              .toList(growable: false);
          final cs = Theme.of(ctx).colorScheme;

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        '切换书源',
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () {
                          Navigator.pop(sheetCtx);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => PluginStorePage(
                                onInstallZip: (zipPath) async {
                                  await confirmPluginInstall(context, zipPath);
                                },
                              ),
                            ),
                          );
                        },
                        icon: const Icon(Icons.storefront_outlined, size: 18),
                        label: const Text('插件商店'),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          Navigator.pop(sheetCtx);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const PluginManagerPage(),
                            ),
                          );
                        },
                        icon: const Icon(Icons.tune, size: 18),
                        label: const Text('管理'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    tileColor: active == null
                        ? cs.primaryContainer.withValues(alpha: 0.45)
                        : null,
                    leading: const Icon(Icons.menu_book_outlined),
                    title: const Text('内置默认（番茄）'),
                    subtitle: const Text('首页 / 搜索 / 分类 / 榜单 / 详情 / 评论'),
                    trailing: active == null
                        ? Icon(Icons.check_circle, color: cs.primary)
                        : null,
                    onTap: () async {
                      await PluginManager.instance.setActiveSource(null);
                      if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                    },
                  ),
                  if (enabledPlugins.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 12, 4, 4),
                      child: Text(
                        '已启用书源插件',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: enabledPlugins.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 4),
                        itemBuilder: (_, index) {
                          final plugin = enabledPlugins[index];
                          final selected = active?.id == plugin.id;
                          final caps = plugin.capabilityLabels.isEmpty
                              ? '未声明能力'
                              : plugin.capabilityLabels.join(' / ');
                          final trust = plugin.isOfficial ? '官方签名' : '第三方';
                          return ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            tileColor: selected
                                ? cs.primaryContainer.withValues(alpha: 0.45)
                                : null,
                            leading: Icon(
                              plugin.isOfficial
                                  ? Icons.verified_outlined
                                  : Icons.extension_outlined,
                            ),
                            title: Text('${plugin.name} ($trust)'),
                            subtitle: Text('v${plugin.version} · $caps'),
                            trailing: selected
                                ? Icon(Icons.check_circle, color: cs.primary)
                                : null,
                            onTap: () async {
                              await PluginManager.instance.setActiveSource(
                                plugin.id,
                              );
                              if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                            },
                          );
                        },
                      ),
                    ),
                  ] else
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        '暂无已启用的书源插件，可从「插件商店」安装或「管理」中手动导入 ZIP。',
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}
