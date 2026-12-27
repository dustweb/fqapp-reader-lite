import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/android_apk_download.dart';
import '../services/android_update_check.dart';
import '../services/android_update_journal.dart';
import '../services/android_update_release.dart';
import '../services/app_build_info.dart';
import 'app_lock_gate.dart';
import 'external_url.dart';

/// Count the first visible frame once, even when the dialog initially
/// builds underneath the PIN screen.
class OnUpdateVisible extends StatefulWidget {
  const OnUpdateVisible({
    super.key,
    required this.onShown,
    required this.child,
  });
  final VoidCallback onShown;
  final Widget child;

  @override
  State<OnUpdateVisible> createState() => _OnUpdateVisibleState();
}

class _OnUpdateVisibleState extends State<OnUpdateVisible> {
  bool _attempted = false;

  @override
  Widget build(BuildContext context) {
    // Preserve the startup rule: an interrupted first frame does not start
    // a reminder interval. A frame hidden by the PIN is not that first frame.
    if (!_attempted && !AppLockGate.covers(context)) {
      _attempted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            AppLockGate.covers(context) ||
            ModalRoute.isCurrentOf(context) != true ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        widget.onShown();
      });
    }
    return widget.child;
  }
}

Future<bool> showInstalledUpdate(BuildContext context) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final entry = await AndroidUpdateJournal.installed(prefs);
    if (entry == null ||
        !context.mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return false;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => InstalledUpdateDialog(prefs: prefs, entry: entry),
    );
    return true;
  } on Exception {
    return false;
  }
}

class InstalledUpdateDialog extends StatelessWidget {
  const InstalledUpdateDialog({
    super.key,
    required this.prefs,
    required this.entry,
  });

  final SharedPreferences prefs;
  final UpdateEntry entry;

  @override
  Widget build(BuildContext context) => OnUpdateVisible(
    onShown: () => unawaited(
      AndroidUpdateJournal.shown(prefs, entry).catchError((Object _) {}),
    ),
    child: AlertDialog(
      title: Text('已更新至 v${entry.version}'),
      scrollable: true,
      content: Text(entry.notes.isEmpty ? '本次更新没有附加说明。' : entry.notes),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

Future<void> showUpdateHistory(BuildContext context) async {
  var entries = <UpdateEntry>[];
  try {
    entries = AndroidUpdateJournal.history(
      await SharedPreferences.getInstance(),
    );
  } on Exception {
    // The official release list remains available.
  }
  if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return;
  final open = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('更新记录'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (entries.isEmpty) const Text('还没有通过应用安装的更新记录，可在发布页查看历史版本。'),
          for (final entry in entries)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(entry.label),
              children: [Text(entry.notes.isEmpty ? '暂无更新说明' : entry.notes)],
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('全部历史版本'),
        ),
      ],
    ),
  );
  if (open == true && context.mounted) {
    await launchExternalUrl(context, androidReleases);
  }
}

class UpdateCacheControl extends StatefulWidget {
  const UpdateCacheControl({super.key});
  @override
  State<UpdateCacheControl> createState() => _CacheState();
}

class _CacheState extends State<UpdateCacheControl> {
  bool busy = false;
  String? status;
  Future<void> manage(bool clear) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final bytes = await AndroidApkDownload.cacheBytes(clear: clear);
      status = '${(bytes / 1048576).toStringAsFixed(1)} MiB';
      if (clear && bytes > 0) status = '$status · 已保留占用中的文件';
    } catch (_) {
      status = '缓存正忙或不可用，请稍后重试';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      TextButton(
        onPressed: busy ? null : () => manage(false),
        child: const Text('查看更新缓存'),
      ),
      if (status != null) Text(status!),
      if (status != null)
        TextButton(
          onPressed: busy ? null : () => manage(true),
          child: const Text('清理安装包缓存'),
        ),
    ],
  );
}

class UpdateDiagnostics extends StatelessWidget {
  const UpdateDiagnostics({
    super.key,
    required this.result,
    required this.preview,
    required this.direct,
    this.failure,
  });
  final AndroidUpdateResult result;
  final bool preview;
  final bool direct;
  final String? failure;
  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () async {
      // Allowlist non-sensitive fields. No URLs, headers, file paths or raw exceptions.
      final apk = result.apk;
      final report = [
        'Android · ${AppBuildInfo.label}',
        preview ? '预览版' : '正式版',
        direct ? '直连' : '默认线路',
        if (apk != null) 'v${apk.version} · ${apk.abi} · ${apk.sizeLabel}',
        failure ?? result.status.name,
        if (result.retryAt != null) '重试时间 ${result.retryAt!.toUtc()}',
      ].join('\n');
      var copied = false;
      try {
        await Clipboard.setData(ClipboardData(text: report));
        copied = true;
      } on Exception {
        copied = false;
      }
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(copied ? '已复制更新诊断信息' : '复制失败，请重试')),
        );
      }
    },
    child: const Text('复制诊断信息'),
  );
}
