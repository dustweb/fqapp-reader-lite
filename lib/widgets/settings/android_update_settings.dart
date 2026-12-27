import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/android_update_check.dart';
import '../../services/android_update_preferences.dart';
import '../../services/app_update_models.dart';
import '../android_update_dialog.dart';
import '../android_update_tools.dart';
import '../app_ui/app_ui_scope.dart';
import '../external_url.dart';
import '../home/home_design.dart';
import 'settings_widgets.dart';

/// About owns manual checks. Changing preferences never starts a request.
class AndroidUpdateSettings extends StatefulWidget {
  const AndroidUpdateSettings({super.key, this.check});
  final AndroidUpdateCheck? check;

  @override
  State<AndroidUpdateSettings> createState() => _AndroidUpdateSettingsState();
}

class _AndroidUpdateSettingsState extends State<AndroidUpdateSettings>
    with AutomaticKeepAliveClientMixin {
  late final _check = widget.check ?? AndroidUpdatePool.instance.client();
  late bool _preview = _check.channel == 'preview';
  bool _automatic = true;
  bool _saving = true;
  bool _checking = false;
  int _generation = 0;
  String? _error;
  String? _ignored;
  DateTime? _last;
  bool _direct = false;
  AndroidUpdateResult? _result;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    if (_checking) _check.cancel();
    super.dispose();
  }

  void _read(SharedPreferences prefs) {
    _preview = AndroidUpdatePreferences.selectedPreview(prefs, _check);
    _automatic = prefs.getBool(AndroidUpdatePreferences.startupKey) ?? true;
    final feed = AndroidUpdatePreferences(prefs, _preview);
    _last = feed.lastCheck;
    final ignored = feed.ignored;
    _ignored = ignored == null
        ? null
        : ignored.version == null
        ? '已忽略一个版本'
        : '已忽略 v${ignored.version}';
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await AndroidUpdatePreferences.settle();
      if (mounted) _read(prefs);
    } on Exception {
      _error = '无法读取更新设置，仍可手动检查。';
    }
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _save(Future<bool> Function(SharedPreferences) write) async {
    if (_saving) return;
    setState(() => _saving = true);
    var saved = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      saved = await write(prefs);
      if (mounted && saved) _read(prefs);
    } on Exception {
      saved = false;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = saved ? null : '无法保存更新提醒设置，请重试。';
    });
  }

  void _channel(bool preview) {
    if (_saving) return;
    ++_generation;
    if (_checking) _check.cancel();
    _checking = false;
    _result = null;
    unawaited(
      _save(
        (prefs) => AndroidUpdatePreferences.saveBool(
          prefs,
          AndroidUpdatePreferences.previewKey,
          preview,
        ),
      ),
    );
  }

  Future<void> _run({bool direct = false}) async {
    if (_checking || _saving) return;
    final id = ++_generation;
    final preview = _preview;
    setState(() {
      _checking = true;
      _result = null;
    });
    final result = await _check.check(preview, direct: direct);
    if (!mounted || id != _generation) return;
    setState(() {
      _checking = false;
      _result = result;
      _direct = direct;
      if (result.status != UpdateStatus.unsupported) _last = DateTime.now();
    });
    unawaited(AndroidUpdatePreferences.recordManual(preview, result));
    if (result.status != UpdateStatus.available ||
        result.apk == null ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    await showAndroidUpdate(
      context,
      check: _check,
      offer: (preview: preview, result: result),
      direct: direct,
      onRechecked: (updated) {
        if (mounted && id == _generation) {
          setState(() {
            _result = updated;
            _direct = true;
            _last = DateTime.now();
          });
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final classic = AppUiScope.isClassic(context);
    final result = _result;
    final busy = _checking || _saving;
    final status = _checking
        ? '正在检查更新…'
        : result == null
        ? '检查 Android 更新'
        : androidUpdateMessage(result);
    final summary =
        result != null &&
            (result.status == UpdateStatus.unverified ||
                result.status == UpdateStatus.rateLimited) &&
            result.target.isNotEmpty
        ? '$status\n待核实版本：${result.target}'
        : status;
    Widget toggle(
      IconData icon,
      String title,
      String subtitle,
      bool value,
      ValueChanged<bool> change,
    ) => SettingsRow(
      icon: icon,
      iconTile: classic,
      title: title,
      subtitle: subtitle,
      enabled: !_saving,
      showChevron: false,
      trailing: SettingsSwitch(
        value: value,
        onChanged: _saving ? null : change,
        semanticLabel: title,
      ),
      onTap: () => change(!value),
    );
    final rows = <Widget>[
      Semantics(
        liveRegion: true,
        child: SettingsRow(
          icon: LucideIcons.refresh_cw,
          iconTile: classic,
          title: '检查更新',
          subtitle: summary,
          enabled: !busy,
          trailing: _checking
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
          onTap: _run,
        ),
      ),
      if (result != null)
        Wrap(
          children: [
            if (result.status == UpdateStatus.unavailable ||
                result.status == UpdateStatus.unverified)
              TextButton(
                onPressed: busy ? null : () => _run(direct: true),
                child: const Text('直连重新检查'),
              ),
            if ({
              UpdateStatus.unavailable,
              UpdateStatus.unverified,
              UpdateStatus.rateLimited,
            }.contains(result.status))
              UpdateDiagnostics(
                result: result,
                preview: _preview,
                direct: _direct,
              ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => launchExternalUrl(
                      context,
                      result.releasePage(_preview),
                    ),
              child: const Text('查看发布页'),
            ),
          ],
        ),
      toggle(
        LucideIcons.clock,
        '启动时检查更新',
        _preview ? '预览版每 6 小时检查一次' : '正式版每 24 小时检查一次',
        _automatic,
        (value) => _save(
          (prefs) => AndroidUpdatePreferences.saveBool(
            prefs,
            AndroidUpdatePreferences.startupKey,
            value,
          ),
        ),
      ),
      toggle(
        LucideIcons.flask_conical,
        '接收预览版',
        _preview
            ? '检查滚动预览版，可能不稳定'
            : _check.channel == 'preview'
            ? '只检查后续正式版，不会自动切换或降级。'
            : '只检查正式版',
        _preview,
        _channel,
      ),
      if (_ignored != null)
        SettingsRow(
          icon: LucideIcons.bell,
          iconTile: classic,
          title: _ignored!,
          subtitle: '恢复更新提醒',
          enabled: !_saving,
          onTap: () => _save(
            (prefs) => AndroidUpdatePreferences(prefs, _preview).restore(),
          ),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SettingsSectionHeader(title: '应用更新'),
        const SizedBox(height: 12),
        if (classic)
          SettingsGroupCard(children: rows)
        else
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(
                height: 0,
                thickness: 0,
                color: HomePalette.of(context).line,
              ),
            rows[i],
          ],
        if (_last != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              '上次检查 ${_last!.toLocal().toString().substring(0, 16)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              onPressed: () => showUpdateHistory(context),
              child: const Text('更新记录'),
            ),
            const UpdateCacheControl(),
          ],
        ),
        if (_error != null)
          Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }
}
