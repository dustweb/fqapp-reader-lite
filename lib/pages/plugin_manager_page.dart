import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/plugin_manager.dart';
import 'plugin_discover_page.dart';
import 'plugin_novel_pages.dart';
import 'plugin_store_page.dart';

class PluginManagerPage extends StatefulWidget {
  const PluginManagerPage({super.key});

  @override
  State<PluginManagerPage> createState() => _PluginManagerPageState();
}

class _PluginManagerPageState extends State<PluginManagerPage> {
  static const _bundledSampleAsset = 'assets/plugins/novel_official.zip';

  final _manager = PluginManager.instance;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _manager.addListener(_onChanged);
    _manager.init();
  }

  @override
  void dispose() {
    _manager.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _pickAndImportZip() async {
    const group = XTypeGroup(label: 'ZIP 插件包', extensions: ['zip']);
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null || !mounted) return;
    await _inspectAndConfirmInstall(file.path);
  }

  Future<void> _importBundledSample() async {
    try {
      final bytes = await rootBundle.load(_bundledSampleAsset);
      final tempDir = await getTemporaryDirectory();
      final tempFile = File(p.join(tempDir.path, 'novel_official.zip'));
      await tempFile.writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        flush: true,
      );
      if (!mounted) return;
      await _inspectAndConfirmInstall(tempFile.path);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('读取内置小说插件失败：$e')));
    }
  }

  Future<void> _inspectAndConfirmInstall(String zipPath) async {
    final installed = await confirmPluginInstall(context, zipPath);
    if (!mounted || installed == null) return;
    setState(
      () => _statusMessage = '已安装并启用：${installed.name} v${installed.version}',
    );
  }

  void _showLogs(InstalledPlugin plugin) {
    final logs = _manager.getLogs(plugin.id);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${plugin.name} 运行日志'),
        content: SizedBox(
          width: double.maxFinite,
          child: logs.isEmpty
              ? const Text('暂无日志（调用一次发现页后会记录）')
              : SingleChildScrollView(
                  child: Text(
                    logs.join('\n'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showIsolationSelfCheck(InstalledPlugin plugin) {
    final res = _manager.verifyStorageIsolation(plugin);
    final ok = res['ok'] == true;
    String shortHash(Object? raw) {
      final s = (raw ?? '').toString();
      return s.length > 12 ? s.substring(0, 12) : s;
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ok ? '隔离存储与会话自检：通过' : '隔离存储自检异常'),
        content: SingleChildScrollView(
          child: Text(
            ok
                ? '书源：${plugin.name}\n'
                      '发布者：${plugin.publisherTrustLabel} (${plugin.publisher})\n'
                      '命名空间：${shortHash(res['selfNamespace'])}...\n\n'
                      '1. 本插件读写探针值：命中 (${res['selfValue']})\n'
                      '2. 同书源 ID 不同发布者（${shortHash(res['diffPublisherNamespace'])}...）读取：null（无串扰）\n'
                      '3. 同发布者不同书源 ID（${shortHash(res['diffSourceNamespace'])}...）读取：null（无串扰）\n'
                      '4. 宿主番茄真实账号登录态：完全隔离，未接触'
                : '自检失败：${res['error'] ?? res}',
            style: const TextStyle(fontSize: 13),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final plugins = _manager.plugins;
    return Scaffold(
      appBar: AppBar(
        title: const Text('书源插件'),
        actions: [
          TextButton.icon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      PluginStorePage(onInstallZip: _inspectAndConfirmInstall),
                ),
              );
            },
            icon: const Icon(Icons.storefront),
            label: const Text('插件商店'),
          ),
          TextButton.icon(
            onPressed: _pickAndImportZip,
            icon: const Icon(Icons.add),
            label: const Text('导入 ZIP'),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_statusMessage != null)
            MaterialBanner(
              content: Text(_statusMessage!),
              actions: [
                TextButton(
                  onPressed: () => setState(() => _statusMessage = null),
                  child: const Text('知道了'),
                ),
              ],
            ),
          Expanded(
            child: plugins.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            '尚未安装书源插件\n点击右上角「导入 ZIP」选择本地插件包，或安装内置小说插件',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          FilledButton.tonalIcon(
                            onPressed: _importBundledSample,
                            icon: const Icon(Icons.extension),
                            label: const Text('安装内置小说插件'),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: plugins.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) {
                      final item = plugins[i];
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${item.name}  v${item.version}',
                                      style: Theme.of(
                                        ctx,
                                      ).textTheme.titleMedium,
                                    ),
                                  ),
                                  Chip(
                                    label: Text(item.publisherTrustLabel),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  Switch(
                                    value: item.enabled,
                                    onChanged: (v) =>
                                        _manager.setEnabled(item.id, v),
                                  ),
                                ],
                              ),
                              Text(
                                '${item.id} · ${item.author}\n隔离命名空间：${item.storageNamespaceKey}',
                                style: Theme.of(ctx).textTheme.bodySmall,
                              ),
                              if (item.signedRequestHosts.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '核心代签域名：${item.signedRequestHosts.join(", ")}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.deepOrange,
                                    ),
                                  ),
                                ),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (item.enabled && item.supportsDiscover)
                                    FilledButton.tonal(
                                      onPressed: () {
                                        Navigator.of(ctx).push(
                                          MaterialPageRoute<void>(
                                            builder: (_) => PluginDiscoverPage(
                                              plugin: item,
                                            ),
                                          ),
                                        );
                                      },
                                      child: const Text('打开题材发现'),
                                    ),
                                  if (item.enabled &&
                                      item.supportsNovelFullChain)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 8),
                                      child: FilledButton.tonal(
                                        onPressed: () {
                                          Navigator.of(ctx).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) =>
                                                  PluginNovelSearchPage(
                                                    plugin: item,
                                                  ),
                                            ),
                                          );
                                        },
                                        child: const Text('打开小说搜索'),
                                      ),
                                    ),
                                  const SizedBox(width: 4),
                                  PopupMenuButton<String>(
                                    tooltip: '更多操作',
                                    onSelected: (action) {
                                      if (action == 'logs') {
                                        _showLogs(item);
                                      } else if (action == 'sandbox_check') {
                                        _manager.runSandboxSelfCheck(item);
                                        _showLogs(item);
                                      } else if (action == 'isolation_check') {
                                        _showIsolationSelfCheck(item);
                                      } else if (action == 'clear_private') {
                                        final cleared = _manager
                                            .clearPrivateData(item);
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              cleared
                                                  ? '已清除「${item.name}」的私有存储与会话'
                                                  : '私有存储目录暂无数据或宿主未就绪',
                                            ),
                                          ),
                                        );
                                      } else if (action == 'uninstall') {
                                        _manager.uninstall(item.id);
                                      }
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(
                                        value: 'logs',
                                        child: Text('查看运行日志'),
                                      ),
                                      PopupMenuItem(
                                        value: 'isolation_check',
                                        child: Text('调试：隔离存储与会话自检'),
                                      ),
                                      PopupMenuItem(
                                        value: 'clear_private',
                                        child: Text('清除私有数据与会话'),
                                      ),
                                      PopupMenuItem(
                                        value: 'sandbox_check',
                                        child: Text('调试：运行沙箱拦截自检'),
                                      ),
                                      PopupMenuItem(
                                        value: 'uninstall',
                                        child: Text('卸载插件'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

Future<InstalledPlugin?> confirmPluginInstall(
  BuildContext context,
  String zipPath,
) async {
  PluginInspection inspection;
  try {
    inspection = PluginManager.instance.inspectZip(zipPath);
  } catch (e) {
    if (!context.mounted) return null;
    final msg = e.toString().contains('Permission denied')
        ? '无法读取该路径（系统存储权限受限），请通过系统文件选择器「导入 ZIP」选择文件。'
        : 'ZIP 校验失败：$e';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    return null;
  }

  if (!context.mounted) return null;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(inspection.isOfficial ? '安装官方书源插件' : '安装第三方书源插件警告'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${inspection.name}  v${inspection.version}'),
            const SizedBox(height: 4),
            Text(
              'ID：${inspection.id}\n作者：${inspection.author}\n出品标识：${inspection.isOfficial ? "官方出品" : "第三方插件（非官方签名）"}',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            if (!inspection.isOfficial)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '该插件来自第三方，未持有官方出品签名。请确认来源可信后再安装。',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            if (inspection.usesSignedRequests) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.deepOrange.withValues(alpha: 0.15),
                  border: Border.all(color: Colors.deepOrange),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '【核心代签请求能力声明】\n该插件申请通过核心代签访问以下域名：\n${inspection.signedRequestHosts.join("、")}\n核心仅代为注入签名并执行独立限频，不向插件暴露算法或设备标识。',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Text(
              '声明能力：${inspection.capabilities.join(", ")}\n普通网络域名：${inspection.httpHosts.isEmpty ? "无" : inspection.httpHosts.join(", ")}\n私有存储：${inspection.storage ? "是" : "否"}',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('已知晓风险，确认安装'),
        ),
      ],
    ),
  );

  if (confirmed != true || !context.mounted) return null;
  try {
    return await PluginManager.instance.installZip(zipPath);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('安装失败：$e')));
    }
    return null;
  }
}
