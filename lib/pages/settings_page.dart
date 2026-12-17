import '../services/tablet_preferences.dart';

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_theme.dart';
import '../services/app_theme_style.dart';
import '../services/audio_preferences.dart';
import '../services/platform_capabilities.dart';
import '../models/audio_extra.dart';
import '../services/drama_feature_preferences.dart';
import '../services/startup_preferences.dart';
import '../services/desktop_platform.dart';
import '../services/linux_platform.dart' show isLinuxDesktop;
import '../services/player_layout_preferences.dart';
import '../services/player_preferences.dart';
import '../services/book_open_preferences.dart';
import '../services/boss_key_preferences.dart';
import '../services/playback_hotkey_preferences.dart';
import '../services/drama_mute_preferences.dart';
import '../services/haptic_preferences.dart';
import '../services/library_store.dart';
import '../widgets/desktop_settings_body.dart';
import '../widgets/theme_backdrop.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/liquid_theme_reveal.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/settings/settings_home_list.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'about_page.dart';
import 'app_lock_settings_page.dart';
import 'core_library_page.dart';
import 'legado_source_manager_page.dart';
import 'plugin_manager_page.dart';
import 'api_service_page.dart';
import 'lan_web_transfer_page.dart';
import 'proxy_settings_page.dart';
import 'boss_key_settings_page.dart';
import 'playback_hotkey_settings_page.dart';
import 'cached_library_page.dart';
import 'screen_capture_settings_page.dart';
import 'library_backup_page.dart';
import 'multi_device_sync_page.dart';
import 'settings_category_page.dart';
import 'system_tts_settings_page.dart';
import 'legado_http_tts_page.dart';
import 'text_replacement_page.dart';
import 'txt_toc_rules_page.dart';
import '../l10n/app_localizations.dart';
import '../services/app_locale_service.dart';
import 'language_settings_page.dart';
import 'theme_page.dart';
import 'reader_preferences_page.dart';
import 'ai_reading/settings/ai_settings_page.dart';

/// Application settings share one category inventory across both layouts.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _search = TextEditingController();

  void _searchChanged(String _) => setState(() {});

  void _clearSearch() {
    _search.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    DramaFeaturePreferences.instance.enabled.addListener(_onDramaChanged);
    if (isWindowsDesktop) DesktopShellState.enterSettings();
  }

  void _onDramaChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    DramaFeaturePreferences.instance.enabled.removeListener(_onDramaChanged);
    if (isWindowsDesktop) DesktopShellState.exitSettings();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 开关读的是 ValueNotifier：先把持久化的值读出来，读到后自动重绘。
    unawaited(BookOpenPreferences.instance.load());
    if (!isMediaDesktop) return _buildContent(context);
    unawaited(BossKeyPreferences.instance.load());
    unawaited(PlaybackHotkeyPreferences.instance.load());
    return ListenableBuilder(
      listenable: Listenable.merge([
        BossKeyPreferences.instance.enabled,
        BossKeyPreferences.instance.shortcut,
        PlaybackHotkeyPreferences.instance.enabled,
        PlaybackHotkeyPreferences.instance.shortcut,
      ]),
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final categories = <SettingsCategory>[
      SettingsCategory(
        icon: SettingsCategoryIcons.appearance,
        title: l10n.settingsAppearanceTitle,
        subtitle: isMediaDesktop
            ? l10n.settingsAppearanceSubtitle
            : '主题模式、语言、平板模式、播放页布局',
        // 用 builder 而不是固定 items：切到深色 / 切回浅色后，分类页重建
        // 时会重新判定，OLED 行不必退出重进就能出现或消失。
        // 播放页布局只在手机端有效（Windows/Linux 由桌面播放器承担）。
        itemsBuilder: (context) => [
          _themeModeItem(),
          SettingsItem(
            icon: CupertinoIcons.globe,
            title: l10n.settingsLanguageTitle,
            subtitle: l10n.settingsLanguageSubtitle,
            trailingBuilder: (_) => ValueListenableBuilder<AppLocalePreference>(
              valueListenable: AppLocaleService.instance.preference,
              builder: (ctx, pref, _) {
                final loc = AppLocalizations.of(ctx);
                final label = switch (pref) {
                  AppLocalePreference.zhCN => loc.languageSimplifiedChinese,
                  AppLocalePreference.zhTW => loc.languageTraditionalChinese,
                  AppLocalePreference.enUS => loc.languageEnglish,
                  AppLocalePreference.system => loc.languageFollowSystem,
                };
                return Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                );
              },
            ),
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LanguageSettingsPage()),
            ),
          ),
          SettingsItem(
            icon: CupertinoIcons.paintbrush,
            title: '主题风格',
            subtitle: '内置主题、自定义配色与主题库',
            trailingBuilder: (_) => ListenableBuilder(
              listenable: AppThemeStyleStore.instance,
              builder: (_, _) => Text(
                AppThemeStyleStore.instance.selectedLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ThemePage()),
            ),
          ),
          _themeTransitionItem(),
          if (!isMediaDesktop) _tabletModeItem(),
          if (isDarkAppearance(
            systemBrightness: MediaQuery.platformBrightnessOf(context),
          ))
            _oledModeItem(),
          if (!isMediaDesktop && DramaFeaturePreferences.visible)
            _playerLayoutItem(),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.reading,
        title: '阅读设置',
        subtitle: '阅读入口、正文替换、AI 阅读优化',
        items: [
          SettingsItem(
            icon: LucideIcons.book_open_check,
            title: '小说阅读器',
            subtitle: '阅读背景、翻页、字体与版面',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ReaderPreferencesPage()),
            ),
          ),
          _shelfDirectReaderItem(),
          _discoverDirectReaderItem(),
          SettingsItem(
            icon: CupertinoIcons.textformat,
            title: '正文替换',
            subtitle: '自定义普通文本或正则替换规则',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const TextReplacementPage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.list_tree,
            title: '本地 TXT 目录规则',
            subtitle: '分章正则表达式、自定义规则与 Legado 导入导出',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const TxtTocRulesPage()),
            ),
          ),
          SettingsItem(
            icon: LucideIcons.sparkles,
            title: 'AI 阅读优化',
            subtitle: '校对、反馈保护、预校对与预算',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AiSettingsPage()),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.listening,
        title: '听书设置',
        subtitle: supportsSystemTts ? '默认音色、默认倍速、后台播放与系统朗读' : '默认音色、默认倍速与后台播放',
        items: [
          _defaultVoiceItem(),
          _defaultRateItem(),
          _backgroundAudioItem(),
          if (!isMediaDesktop) _audioRateEngineItem(),
          if (supportsSystemTts)
            SettingsItem(
              icon: CupertinoIcons.mic,
              title: '系统朗读',
              subtitle: '选择 TTS 引擎与语速，支持本地书',
              onTap: (context, _) => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const SystemTtsSettingsPage(),
                ),
              ),
            ),
          SettingsItem(
            icon: CupertinoIcons.globe,
            title: 'Legado HTTP 朗读',
            subtitle: '导入与配置 Legado JSON 在线朗读规则',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LegadoHttpTtsPage()),
            ),
          ),
        ],
      ),
      if (!isLinuxDesktop && DramaFeaturePreferences.visible)
        SettingsCategory(
          icon: SettingsCategoryIcons.drama,
          title: '短剧设置',
          subtitle: '播放',
          items: [
            _muteWhenColdStartItem(),
            if (!isMediaDesktop) _videoDecoderItem(),
          ],
        ),
      SettingsCategory(
        icon: CupertinoIcons.slider_horizontal_3,
        title: '功能设置',
        subtitle: '启动页、应用保护、振动与桌面快捷键',
        group: SettingsCategoryGroup.experience,
        items: [
          SettingsItem(
            icon: CupertinoIcons.eye_slash,
            title: '截图与录屏保护',
            subtitle: isAndroidPlatform
                ? 'Android 系统级阻止截图与录屏捕获'
                : '当前平台不支持系统级截图或录屏拦截',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const ScreenCaptureSettingsPage(),
              ),
            ),
          ),
          _startupDefaultPageItem(),
          _autoOpenLastReadItem(),
          SettingsItem(
            icon: CupertinoIcons.lock,
            title: '应用锁',
            subtitle: '返回应用前验证数字密码',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AppLockSettingsPage()),
            ),
          ),
          if (!isAndroidPlatform) _dramaFeatureItem(),
          if (HapticPreferences.supported) _hapticsItem(),
          if (isMediaDesktop)
            SettingsItem(
              icon: SettingsCategoryIcons.bossKey,
              title: '老板键',
              subtitle: '全局快捷键隐藏窗口与播放行为',
              trailingBuilder: (_) => ListenableBuilder(
                listenable: Listenable.merge([
                  BossKeyPreferences.instance.enabled,
                  BossKeyPreferences.instance.shortcut,
                ]),
                builder: (context, _) => Text(
                  BossKeyPreferences.instance.enabled.value
                      ? BossKeyPreferences.instance.shortcut.value.formatLabel()
                      : '已关闭',
                ),
              ),
              onTap: (context, _) => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const BossKeySettingsPage()),
              ),
            ),
          if (isMediaDesktop)
            SettingsItem(
              icon: CupertinoIcons.playpause,
              title: '全局播放快捷键',
              subtitle: '在其他应用中切换听书或视频的播放与暂停',
              trailingBuilder: (_) => ListenableBuilder(
                listenable: Listenable.merge([
                  PlaybackHotkeyPreferences.instance.enabled,
                  PlaybackHotkeyPreferences.instance.shortcut,
                ]),
                builder: (context, _) => Text(
                  PlaybackHotkeyPreferences.instance.enabled.value
                      ? PlaybackHotkeyPreferences.instance.shortcut.value
                            .formatLabel()
                      : '已关闭',
                ),
              ),
              onTap: (context, _) => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const PlaybackHotkeySettingsPage(),
                ),
              ),
            ),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.data,
        title: '数据管理',
        subtitle: '备份与恢复、缓存与历史',
        group: SettingsCategoryGroup.dataAndNetwork,
        itemsBuilder: (context) => [
          SettingsItem(
            icon: CupertinoIcons.folder,
            title: '备份与导入',
            subtitle: '本机备份、恢复与番茄书架导入',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LibraryBackupPage()),
            ),
          ),
          SettingsItem(
            icon: CupertinoIcons.tray_arrow_down,
            title: '离线缓存',
            subtitle: '查看缓存并清理占用',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const CachedLibraryPage()),
            ),
          ),
          _clearHistItem(),
        ],
      ),
      SettingsCategory(
        icon: Icons.sync,
        title: '同步设置',
        subtitle: '多端同步',
        group: SettingsCategoryGroup.dataAndNetwork,
        items: [
          SettingsItem(
            icon: Icons.sync,
            title: '多端同步',
            subtitle: '仅同步番茄收藏、阅读播放记录和已看剧集',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const MultiDeviceSyncPage()),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.service,
        title: '网络设置',
        subtitle: '代理与本地接口服务',
        group: SettingsCategoryGroup.dataAndNetwork,
        items: [
          if (isWindowsDesktop || isLinuxDesktop)
            SettingsItem(
              icon: CupertinoIcons.arrow_right_arrow_left,
              title: '代理设置',
              subtitle: '核心网络代理、代理地址与连接配置',
              onTap: (context, _) => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ProxySettingsPage()),
              ),
            ),
          SettingsItem(
            icon: SettingsCategoryIcons.service,
            title: '接口服务',
            subtitle: '本地接口地址与可用端点',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ApiServicePage()),
            ),
          ),
          SettingsItem(
            icon: CupertinoIcons.wifi,
            title: '局域网传书',
            subtitle: '临时 Web 书架与 TXT / EPUB 导入',
            onTap: (context, _) => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LanWebTransferPage()),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: CupertinoIcons.square_stack_3d_up,
        title: '核心库',
        subtitle: isIOSPlatform ? '查看内置核心，iOS 不支持导入' : '查看、导入或恢复本机核心库',
        group: SettingsCategoryGroup.system,
        pageBuilder: (_) => const CoreLibraryPage(),
        items: const [],
      ),
      SettingsCategory(
        icon: CupertinoIcons.cube_box,
        title: '书源插件',
        subtitle: '导入、启用或卸载本地 ZIP 书源插件',
        group: SettingsCategoryGroup.system,
        pageBuilder: (_) => const PluginManagerPage(),
        items: const [],
      ),
      SettingsCategory(
        icon: CupertinoIcons.doc_text_search,
        title: 'Legado 书源',
        subtitle: '导入社区 Legado JSON 书源、管理分组与批量校验',
        group: SettingsCategoryGroup.system,
        pageBuilder: (_) => const LegadoSourceManagerPage(),
        items: const [],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.about,
        title: '关于',
        subtitle: '版本与应用信息',
        group: SettingsCategoryGroup.system,
        pageBuilder: (_) => const AboutPage(),
        items: const [],
      ),
    ];

    final Widget body;
    if (isWindowsDesktop) {
      body = Scaffold(
        backgroundColor: HomePalette.of(context).canvas,
        body: ThemeBackdrop(
          child: DesktopSettingsBody(
            categories: categories,
            search: _search,
            onSearchChanged: _searchChanged,
          ),
        ),
      );
    } else {
      body = SettingsPresentation(
        child: SettingsScaffold(
          title: '应用设置',
          showBack: Navigator.of(context).canPop(),
          body: SettingsHomeList(
            categories: categories,
            search: _search,
            onSearchChanged: _searchChanged,
            onOpen: (category, itemTitle) =>
                _openCategory(context, category, itemTitle),
          ),
        ),
      );
    }
    return PopScope(
      canPop: _search.text.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _clearSearch();
      },
      child: body,
    );
  }

  Future<void> _openCategory(
    BuildContext context,
    SettingsCategory category,
    String? itemTitle,
  ) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder:
            category.pageBuilder ??
            (_) => SettingsCategoryPage(
              title: category.title,
              items: category.items,
              itemsBuilder: category.itemsBuilder,
              highlightedTitle: itemTitle,
            ),
      ),
    );
    if (mounted && _search.text.isNotEmpty) _clearSearch();
  }

  // ── 外观 ──────────────────────────────────────────────────────────────

  /// 主题模式（参考 legado 的 themeMode）：跟随系统 / 浅色 / 深色 / 墨水屏
  /// 四选一，墨水屏既然也是一种外观就并进这个入口，不再单列一个开关。
  SettingsItem _themeModeItem() => SettingsItem(
    icon: CupertinoIcons.moon_stars,
    title: '主题模式',
    rowBuilder: (context) => ListenableBuilder(
      listenable: Listenable.merge([themeModeNotifier, einkModeNotifier]),
      builder: (context, _) => GlassSettingMenu<_AppearanceChoice>(
        icon: CupertinoIcons.moon_stars,
        label: '主题模式',
        value: _appearance,
        options: {
          for (final choice in _AppearanceChoice.values) choice: choice.label,
        },
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: (choice) => _setAppearance(context, choice),
      ),
    ),
  );

  /// 当前外观：墨水屏优先级最高（深色反白在墨水屏上残影最重），
  /// 没有开墨水屏时再按深色模式取值。
  _AppearanceChoice get _appearance {
    if (einkModeNotifier.value) return _AppearanceChoice.eink;
    switch (themeModeNotifier.value) {
      case ThemeMode.light:
        return _AppearanceChoice.light;
      case ThemeMode.dark:
        return _AppearanceChoice.dark;
      case ThemeMode.system:
        return _AppearanceChoice.system;
    }
  }

  /// 主题模式落盘：浅色 / 深色 / 跟随系统写 theme_mode，墨水屏另存
  /// eink_mode。选墨水屏时保留原先的浅色 / 深色值，退出墨水屏能回到它。
  Future<void> _setAppearance(
    BuildContext context,
    _AppearanceChoice choice,
  ) async {
    LiquidThemeReveal.setOrigin(context);
    final eink = choice == _AppearanceChoice.eink;
    final mode = switch (choice) {
      _AppearanceChoice.system => ThemeMode.system,
      _AppearanceChoice.light => ThemeMode.light,
      _AppearanceChoice.dark => ThemeMode.dark,
      _AppearanceChoice.eink => themeModeNotifier.value,
    };
    try {
      await setAppAppearance(mode: mode, eink: eink);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('外观已更新，但未能保存')));
      }
    }
  }

  SettingsItem _themeTransitionItem() => SettingsItem(
    icon: Icons.water_drop_outlined,
    title: '主题切换动画',
    subtitle: einkModeNotifier.value ? '墨水屏模式下自动禁用' : '深浅色切换时以液体上涨揭示新主题',
    rowBuilder: (context) => ListenableBuilder(
      listenable: Listenable.merge([
        themeTransitionEnabledNotifier,
        einkModeNotifier,
      ]),
      builder: (context, _) {
        final eink = einkModeNotifier.value;
        return SettingsToggleRow(
          icon: Icons.water_drop_outlined,
          title: '主题切换动画',
          description: eink ? '墨水屏模式下自动禁用' : '深浅色切换时以液体上涨揭示新主题',
          value: !eink && themeTransitionEnabledNotifier.value,
          onChanged: eink
              ? null
              : (value) async {
                  themeTransitionEnabledNotifier.value = value;
                  try {
                    final sp = await SharedPreferences.getInstance();
                    if (!await sp.setBool(themeTransitionEnabledKey, value)) {
                      throw StateError('Theme animation preference not saved');
                    }
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('动画设置已更新，但未能保存')),
                      );
                    }
                  }
                },
        );
      },
    ),
  );

  SettingsItem _tabletModeItem() => SettingsItem(
    icon: Icons.tablet_mac_outlined,
    title: '平板模式',
    subtitle: '宽屏使用侧边导航和宽屏布局，窄窗口自动恢复紧凑布局',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: TabletPreferences.instance.enabled,
      builder: (context, enabled, _) => SettingsToggleRow(
        icon: Icons.tablet_mac_outlined,
        title: '平板模式',
        description: '宽屏使用侧边导航和宽屏布局，窄窗口自动恢复紧凑布局',
        optimistic: false,
        value: enabled,
        onChanged: (value) async {
          try {
            await TabletPreferences.instance.setEnabled(value);
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('平板模式保存失败，请重试')));
            }
          }
        },
      ),
    ),
  );

  SettingsItem _dramaFeatureItem() => SettingsItem(
    icon: LucideIcons.clapperboard,
    title: '短剧功能',
    subtitle: '关闭后隐藏短剧和漫剧入口',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: DramaFeaturePreferences.instance.enabled,
      builder: (context, enabled, _) => SettingsToggleRow(
        icon: LucideIcons.clapperboard,
        title: '短剧功能',
        description: '关闭后隐藏短剧和漫剧入口',
        optimistic: false,
        value: enabled,
        onChanged: (value) async {
          try {
            await DramaFeaturePreferences.instance.setEnabled(value);
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('短剧设置保存失败，请重试')));
            }
          }
        },
      ),
    ),
  );

  SettingsItem _defaultVoiceItem() => SettingsItem(
    icon: CupertinoIcons.headphones,
    title: '默认音色',
    rowBuilder: (context) => ValueListenableBuilder<DefaultListeningVoice>(
      valueListenable: AudioPreferences.instance.defaultVoice,
      builder: (context, value, _) => GlassSettingMenu<DefaultListeningVoice>(
        icon: CupertinoIcons.headphones,
        label: '默认音色',
        value: value,
        options: {
          for (final voice in DefaultListeningVoice.values) voice: voice.label,
        },
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: (voice) async {
          try {
            await AudioPreferences.instance.setDefaultVoice(voice);
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('默认音色保存失败，请重试')));
            }
          }
        },
      ),
    ),
  );

  SettingsItem _defaultRateItem() => SettingsItem(
    icon: CupertinoIcons.speedometer,
    title: '默认倍速',
    rowBuilder: (context) => ValueListenableBuilder<double>(
      valueListenable: AudioPreferences.instance.defaultRate,
      builder: (context, value, _) => GlassSettingMenu<double>(
        icon: CupertinoIcons.speedometer,
        label: '默认倍速',
        value: value,
        options: {
          for (final rate in AudioPreferences.playbackRates) rate: '${rate}x',
        },
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: (rate) async {
          try {
            await AudioPreferences.instance.setDefaultRate(rate);
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('默认倍速保存失败，请重试')));
            }
          }
        },
      ),
    ),
  );

  SettingsItem _hapticsItem() => SettingsItem(
    icon: CupertinoIcons.waveform,
    title: '振动反馈',
    subtitle: '控制按钮、书架与播放手势的振动，不影响系统键盘',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: HapticPreferences.instance,
      builder: (context, value, _) => SettingsToggleRow(
        key: const ValueKey('settings-haptics'),
        icon: CupertinoIcons.waveform,
        title: '振动反馈',
        description: '控制按钮、书架与播放手势的振动，不影响系统键盘',
        value: value,
        onChanged: (enabled) async {
          final saved = await HapticPreferences.instance.setEnabled(enabled);
          if (!saved && context.mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('未能完整应用或保存振动设置，请重试')));
          }
        },
      ),
    ),
  );

  /// OLED 纯黑：画布纯黑省电，卡片 / 弹层保持近黑，靠描边撑住层次。
  /// 只在深色外观下显示（浅色 / 墨水屏没有可省的黑）。
  SettingsItem _oledModeItem() => SettingsItem(
    icon: CupertinoIcons.device_phone_portrait,
    title: 'OLED 纯黑',
    subtitle: '大面积纯黑省电，仅在深色外观下生效',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: oledModeNotifier,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.device_phone_portrait,
        title: 'OLED 纯黑',
        description: '大面积纯黑省电，仅在深色外观下生效',
        value: value,
        onChanged: (v) => _setOledMode(context, v),
      ),
    ),
  );

  Future<void> _setOledMode(BuildContext context, bool value) async {
    oledModeNotifier.value = value;
    try {
      final sp = await SharedPreferences.getInstance();
      if (!await sp.setBool(oledModeKey, value)) {
        throw StateError('OLED preference was not saved');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('OLED 纯黑已更新，但未能保存')));
      }
    }
  }

  /// 播放页布局：沉浸式 / 横屏片源自动分屏 / 始终分屏。
  ///
  /// 只影响短剧播放页，Windows 隐藏（桌面已有 304dp 停靠选集面板）。
  SettingsItem _playerLayoutItem() => SettingsItem(
    icon: CupertinoIcons.rectangle_split_3x1,
    title: '播放页布局',
    rowBuilder: (context) => ValueListenableBuilder<PlayerLayoutMode>(
      valueListenable: PlayerLayoutPreferences.mode,
      builder: (context, value, _) => GlassSettingMenu<PlayerLayoutMode>(
        icon: CupertinoIcons.rectangle_split_3x1,
        label: '播放页布局',
        value: value,
        // 行内保留短标签（「自动分屏」），弹层里仍是完整说明性标签。
        valueLabel: value.shortLabel,
        options: {for (final mode in PlayerLayoutMode.values) mode: mode.label},
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: (mode) => _setPlayerLayout(context, mode),
      ),
    ),
  );

  Future<void> _setPlayerLayout(
    BuildContext context,
    PlayerLayoutMode value,
  ) async {
    final previous = PlayerLayoutPreferences.mode.value;
    if (previous == value && PlayerLayoutPreferences.hasSavedMode.value) return;
    PlayerLayoutPreferences.mode.value = value;
    try {
      if (!await PlayerLayoutPreferences.save(value)) {
        throw StateError('Player layout preference was not saved');
      }
    } catch (_) {
      // 落盘失败就退回原选择，避免界面显示与实际不一致。
      PlayerLayoutPreferences.mode.value = previous;
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能保存播放页布局，已恢复原设置')));
      }
    }
  }

  // ── 启动与功能 ────────────────────────────────────────────────────────

  SettingsItem _startupDefaultPageItem() => SettingsItem(
    icon: CupertinoIcons.home,
    title: '启动默认页',
    subtitle: '选择应用启动时默认进入的页面',
    rowBuilder: (context) => ListenableBuilder(
      listenable: Listenable.merge([
        StartupPreferences.instance.defaultPage,
        DramaFeaturePreferences.instance.enabled,
      ]),
      builder: (context, _) {
        final showDrama = DramaFeaturePreferences.instance.enabled.value;
        final effective = StartupPreferences.instance.resolveDefaultPage(
          dramaEnabled: showDrama,
        );
        return GlassSettingMenu<StartupPage>(
          key: const ValueKey('settings-startup-default-page'),
          icon: CupertinoIcons.home,
          label: '启动默认页',
          value: effective,
          options: {
            StartupPage.home: StartupPage.home.label,
            StartupPage.shelf: StartupPage.shelf.label,
            if (showDrama) StartupPage.drama: StartupPage.drama.label,
          },
          reduceMotion: MediaQuery.disableAnimationsOf(context),
          onChanged: (page) => _setStartupDefaultPage(context, page),
        );
      },
    ),
  );

  Future<void> _setStartupDefaultPage(
    BuildContext context,
    StartupPage page,
  ) async {
    try {
      await StartupPreferences.instance.setDefaultPage(page);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能保存启动默认页设置，请重试')));
      }
    }
  }

  SettingsItem _autoOpenLastReadItem() => SettingsItem(
    icon: CupertinoIcons.book_circle,
    title: '启动时自动打开上次阅读',
    subtitle: '冷启动后自动继续阅读上次打开的书籍',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: StartupPreferences.instance.autoOpenLastRead,
      builder: (context, value, _) => SettingsToggleRow(
        key: const ValueKey('settings-auto-open-last-read'),
        icon: CupertinoIcons.book_circle,
        title: '启动时自动打开上次阅读',
        description: '冷启动后自动继续阅读上次打开的书籍',
        value: value,
        onChanged: (enabled) => _setAutoOpenLastRead(context, enabled),
      ),
    ),
  );

  Future<void> _setAutoOpenLastRead(BuildContext context, bool enabled) async {
    try {
      await StartupPreferences.instance.setAutoOpenLastRead(enabled);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能保存自动打开上次阅读设置，请重试')));
      }
    }
  }

  // ── 阅读 ──────────────────────────────────────────────────────────────

  /// 默认关＝现有行为（先进详情页）。听书/短剧与加载失败时仍停留在详情页。
  ///
  /// 书架的「我的书」和发现入口分成两条（issue #103）：书架里的书点开多半是
  /// 接着读，首页/搜索里的书往往还要先看简介，一条全局开关会让两边互相干扰。
  SettingsItem _shelfDirectReaderItem() => SettingsItem(
    icon: CupertinoIcons.book,
    title: '书架点书直接进入阅读',
    subtitle: '在书架、阅读历史里点书时跳过详情页，接着上次进度读',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: BookOpenPreferences.instance.shelfDirectReader,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.book,
        title: '书架点书直接进入阅读',
        description: '在书架、阅读历史里点书时跳过详情页，接着上次进度读',
        value: value,
        onChanged: (v) => BookOpenPreferences.instance.setShelfDirectReader(v),
      ),
    ),
  );

  SettingsItem _discoverDirectReaderItem() => SettingsItem(
    icon: CupertinoIcons.search,
    title: '首页与搜索点书直接进入阅读',
    subtitle: '在首页、搜索、榜单、作者页等入口点书时跳过详情页',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: BookOpenPreferences.instance.discoverDirectReader,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.search,
        title: '首页与搜索点书直接进入阅读',
        description: '在首页、搜索、榜单、作者页等入口点书时跳过详情页',
        value: value,
        onChanged: (v) =>
            BookOpenPreferences.instance.setDiscoverDirectReader(v),
      ),
    ),
  );

  // ── 听书 ──────────────────────────────────────────────────────────────

  SettingsItem _backgroundAudioItem() => SettingsItem(
    icon: CupertinoIcons.headphones,
    title: '后台听书与保活',
    subtitle: '切到后台或锁屏时继续播放，并在通知栏常驻控制卡片',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: AudioPreferences.instance.backgroundPlayback,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.headphones,
        title: '后台听书与保活',
        description: '切到后台或锁屏时继续播放，并在通知栏常驻控制卡片',
        value: value,
        onChanged: (v) => AudioPreferences.instance.setBackgroundPlayback(v),
      ),
    ),
  );

  /// 听书倍速的变速实现（issue #129）：默认交给系统混音器，高倍速下明显
  /// 没那么「电音」；内建 Sonic 作为厂商实现异常时的回退档。
  ///
  /// 与「视频解码器」同理：audio sink 在 build 时定型，新建播放器才生效。
  SettingsItem _audioRateEngineItem() => SettingsItem(
    icon: CupertinoIcons.speedometer,
    title: '听书变速引擎',
    rowBuilder: (context) => ValueListenableBuilder<AudioRateEngine>(
      valueListenable: AudioPreferences.instance.rateEngine,
      builder: (context, value, _) => GlassSettingMenu<AudioRateEngine>(
        icon: CupertinoIcons.speedometer,
        label: '听书变速引擎',
        value: value,
        options: {
          for (final engine in AudioRateEngine.values) engine: engine.label,
        },
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: AudioPreferences.instance.setRateEngine,
      ),
    ),
  );

  // ── 短剧 ──────────────────────────────────────────────────────────────

  /// 官方设置项「开启应用时默认静音」（`GlobalMuteConfig` 标题，持久层
  /// `open_mute_when_cold_start`，默认 false＝有声起播）。
  SettingsItem _muteWhenColdStartItem() => SettingsItem(
    icon: CupertinoIcons.volume_off,
    title: '开启应用时默认静音',
    subtitle: '进入短剧时静音播放，可在播放页取消',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: DramaMutePreferences.instance.muteWhenColdStart,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.volume_off,
        title: '开启应用时默认静音',
        description: '进入短剧时静音播放，可在播放页取消',
        value: value,
        onChanged: DramaMutePreferences.instance.set,
      ),
    ),
  );

  /// 视频解码器（issue #92）：硬解异常的机型可以手动切软解。
  ///
  /// 只有**新起的播放器**会采用新设置——ExoPlayer 的 renderer 在 build 时
  /// 定型，所以行内说明写明需重新进入播放页。
  SettingsItem _videoDecoderItem() => SettingsItem(
    icon: CupertinoIcons.videocam,
    title: '视频解码器',
    rowBuilder: (context) => const _VideoDecoderMenu(),
  );

  // ── 数据 ──────────────────────────────────────────────────────────────

  SettingsItem _clearHistItem() => SettingsItem(
    icon: CupertinoIcons.trash,
    title: '清空历史',
    subtitle: '删除全部阅读/播放历史与累计时长',
    onTap: (context, setState) => _confirmClear(
      context,
      '清空历史',
      '确定清空全部阅读/播放历史与累计时长吗？',
      LibraryStore.instance.clearReadingData,
    ),
  );

  Future<void> _confirmClear(
    BuildContext context,
    String title,
    String message,
    Future<void> Function() action,
  ) async {
    final ok = await showSettingsConfirmDialog(
      context: context,
      title: title,
      message: message,
      confirmLabel: '清空',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    try {
      await action();
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已清空')));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('清空失败，请重试')));
      }
    }
  }
}

/// 视频解码器选择行：先读出持久化值，选择后把行内值同步为新选择。
///
/// Kept stateful so a save that only updates the decoder cache rebuilds the
/// selector; the upstream `StateSetter` refresh pattern is not needed here.
class _VideoDecoderMenu extends StatefulWidget {
  const _VideoDecoderMenu();

  @override
  State<_VideoDecoderMenu> createState() => _VideoDecoderMenuState();
}

class _VideoDecoderMenuState extends State<_VideoDecoderMenu> {
  VideoDecoderPreference _value = DecoderPreferenceCache.current;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await PlayerPreferences.loadVideoDecoder();
      if (mounted) setState(() => _value = value);
    } catch (_) {
      // Keep the in-memory default when disk cannot be read.
    }
  }

  Future<void> _save(BuildContext context, VideoDecoderPreference value) async {
    if (value == _value) return;
    try {
      await DecoderPreferenceCache.set(value);
      if (mounted) setState(() => _value = value);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('解码器设置未能保存')));
      }
    }
  }

  @override
  Widget build(BuildContext context) =>
      GlassSettingMenu<VideoDecoderPreference>(
        icon: CupertinoIcons.videocam,
        label: '视频解码器',
        value: _value,
        options: {
          for (final value in VideoDecoderPreference.values) value: value.label,
        },
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: (value) => _save(context, value),
      );
}

/// 主题模式的可选项：三种深浅色模式 + 墨水屏。墨水屏本不是 ThemeMode，
/// 但用户眼里它就是第四种外观，所以放进同一个选择器（同 legado）。
enum _AppearanceChoice {
  system('跟随系统'),
  light('浅色'),
  dark('深色'),
  eink('墨水屏');

  const _AppearanceChoice(this.label);

  final String label;
}
