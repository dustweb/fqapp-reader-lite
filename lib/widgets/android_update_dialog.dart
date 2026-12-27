import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/android_apk_cache.dart';
import '../services/android_apk_download.dart';
import '../services/android_update_check.dart';
import '../services/android_update_platform.dart';
import '../services/android_update_preferences.dart';
import '../services/app_build_info.dart';
import '../services/app_lock_service.dart';
import '../services/app_update_models.dart';
import 'external_url.dart';
import 'android_update_tools.dart';
import '../services/android_download_progress.dart';
import '../services/android_update_journal.dart';

typedef AndroidUpdateOffer = ({bool preview, AndroidUpdateResult result});

String androidUpdateMessage(AndroidUpdateResult result) {
  if (result.freshnessUnknown) return '无法直连确认最新版本，请稍后重试。';
  final apk = result.apk;
  final retry = result.retryAt;
  return switch (result.status) {
    UpdateStatus.available =>
      apk == null ? '没有可验证的匹配安装包，请查看发布页。' : '发现新版本 v${apk.version}',
    UpdateStatus.current => '已是最新版本',
    UpdateStatus.behind => '当前构建较新，建议保留当前版本。',
    UpdateStatus.unverified =>
      result.target.isEmpty ? '没有可验证的更新清单，请查看发布页。' : '无法确认提交先后，请查看发布页。',
    UpdateStatus.rateLimited =>
      retry == null
          ? '请求过于频繁，请稍后再试。'
          : '请求受限，请于 ${retry.toLocal().toString().split('.').first} 后重试。',
    UpdateStatus.unsupported => '当前安装包的渠道、签名或架构不支持官方覆盖更新。请使用原发布渠道。',
    UpdateStatus.unavailable => '无法获取更新信息，请检查网络或查看发布页。',
  };
}

/// Startup may prompt on the home route only. Never interrupt a reader,
/// a second dialog, or a background session while the request is in flight.
Future<void> showAndroidUpdate(
  BuildContext context, {
  AndroidUpdateCheck? check,
  bool startup = false,
  AndroidUpdateOffer? offer,
  bool direct = false,
  ValueChanged<AndroidUpdateResult>? onRechecked,
  AndroidReturnedInstall? returnedInstall,
  bool autoInstall = false,
  DateTime Function()? now,
}) async {
  if (!context.mounted) return;
  final route = ModalRoute.of(context);
  if (route?.isCurrent == false) return;
  final operation = check ?? AndroidUpdatePool.instance.client();
  final AndroidUpdateOffer initial;
  File? returnedFile;
  VoidCallback? onShown;
  if (returnedInstall != null) {
    // AppLockGate covers the navigator until unlock. Keep the verified file
    // available for a manual tap even when automatic handoff is prohibited.
    returnedFile = File(returnedInstall.path);
    initial = (
      preview: returnedInstall.preview,
      result: AndroidUpdateResult(
        UpdateStatus.available,
        apk: returnedInstall.apk,
      ),
    );
  } else if (startup) {
    bool canPrompt() =>
        context.mounted &&
        route?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!canPrompt()) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await AndroidUpdatePreferences.settle();
      if (!canPrompt() ||
          prefs.getBool(AndroidUpdatePreferences.startupKey) == false) {
        return;
      }
      final preview = AndroidUpdatePreferences.selectedPreview(
        prefs,
        operation,
      );
      final feed = AndroidUpdatePreferences(prefs, preview);
      final clock = now ?? DateTime.now;
      if (!feed.isDue(clock())) return;
      final result = await operation.check(preview, direct: true);
      // Non-actionable responses (including rate limits) belong to the
      // original feed even if the user has since left the home screen.
      if (result.status != UpdateStatus.available ||
          result.apk == null ||
          feed.ignored?.digest == result.apk!.digest) {
        await feed.recordCheck(clock(), result);
        return;
      }
      if (!canPrompt() ||
          prefs.getBool(AndroidUpdatePreferences.startupKey) == false ||
          AndroidUpdatePreferences.selectedPreview(prefs, operation) !=
              preview) {
        return;
      }
      // No storage await between the last route check and pushing the dialog.
      // Only start the normal reminder interval once its first frame is shown.
      onShown = () => unawaited(feed.recordCheck(clock(), result));
      initial = (preview: preview, result: result);
    } on Exception {
      // Manual checks remain available even when startup storage or I/O fails.
      return;
    }
  } else {
    if (offer == null ||
        offer.result.status != UpdateStatus.available ||
        offer.result.apk == null) {
      return;
    }
    initial = offer;
  }
  if (!context.mounted) return;
  final url = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) {
      final dialog = AndroidUpdateDialog(
        check: operation,
        initial: initial,
        startup: startup || returnedInstall != null,
        direct: direct,
        onRechecked: onRechecked,
        returnedFile: returnedFile,
        autoInstall: autoInstall,
      );
      return onShown == null
          ? dialog
          : OnUpdateVisible(onShown: onShown, child: dialog);
    },
  );
  if (url != null && context.mounted) await launchExternalUrl(context, url);
}

class AndroidUpdateDialog extends StatefulWidget {
  const AndroidUpdateDialog({
    super.key,
    this.check,
    this.createDownload,
    this.createProgress,
    required this.initial,
    this.startup = false,
    this.direct = false,
    this.onRechecked,
    this.returnedFile,
    this.autoInstall = false,
  });
  final AndroidUpdateOffer initial;
  final bool startup;
  final bool direct;
  final ValueChanged<AndroidUpdateResult>? onRechecked;
  final File? returnedFile;
  final bool autoInstall;
  final AndroidUpdateCheck? check;
  final AndroidApkDownload Function()? createDownload;
  final AndroidDownloadProgress Function()? createProgress;

  @override
  State<AndroidUpdateDialog> createState() => _AndroidUpdateDialogState();
}

class _AndroidUpdateDialogState extends State<AndroidUpdateDialog>
    with WidgetsBindingObserver {
  bool _details = false;
  late final _check = widget.check ?? AndroidUpdatePool.instance.client();
  late final bool _preview = widget.initial.preview;
  AndroidUpdateResult? _result;
  ({AndroidApkDownload task, AndroidApk apk})? _download;
  ({File file, AndroidApk apk})? _package;
  double _progress = 0;
  bool _ready = true;
  bool _startupSaveFailed = false;
  int? _installId;
  bool _awaitingSettings = false;
  bool _installerOpened = false;
  bool get _installing => _installId != null;
  bool _retryDirect = false;
  bool _preparing = false;
  String? _installFailure;
  AndroidDownloadProgress? _progressService;
  late bool _preferDirect = widget.direct;
  AndroidDownloadFailure? _failure;
  bool _stale = false;
  String? _rejectedDigest;
  bool _leaving = false;
  String? _notice;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final initial = widget.initial;
    _result = initial.result;
    final returned = widget.returnedFile;
    if (returned != null && initial.result.apk != null) {
      _package = (file: returned, apk: initial.result.apk!);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _leaving ||
          ModalRoute.of(context)?.isCurrent != true ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      if (_package != null &&
          widget.autoInstall &&
          AppLockService.instance.status == AppLockStatus.disabled) {
        unawaited(_install(initial.result.apk!, afterPermission: true));
      }
    });
  }

  // Two pointer events can reach the old buttons before the next frame.
  // Claim the current offer synchronously, before any asynchronous work.
  bool get _idle =>
      mounted &&
      !_leaving &&
      !_preparing &&
      _ready &&
      _result != null &&
      _download == null &&
      !_installing;

  bool _canUse(AndroidApk apk) =>
      _idle &&
      identical(_result?.apk, apk) &&
      !_stale &&
      _rejectedDigest != apk.digest;

  Future<void> _ignore(AndroidApk apk) async {
    if (!_canUse(apk) || _package != null) return;
    final dialog = ModalRoute.of(context);
    setState(() => _ready = false);
    var saved = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      saved = await AndroidUpdatePreferences(prefs, _preview).ignore(apk);
    } on Exception {
      saved = false;
    }
    if (!mounted || _leaving) return;
    setState(() {
      _ready = true;
      _startupSaveFailed = !saved;
    });
    if (!saved || dialog == null || !dialog.isActive) return;
    // Async navigation (e.g. resuming audio) can cover us during the write.
    if (dialog.isCurrent) {
      Navigator.pop(context);
    } else {
      dialog.navigator!.removeRoute(dialog);
    }
  }

  Future<void> _refresh(AndroidUpdateResult previous) async {
    if (!_idle || !identical(previous, _result)) return;
    final id = ++_generation;
    setState(() {
      _result = null;
      _notice = null;
      _package = null;
      _installerOpened = false;
      _retryDirect = false;
      _failure = null;
      _installFailure = null;
      _preferDirect = true;
      _stale = false;
    });
    final result = await _check.check(_preview, direct: true);
    if (!mounted || id != _generation) return;
    setState(() => _result = result);
    unawaited(AndroidUpdatePreferences.recordManual(_preview, result));
    widget.onRechecked?.call(result);
    if (widget.onRechecked != null &&
        result.apk == null &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  void _cancel() {
    if (_leaving) return;
    _leaving = true;
    ++_generation;
    _check.cancel();
    _download?.task.cancel();
    _progressService?.end();
    final id = _installId;
    _installId = null;
    if (id != null) unawaited(AndroidUpdatePlatform.cancelInstall(id));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final id = _installId;
    if (id == null || _awaitingSettings || _leaving) return;
    if (state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.detached) {
      return;
    }
    // AppLockGate keeps the old route mounted behind the PIN screen. Invalidate
    // the request even if the native result is already on its way back.
    setState(() {
      _installId = null;
      _notice = '已暂停安装，请重新点「安装更新」。';
    });
    unawaited(AndroidUpdatePlatform.cancelInstall(id));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel();
    super.dispose();
  }

  Future<void> _fetch(AndroidApk apk, {bool direct = false}) async {
    if (!_canUse(apk) || _package != null) return;
    final service = widget.createProgress?.call() ?? AndroidDownloadProgress();
    if (service.enabled) {
      setState(() => _preparing = true);
      try {
        final metered = await service.metered();
        if (!mounted || _leaving || ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        if (metered) {
          final ok = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('使用移动网络下载？'),
              content: Text('当前网络可能按流量计费，完整安装包为 ${apk.sizeLabel}。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('继续下载'),
                ),
              ],
            ),
          );
          if (ok != true) return;
        }
      } finally {
        if (mounted && !_leaving) setState(() => _preparing = false);
      }
      if (!_canUse(apk) ||
          !mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
    }
    _progressService = service;
    final task = widget.createDownload?.call() ?? AndroidApkDownload();
    final generation = ++_generation;
    bool active() =>
        mounted &&
        !_leaving &&
        generation == _generation &&
        identical(_download?.task, task) &&
        identical(_result?.apk, apk);
    setState(() {
      _details = false;
      _download = (task: task, apk: apk);
      _failure = null;
      _installFailure = null;
      _retryDirect = false;
      _preferDirect = direct;
      _progress = 0;
      _notice = null;
    });
    try {
      if (service.enabled) {
        await service.start();
        if (!active()) return;
      }
      final file = await task.download(
        apk,
        direct: direct,
        progress: (value) {
          if (active()) {
            service.report(value);
            setState(() => _progress = value);
          }
        },
      );
      if (!active()) return;
      _package = (file: file, apk: apk);
      _notice = '文件校验通过。首次更新可能需要允许本应用安装未知应用，授权后将重新校验并打开系统安装确认页。';
    } on Exception catch (error) {
      if (!active()) return;
      final reason = AndroidDownloadFailure.from(error);
      _failure = reason;
      _stale = {
        AndroidDownloadFailure.integrity,
        AndroidDownloadFailure.assetChanged,
      }.contains(reason);
      _retryDirect =
          !direct &&
          {
            AndroidDownloadFailure.network,
            AndroidDownloadFailure.timeout,
          }.contains(reason);
      _notice = switch (reason) {
        AndroidDownloadFailure.busy => '上次下载或安装尚未结束，请稍后重试。',
        AndroidDownloadFailure.timeout =>
          direct ? '直连下载超时，请重试。' : '下载超时，请重试或使用官方直连。',
        AndroidDownloadFailure.network =>
          direct ? '直连下载失败，请检查网络。' : '下载失败，请检查网络或尝试官方直连。',
        AndroidDownloadFailure.integrity => '请直连重新检查，确认最新安装包。',
        AndroidDownloadFailure.assetChanged => '安装包已移除或更新，请直连重新检查。',
        AndroidDownloadFailure.insufficientStorage => '可用空间不足，请清理存储或等待上次安装结束。',
        AndroidDownloadFailure.fileSystem => '无法写入缓存，请稍后重试。',
        AndroidDownloadFailure.cancelled => '下载已取消。',
        AndroidDownloadFailure.unexpected => '下载任务异常结束，请重试。',
      };
    } finally {
      service.end();
      if (identical(_progressService, service)) _progressService = null;
      if (active()) {
        setState(() => _download = null);
      }
    }
  }

  // Android delivers onActivityResult before Flutter has necessarily resumed.
  // Only a successful Settings result can enter this short foreground wait.
  Future<bool> _readyAfterPermission(int id) async {
    if (!mounted || _leaving || _installId != id) return false;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(
        onResume: () {
          if (!resumed.isCompleted) resumed.complete();
        },
      );
      try {
        await resumed.future.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        return false;
      } finally {
        listener.dispose();
      }
    }
    return mounted &&
        !_leaving &&
        _installId == id &&
        ModalRoute.of(context)?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        AppLockService.instance.status == AppLockStatus.disabled;
  }

  Future<void> _install(AndroidApk apk, {bool afterPermission = false}) async {
    final package = _package;
    if (!_canUse(apk) || package == null || !identical(package.apk, apk)) {
      return;
    }
    final file = package.file;
    final id = AndroidUpdatePlatform.newOperationId();
    setState(() {
      _installId = id;
      _installFailure = null;
      _installerOpened = false;
      _notice = '正在检查安装包并准备系统安装器…';
    });
    try {
      Future<bool> handoff() => AndroidUpdatePlatform.install(
        file.path,
        apk.version,
        apk.code,
        apk.abi,
        operationId: id,
        sha256: apk.digest,
        bytes: apk.bytes,
        preview: _preview,
      );
      if (_result?.revision != null) {
        await AndroidUpdateJournal.stage(_result!, _preview);
        if (_installId != id || !mounted || _leaving) return;
      }
      var opened = await handoff();
      if (!mounted || _leaving || _installId != id) return;
      if (!opened &&
          !afterPermission &&
          ModalRoute.of(context)?.isCurrent == true) {
        setState(() => _notice = '请允许本应用安装更新，授权后返回即可继续。');
        _awaitingSettings = true;
        final bool granted;
        final bool ready;
        try {
          granted = await AndroidUpdatePlatform.requestInstallPermission(id);
          // Android can deliver the result before the hidden → resumed
          // transition. Keep the request in the Settings phase until then.
          ready = granted && await _readyAfterPermission(id);
        } finally {
          _awaitingSettings = false;
        }
        if (!mounted || _leaving || _installId != id) return;
        if (granted) {
          if (!ready) {
            _notice = '请回到更新弹窗，再点「安装更新」。';
            return;
          }
          // Reuse the original file, digest and version. Never loop back to
          // Settings if the permission was revoked during verification.
          setState(() => _notice = '正在重新校验安装包…');
          opened = await handoff();
          if (_installId != id) return;
        }
      }
      _installerOpened = opened;
      _notice = opened ? '已交给系统安装器，请按系统提示确认。' : '请允许安装来自本应用的更新后，再点「安装更新」。';
    } on PlatformException catch (error) {
      if (_installId != id) return;
      _installFailure = RegExp(r'^[A-Z_]{1,30}$').hasMatch(error.code)
          ? error.code
          : 'INSTALL';
      _notice = error.message ?? '安装失败，请查看发布页。';
      if (error.code == 'MISSING') _package = null;
      const incompatible = {'SIGNATURE', 'PACKAGE', 'ABI'};
      if (incompatible.contains(error.code) ||
          {'PARSE', 'IO', 'VERSION', 'INTEGRITY'}.contains(error.code)) {
        _package = null;
        _rejectedDigest = incompatible.contains(error.code) ? apk.digest : null;
        _stale = error.code == 'VERSION';
        _retryDirect = !_preferDirect && _rejectedDigest == null && !_stale;
        if (!_stale) {
          final cleared = await AndroidApkCache.invalidate(file);
          if (_installId != id) return;
          if (error.code != 'INTEGRITY' &&
              _rejectedDigest == null &&
              (cleared == ApkInvalidation.protected ||
                  cleared == ApkInvalidation.failed)) {
            _retryDirect = false;
            _package = package;
            _notice = cleared == ApkInvalidation.protected
                ? '安装包正在使用，请稍后重试安装。'
                : '无法清理缓存，请重试安装或清理应用缓存。';
          }
        }
      }
    } on TimeoutException {
      if (_installId == id) {
        _installFailure = 'TIMEOUT';
        _notice = '安装准备超时，请重试。';
      }
    } on Exception {
      if (_installId == id) {
        _installFailure = 'INSTALL';
        _notice = '无法打开安装器，请查看发布页。';
      }
    } finally {
      if (mounted && !_leaving && _installId == id) {
        setState(() => _installId = null);
      }
    }
  }

  String _title(AndroidApk? apk, bool rejected) {
    if (_download != null) return _progress == 1 ? '正在校验文件' : '正在下载更新';
    if (_installing) return _awaitingSettings ? '等待安装授权' : '正在校验安装包';
    if (rejected) return '安装包不兼容';
    if (_failure == AndroidDownloadFailure.integrity) return '文件校验失败';
    if (_stale) return '更新包已变化';
    if (_failure != null) return '下载失败';
    if (_installFailure != null) return '安装未完成';
    if (_installerOpened) return '已打开系统安装器';
    if (_package != null) return '更新已准备就绪';
    if (apk != null && _notice != null) return '安装未完成';
    if (apk == null) return '检查更新';
    return _preview ? '发现新预览版' : '发现新版本';
  }

  String _primaryLabel() {
    if (_package != null) return _installerOpened ? '重新打开安装器' : '安装更新';
    if (_failure != null) return _preferDirect ? '直连重试' : '重试下载';
    if (_notice != null && !_preferDirect) return '重新下载';
    return _preferDirect ? '官方直连下载' : '下载 APK';
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final rejected =
        _rejectedDigest != null && _rejectedDigest == result?.apk?.digest;
    final apk = rejected || _stale ? null : result?.apk;
    final busy = _download != null || _installing || _preparing;
    final failed =
        rejected ||
        _stale ||
        _installFailure != null ||
        (_package == null && _notice != null);
    return PopScope<String>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _cancel();
      },
      child: AlertDialog(
        scrollable: true,
        title: Semantics(liveRegion: true, child: Text(_title(apk, rejected))),
        contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (result == null)
              const LinearProgressIndicator()
            else if (rejected)
              const Text('此安装包未通过系统校验，请直连重新检查或查看发布页。')
            else if (apk == null && !_stale)
              Text(androidUpdateMessage(result))
            else if (apk == null && _notice == null)
              const Text('请重新检查当前发布版本。')
            else if (apk != null) ...[
              Text(
                _download != null
                    ? 'v${apk.version}'
                    : 'v${apk.version}  ·  ${apk.sizeLabel}',
              ),
              if (busy || _notice != null || result.notes.isNotEmpty)
                const SizedBox(height: 12),
              if (!busy && _notice == null && result.notes.isNotEmpty)
                _UpdateNotes(key: ValueKey(apk.digest), notes: result.notes),
            ],
            if (_download case final download?) ...[
              LinearProgressIndicator(value: _progress == 1 ? null : _progress),
              const SizedBox(height: 8),
              Text(
                _progress == 1
                    ? '正在核对文件大小和摘要…'
                    : '${(download.apk.bytes * _progress / 1048576).toStringAsFixed(1)} MiB / ${download.apk.sizeLabel} · ${(_progress * 100).floor()}%',
              ),
            ],
            if (_notice != null) ...[
              if (apk == null) const SizedBox(height: 8),
              Semantics(liveRegion: true, child: Text(_notice!)),
            ],
            if (!busy && result != null && (apk == null || failed))
              _links(result, retryApk: _retryDirect ? apk : null),
            if (!busy &&
                result != null &&
                (failed ||
                    {
                      UpdateStatus.unavailable,
                      UpdateStatus.rateLimited,
                      UpdateStatus.unverified,
                    }.contains(result.status)))
              UpdateDiagnostics(
                result: result,
                preview: _preview,
                direct: _preferDirect,
                failure: _failure?.name ?? _installFailure,
              ),
            if (!busy && apk != null && !failed) ...[
              const SizedBox(height: 12),
              const Divider(height: 1),
              _detailsSection(result!, apk),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              _download != null
                  ? '取消下载'
                  : _installing
                  ? '取消校验'
                  : !widget.startup || failed
                  ? '关闭'
                  : '稍后',
            ),
          ),
          if (!busy && apk != null)
            FilledButton(
              onPressed: !_ready
                  ? null
                  : _package == null
                  ? () => _fetch(apk, direct: _preferDirect)
                  : () => _install(apk),
              child: Text(_primaryLabel()),
            ),
        ],
      ),
    );
  }

  Widget _links(AndroidUpdateResult result, {AndroidApk? retryApk}) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      children: [
        if (retryApk != null)
          TextButton(
            onPressed: _ready ? () => _fetch(retryApk, direct: true) : null,
            child: const Text('官方直连下载'),
          )
        else if (result.status != UpdateStatus.unsupported &&
            (_failure == null || _stale))
          TextButton(
            onPressed: _ready ? () => _refresh(result) : null,
            child: const Text('直连重新检查'),
          ),
        TextButton(
          onPressed: _ready
              ? () {
                  if (_idle && identical(_result, result)) {
                    Navigator.pop(context, result.releasePage(_preview));
                  }
                }
              : null,
          child: const Text('查看发布页'),
        ),
      ],
    );
  }

  Widget _detailsSection(AndroidUpdateResult result, AndroidApk apk) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.6,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: _details,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('更新详情'),
            trailing: Icon(_details ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => _details = !_details),
          ),
        ),
        if (_details) ...[
          Text('当前版本：${AppBuildInfo.label}', style: caption),
          if (result.target.isNotEmpty)
            Text('发布版本：${result.target}', style: caption),
          if (_package == null)
            Text(
              '${apk.abi} · ${_preferDirect ? "通过 GitHub 直连下载。" : "默认通过 v6.gh-proxy.org 下载。"}',
              style: caption,
            ),
          if (_package == null)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('使用官方直连'),
              value: _preferDirect,
              onChanged: !_ready
                  ? null
                  : (value) {
                      if (_canUse(apk)) setState(() => _preferDirect = value);
                    },
            ),
          _links(result),
          if (widget.startup && _package == null)
            TextButton(
              onPressed: _ready ? () => _ignore(apk) : null,
              child: const Text('忽略此版本'),
            ),
          if (_startupSaveFailed)
            Semantics(liveRegion: true, child: const Text('无法保存更新提醒设置，请重试。')),
        ],
      ],
    );
  }
}

class _UpdateNotes extends StatefulWidget {
  const _UpdateNotes({required super.key, required this.notes});
  final String notes;
  @override
  State<_UpdateNotes> createState() => _UpdateNotesState();
}

class _UpdateNotesState extends State<_UpdateNotes> {
  bool _expanded = false;
  @override
  Widget build(BuildContext context) {
    final notes = widget.notes;
    final summary = notes.characters
        .take(100)
        .toString()
        .split('\n')
        .take(4)
        .join('\n')
        .trimRight();
    final shorten = summary != notes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_expanded)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .27,
            ),
            child: SingleChildScrollView(primary: false, child: Text(notes)),
          )
        else
          Text(shorten ? '$summary…' : notes),
        if (shorten)
          TextButton(
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? '收起' : '展开全文'),
          ),
      ],
    );
  }
}
