import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/backend_service.dart';
import '../services/failover_backend_transport.dart';
import '../services/vps_backend_transport.dart';
import '../services/vps_fallback_preferences.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Settings page for dual-path backend routing (local Rust core + remote VPS
/// fallback). Renders consistently under Classic, Archive, Dark, E-ink,
/// Mobile, and Windows two-pane shells.
class VpsFallbackSettingsPage extends StatefulWidget {
  const VpsFallbackSettingsPage({
    super.key,
    this.preferences,
    this.failoverTransport,
    this.vpsTransport,
    this.ensureLocalCoreRunning,
  });

  final VpsFallbackPreferences? preferences;
  final FailoverBackendTransport? failoverTransport;
  final VpsBackendTransport? vpsTransport;

  /// Starts the local Rust core when a mode switch needs it. Defaults to
  /// [BackendService.ensureLocalCoreRunning]; widget tests inject a callback
  /// instead of touching the real native backend.
  final Future<void> Function()? ensureLocalCoreRunning;

  @override
  State<VpsFallbackSettingsPage> createState() =>
      _VpsFallbackSettingsPageState();
}

class _VpsFallbackSettingsPageState extends State<VpsFallbackSettingsPage> {
  late final VpsFallbackPreferences _prefs =
      widget.preferences ?? VpsFallbackPreferences.instance;
  late final FailoverBackendTransport? _failover =
      widget.failoverTransport ?? BackendService.instance.failoverTransport;
  late final bool _ownsVpsTransport =
      widget.vpsTransport == null && _failover == null;
  late final VpsBackendTransport _vps =
      widget.vpsTransport ??
      _failover?.vpsTransport ??
      VpsBackendTransport(preferences: _prefs);

  late final TextEditingController _urlController = TextEditingController(
    text: _prefs.config.value.serverUrl,
  );
  late final TextEditingController _secretController = TextEditingController(
    text: _prefs.customSecret.value,
  );

  bool _urlEdited = false;
  bool _secretEdited = false;
  bool _obscureSecret = true;
  bool _saving = false;
  bool _probing = false;
  bool _hydrated = false;
  int _probeSeq = 0;
  String? _urlError;
  String? _modeHint;
  String? _saveMessage;
  bool _saveIsError = false;
  VpsHealthProbeResult? _probeResult;

  @override
  void initState() {
    super.initState();
    _prefs.config.addListener(_onPrefsChanged);
    _prefs.customSecret.addListener(_onPrefsChanged);
    _failover?.state.addListener(_onRouteChanged);
    unawaited(_hydrate());
  }

  Future<void> _hydrate() async {
    await _prefs.ensureLoaded();
    if (!mounted) return;
    setState(() {
      _hydrated = true;
      if (!_urlEdited) {
        _urlController.text = _prefs.config.value.serverUrl;
      }
      if (!_secretEdited) {
        _secretController.text = _prefs.customSecret.value;
      }
    });
  }

  void _invalidateProbe() {
    _probeSeq++;
    _probing = false;
    _probeResult = null;
  }

  void _showSnackBar(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.clearSnackBars();
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _ensureLocalCore() async {
    if (BackendService.instance.isLocalCoreRunning) return;
    final starter =
        widget.ensureLocalCoreRunning ??
        BackendService.instance.ensureLocalCoreRunning;
    try {
      await starter();
    } catch (error) {
      if (!mounted) return;
      _showSnackBar('本地核心启动失败：$error');
    }
  }

  void _onPrefsChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onRouteChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _prefs.config.removeListener(_onPrefsChanged);
    _prefs.customSecret.removeListener(_onPrefsChanged);
    _failover?.state.removeListener(_onRouteChanged);
    _urlController.dispose();
    _secretController.dispose();
    if (_ownsVpsTransport) {
      unawaited(_vps.close());
    }
    super.dispose();
  }

  BackendRouteSnapshot _currentSnapshot() {
    final live = _failover?.state.value;
    if (live != null) return live;
    final cfg = _prefs.config.value;
    return BackendRouteSnapshot(
      mode: cfg.mode,
      activeRoute: cfg.mode == BackendRouteMode.vpsOnly
          ? ActiveBackendRoute.vps
          : ActiveBackendRoute.local,
      consecutiveLocalFailures: 0,
      failureThreshold: cfg.failureThreshold,
      vpsConfigured: _prefs.isVpsReady,
      localAvailable: true,
      halfOpenProbing: false,
    );
  }

  String _draftEffectiveSecret() {
    final draftConfig = _prefs.config.value.copyWith(
      serverUrl: VpsFallbackConfig.normalizeUrl(_urlController.text),
    );
    return draftConfig.effectiveSecret(_secretController.text);
  }

  Future<void> _selectMode(BackendRouteMode mode) async {
    if (_saving || !_hydrated) return;
    final current = _prefs.config.value;
    if (current.mode == mode && _modeHint == null) return;
    final effectiveUrl = VpsFallbackConfig.normalizeUrl(_urlController.text);
    if (mode == BackendRouteMode.vpsOnly &&
        !_prefs.isVpsReadyFor(
          serverUrl: effectiveUrl,
          secretOverride: _secretController.text,
        )) {
      _showSnackBar(
        '启用仅 VPS 模式前，请先配置有效的 HTTPS（本机允许 localhost）VPS 地址和 HMAC 密钥并保存。',
      );
      return;
    }
    setState(() {
      _saving = true;
      _saveMessage = null;
      _modeHint = null;
    });
    try {
      final next = mode == BackendRouteMode.vpsOnly
          ? current.copyWith(mode: mode, serverUrl: effectiveUrl)
          : current.copyWith(mode: mode);
      await _prefs.save(
        next,
        customSecret: mode == BackendRouteMode.vpsOnly
            ? _secretController.text
            : null,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _modeHint = null;
      });
      if (mode != BackendRouteMode.vpsOnly) {
        unawaited(_ensureLocalCore());
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveIsError = true;
        _saveMessage = '切换线路模式失败：$error';
      });
    }
  }

  Future<void> _saveConfig() async {
    if (_saving || !_hydrated) return;
    final rawUrl = _urlController.text;
    final error = VpsFallbackConfig.validateUrl(rawUrl);
    if (error != null) {
      setState(() {
        _invalidateProbe();
        _urlError = error;
        _saveIsError = true;
        _saveMessage = null;
      });
      return;
    }
    final normalizedUrl = VpsFallbackConfig.normalizeUrl(rawUrl);
    if (_prefs.config.value.mode == BackendRouteMode.vpsOnly &&
        !_prefs.isVpsReadyFor(
          serverUrl: normalizedUrl,
          secretOverride: _secretController.text,
        )) {
      setState(() {
        _invalidateProbe();
        _urlError = null;
      });
      _showSnackBar(
        '启用仅 VPS 模式前，请先配置有效的 HTTPS（本机允许 localhost）VPS 地址和 HMAC 密钥并保存。',
      );
      return;
    }
    setState(() {
      _invalidateProbe();
      _urlError = null;
      _saving = true;
      _saveMessage = null;
      _saveIsError = false;
    });
    try {
      await _prefs.save(
        _prefs.config.value.copyWith(serverUrl: normalizedUrl),
        customSecret: _secretController.text,
      );
      if (!mounted) return;
      final isCustomHost = !VpsFallbackConfig.hasSameOrigin(
        normalizedUrl,
        VpsFallbackConfig.defaultServerUrl,
      );
      setState(() {
        _invalidateProbe();
        _urlController.text = normalizedUrl;
        _urlEdited = false;
        _secretEdited = false;
        _saving = false;
        _saveIsError = false;
        if (isCustomHost && _prefs.effectiveSecret.isEmpty) {
          _saveMessage = '已保存地址；自定义域名不会使用内置密钥，请填写对应的 HMAC 密钥以启用 VPS。';
        } else {
          _saveMessage = '已保存并应用 VPS 配置';
        }
        if (_prefs.isVpsReady) {
          _modeHint = null;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveIsError = true;
        _saveMessage = '保存失败：$error';
      });
    }
  }

  Future<void> _resetDefault() async {
    if (_saving || !_hydrated) return;
    setState(() {
      _invalidateProbe();
      _saving = true;
      _urlError = null;
      _saveMessage = null;
      _saveIsError = false;
      _modeHint = null;
    });
    try {
      await _prefs.save(
        const VpsFallbackConfig(
          mode: BackendRouteMode.auto,
          serverUrl: VpsFallbackConfig.defaultServerUrl,
        ),
        customSecret: '',
      );
      if (!mounted) return;
      setState(() {
        _invalidateProbe();
        _urlController.text = VpsFallbackConfig.defaultServerUrl;
        _secretController.text = '';
        _urlEdited = false;
        _secretEdited = false;
        _saving = false;
        _saveIsError = false;
        _saveMessage = '已恢复默认地址与自动切换模式';
      });
      unawaited(_ensureLocalCore());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveIsError = true;
        _saveMessage = '恢复默认失败：$error';
      });
    }
  }

  Future<void> _probeVps() async {
    if (_probing || !_hydrated) return;
    final seq = ++_probeSeq;
    final rawUrl = _urlController.text;
    final urlValidation = VpsFallbackConfig.validateUrl(rawUrl);
    if (urlValidation != null) {
      setState(() {
        _urlError = urlValidation;
        _probeResult = VpsHealthProbeResult(
          healthzOk: false,
          healthOk: false,
          summary: '地址无效：$urlValidation',
          error: urlValidation,
        );
      });
      return;
    }
    setState(() {
      _urlError = null;
      _probing = true;
      _probeResult = null;
    });
    final secret = _draftEffectiveSecret();
    final result = await _vps.probeHealth(
      serverUrlOverride: rawUrl,
      secretOverride: secret,
    );
    if (!mounted || seq != _probeSeq) return;
    setState(() {
      _probing = false;
      _probeResult = result;
    });
  }

  void _switchBackToLocal() {
    _failover?.resetFailoverState();
    setState(() {
      _saveIsError = false;
      _saveMessage = '已切回本地核心线路';
    });
    unawaited(_ensureLocalCore());
  }

  String _formatTimestamp(DateTime time) {
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    final ss = time.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isClassic = AppUiScope.isClassic(context);
    final isEink = palette.eink;
    final snapshot = _currentSnapshot();
    final isVpsActive = snapshot.activeRoute == ActiveBackendRoute.vps;
    final canSwitchBackLocal =
        _failover != null &&
        snapshot.mode == BackendRouteMode.auto &&
        isVpsActive;
    final successColor = isEink
        ? palette.ink
        : (palette.dark ? const Color(0xFF6EE7A0) : const Color(0xFF1B7A3D));
    final errorColor = isEink ? palette.ink : scheme.error;
    final dotColor = isVpsActive ? palette.accentText : successColor;

    return SettingsArchivePage(
      title: '后端线路',
      code: 'SYSTEM / BACKEND ROUTE',
      child: ListView(
        key: const ValueKey('vps-settings-list'),
        padding: featurePadding(context),
        children: [
          const SettingsSection(
            title: '当前线路状态',
            code: 'ROUTE STATUS',
            subtitle: '本地核心优先，异常时无缝切换至 VPS 兜底',
          ),
          const SizedBox(height: 8),
          SettingsCard(
            classicDividers: false,
            children: [
              SettingsCardRow(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          key: const ValueKey('vps-route-status-dot'),
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: dotColor,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: AppText(
                            isVpsActive ? '当前走 VPS 后端' : '当前走本地核心',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: isEink || isClassic
                                  ? palette.ink
                                  : scheme.onSurface,
                            ),
                          ),
                        ),
                        Container(
                          key: const ValueKey('vps-mode-badge'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isEink ? palette.surface : palette.soft,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: palette.line, width: 1),
                          ),
                          child: AppText(
                            snapshot.mode.shortLabel,
                            style: TextStyle(fontSize: 12, color: palette.ink),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SettingsHint(
                      _prefs.isVpsReady
                          ? 'VPS 兜底状态：已就绪（${VpsFallbackConfig.normalizeUrl(_prefs.config.value.serverUrl)}）'
                          : 'VPS 兜底状态：未就绪（需配置有效地址与 HMAC 密钥）',
                    ),
                    if (snapshot.consecutiveLocalFailures > 0) ...[
                      const SizedBox(height: 4),
                      SettingsHint(
                        '本地连续失败：${snapshot.consecutiveLocalFailures}/${snapshot.failureThreshold} 次',
                        emphasis: true,
                      ),
                    ],
                    if (snapshot.lastFailureReason != null ||
                        snapshot.lastSwitchAt != null) ...[
                      const SizedBox(height: 4),
                      SettingsHint(
                        [
                          if (snapshot.lastSwitchAt != null)
                            '最近切换 ${_formatTimestamp(snapshot.lastSwitchAt!)}',
                          if (snapshot.lastFailureReason != null)
                            '原因：${snapshot.lastFailureReason}',
                        ].join(' · '),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        SettingsAction(
                          key: const ValueKey('vps-probe-button'),
                          label: _probing ? '正在测试…' : '测试 VPS 连通性',
                          icon: LucideIcons.activity,
                          style: SettingsActionStyle.outlined,
                          onPressed: _probing || !_hydrated ? null : _probeVps,
                        ),
                        if (canSwitchBackLocal)
                          SettingsAction(
                            key: const ValueKey('vps-switch-local-button'),
                            label: '立即切回本地',
                            icon: LucideIcons.rotate_ccw,
                            style: SettingsActionStyle.text,
                            onPressed: _switchBackToLocal,
                          ),
                      ],
                    ),
                    if (_probeResult != null) ...[
                      const SizedBox(height: 10),
                      Semantics(
                        liveRegion: true,
                        child: AppText(
                          key: const ValueKey('vps-probe-result'),
                          _probeResult!.summary,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: _probeResult!.isHealthy
                                ? successColor
                                : errorColor,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          const SettingsSection(
            title: '线路切换模式',
            code: 'ROUTE MODE',
            subtitle: '番茄账号同步等隐私接口始终留在本地，不经过 VPS',
          ),
          const SizedBox(height: 8),
          SettingsCard(
            classicDividers: false,
            children: [
              _ModeOptionRow(
                key: const ValueKey('vps-mode-auto'),
                title: BackendRouteMode.auto.label,
                subtitle: '本地连续失败 3 次后自动切换至 VPS，60 秒后自动探测恢复',
                selected: snapshot.mode == BackendRouteMode.auto,
                onTap: () => _selectMode(BackendRouteMode.auto),
              ),
              _ModeOptionRow(
                key: const ValueKey('vps-mode-local'),
                title: BackendRouteMode.localOnly.label,
                subtitle: '始终使用本机 Rust 核心，不请求远程 VPS',
                selected: snapshot.mode == BackendRouteMode.localOnly,
                onTap: () => _selectMode(BackendRouteMode.localOnly),
              ),
              _ModeOptionRow(
                key: const ValueKey('vps-mode-vps'),
                title: BackendRouteMode.vpsOnly.label,
                subtitle: '常规业务请求全部走 VPS 后端',
                selected: snapshot.mode == BackendRouteMode.vpsOnly,
                onTap: () => _selectMode(BackendRouteMode.vpsOnly),
              ),
            ],
          ),
          if (_modeHint != null) ...[
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: SettingsHint(_modeHint!, emphasis: true),
            ),
          ],
          const SizedBox(height: 18),
          const SettingsSection(
            title: 'VPS 后端配置',
            code: 'VPS CONFIG',
            subtitle: '支持自建域名，仅本机调试允许 HTTP',
          ),
          const SizedBox(height: 8),
          SettingsCard(
            classicDividers: false,
            children: [
              SettingsCardRow(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const ValueKey('vps-url-field'),
                      controller: _urlController,
                      enabled: !_saving,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      onChanged: (_) => setState(() {
                        _urlEdited = true;
                        _urlError = null;
                        _saveMessage = null;
                        _invalidateProbe();
                      }),
                      decoration: InputDecoration(
                        labelText: 'VPS 后端地址',
                        hintText: VpsFallbackConfig.defaultServerUrl,
                        errorText: _urlError,
                        errorMaxLines: 3,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('vps-secret-field'),
                      controller: _secretController,
                      enabled: !_saving,
                      obscureText: _obscureSecret,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.done,
                      onChanged: (_) => setState(() {
                        _secretEdited = true;
                        _saveMessage = null;
                        _invalidateProbe();
                      }),
                      onSubmitted: (_) => _saveConfig(),
                      decoration: InputDecoration(
                        labelText: 'HMAC 密钥（可选）',
                        hintText: '默认域名可留空；自定义域名必须填写',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          tooltip: _obscureSecret ? '显示密钥' : '隐藏密钥',
                          onPressed: () =>
                              setState(() => _obscureSecret = !_obscureSecret),
                          icon: Icon(
                            _obscureSecret
                                ? LucideIcons.eye
                                : LucideIcons.eye_off,
                            size: 18,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const SettingsHint(
                      '内置密钥仅绑定默认域名，修改为自定义域名时不会发送内置密钥，需填写自建节点的 HMAC 密钥。',
                      fontSize: 12,
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: SettingsAction(
                            key: const ValueKey('vps-reset-default-button'),
                            label: '恢复默认',
                            style: SettingsActionStyle.outlined,
                            expand: true,
                            onPressed: _saving || !_hydrated
                                ? null
                                : _resetDefault,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: SettingsAction(
                            key: const ValueKey('vps-save-button'),
                            label: _saving ? '正在保存…' : '保存并应用',
                            style: SettingsActionStyle.filled,
                            expand: true,
                            onPressed: _saving || !_hydrated
                                ? null
                                : _saveConfig,
                          ),
                        ),
                      ],
                    ),
                    if (_saveMessage != null) ...[
                      const SizedBox(height: 10),
                      Semantics(
                        liveRegion: true,
                        child: AppText(
                          key: const ValueKey('vps-save-message'),
                          _saveMessage!,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: _saveIsError
                                ? errorColor
                                : (isEink || isClassic
                                      ? palette.ink
                                      : scheme.onSurface),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ModeOptionRow extends StatelessWidget {
  const _ModeOptionRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isClassic = AppUiScope.isClassic(context);
    final palette = HomePalette.of(context);
    final activeColor = palette.accentText;
    final inactiveColor = palette.muted;

    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: isClassic
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
              : const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Icon(
                selected
                    ? CupertinoIcons.checkmark_circle_fill
                    : CupertinoIcons.circle,
                size: 20,
                color: selected ? activeColor : inactiveColor,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: palette.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    AppText(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: palette.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
