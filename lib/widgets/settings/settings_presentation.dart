import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show Icons, Theme;
import 'package:flutter_lucide/flutter_lucide.dart';

import '../home/home_design.dart';
import 'classic_settings_icons.dart';

/// Opts the mobile settings index and its immediate categories into the flat
/// presentation. Shared rows elsewhere and the Windows panes keep their style.
class SettingsPresentation extends InheritedWidget {
  const SettingsPresentation({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsPresentation>() !=
      null;

  @override
  bool updateShouldNotify(SettingsPresentation oldWidget) => false;
}

/// Keep the seed in the accents and give the settings surfaces a lighter tint.
/// Derive the surfaces from the primary color so nested desktop panes match.
class SettingsSurfaceTheme extends StatelessWidget {
  const SettingsSurfaceTheme({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final theme = Theme.of(context);
    // Keep the desktop Navigator mounted when switching styles.
    if (!p.isExpressive || p.eink || p.custom != null || (p.dark && p.oled)) {
      return Theme(data: theme, child: child);
    }
    final scheme = theme.colorScheme;
    Color tint(int light, int dark, double strength) =>
        Color.lerp(Color(p.dark ? dark : light), scheme.primary, strength)!;
    final canvas = tint(0xfff4f4f7, 0xff17171b, .025);
    return Theme(
      data: theme.copyWith(
        canvasColor: canvas,
        scaffoldBackgroundColor: canvas,
        colorScheme: scheme.copyWith(
          surface: tint(0xfffcfcff, 0xff202025, .025),
          surfaceContainer: canvas,
          surfaceBright: tint(0xffffffff, 0xff29292e, .016),
          surfaceContainerHigh: tint(0xffededf2, 0xff313136, .04),
          surfaceContainerHighest: tint(0xffe6e6ec, 0xff39393f, .045),
          onSurface: tint(0xff1d1d21, 0xfff3f3f7, .025),
          onSurfaceVariant: tint(0xff54545d, 0xffc5c5ce, .045),
          outlineVariant: tint(0xffd6d6dd, 0xff46464c, .045),
        ),
      ),
      child: child,
    );
  }
}

/// Stable identities shared by normal rows, toggle rows and menu builders.
enum SettingsItemId {
  appearance(Icons.brush_rounded),
  themeStyle(Icons.palette_rounded),
  language(Icons.language_rounded),
  layout(Icons.dashboard_rounded),
  cover(Icons.photo_library_rounded),
  reader(Icons.auto_stories_rounded),
  textReplacement(Icons.find_replace_rounded),
  txtRules(Icons.account_tree_rounded),
  aiReading(Icons.auto_awesome_rounded),
  systemSpeech(Icons.mic_rounded),
  legadoSpeech(Icons.public_rounded),
  appLock(Icons.lock_rounded),
  screenProtection(Icons.screenshot_rounded),
  bossKey(Icons.visibility_off_rounded),
  playbackShortcut(Icons.keyboard_rounded),
  sync(Icons.cloud_sync_rounded),
  backup(Icons.backup_rounded),
  cache(Icons.offline_pin_rounded),
  sources(Icons.extension_rounded),
  legadoSources(Icons.travel_explore_rounded),
  core(Icons.layers_rounded),
  backend(Icons.dns_rounded),
  proxy(Icons.swap_horiz_rounded),
  transfer(Icons.router_rounded),
  themeMode(Icons.contrast_rounded),
  unreadCount(Icons.mark_unread_chat_alt_rounded),
  folderStyle(Icons.folder_outlined),
  shelfHeader(Icons.view_agenda_rounded),
  effects(Icons.speed_rounded),
  rendererCompatibility(Icons.display_settings_rounded),
  themeAnimation(Icons.water_drop_rounded),
  tablet(Icons.tablet_mac_rounded),
  drama(Icons.movie_rounded),
  voice(Icons.record_voice_over_rounded),
  playbackRate(Icons.speed_rounded),
  vibration(Icons.vibration_rounded),
  oled(Icons.dark_mode_rounded),
  playerLayout(Icons.view_quilt_rounded),
  startupTab(Icons.home_rounded),
  resumeReading(Icons.history_rounded),
  shelfReading(Icons.menu_book_rounded),
  discoveryReading(Icons.search_rounded),
  backgroundAudio(Icons.headphones_rounded),
  rateEngine(Icons.graphic_eq_rounded),
  dramaPlaybackQuality(Icons.hd_rounded),
  dramaPreload(Icons.fast_forward_rounded),
  dramaPreloadWifiOnly(Icons.wifi_rounded),
  muteOnStart(Icons.volume_off_rounded),
  videoVolumeBoost(Icons.volume_up_rounded),
  videoDecoder(Icons.video_settings_rounded),
  clearHistory(Icons.delete_rounded),
  playbackToggle(Icons.play_circle_rounded),
  playbackKey(Icons.keyboard_rounded),
  playbackReset(Icons.restore_rounded),
  playbackHelp(Icons.info_rounded);

  const SettingsItemId(this.icon);
  final IconData icon;
}

class SettingsItemScope extends InheritedWidget {
  const SettingsItemScope({super.key, required this.id, required super.child});
  final SettingsItemId id;

  @override
  bool updateShouldNotify(SettingsItemScope oldWidget) => id != oldWidget.id;
}

IconData expressiveSettingsIcon(BuildContext context, IconData fallback) =>
    context.dependOnInheritedWidgetOfExactType<SettingsItemScope>()?.id.icon ??
    fallback;

IconData settingsPresentationIcon(String title, IconData fallback) =>
    switch (title) {
      'appearance' || '外观设置' || '外观与显示' || '主题风格' => LucideIcons.palette,
      'reading' || '阅读设置' => LucideIcons.book_open,
      'media' || '听书设置' || '听书与短剧' => LucideIcons.headphones,
      '短剧设置' => LucideIcons.film,
      'general' || '功能设置' || '通用与安全' => LucideIcons.sliders_horizontal,
      'data' || '数据管理' || '数据与同步' => LucideIcons.folder,
      '同步设置' || '多端同步' => LucideIcons.refresh_cw,
      'extensions' || '内容源与扩展' => LucideIcons.blocks,
      '内容源插件' => LucideIcons.package,
      'Legado 书源' => LucideIcons.file_search,
      '核心库' || '当前核心' => LucideIcons.layers,
      'network' || '网络设置' || '网络与服务' || '接口服务' => LucideIcons.wifi,
      '线路与接口' => LucideIcons.server,
      '局域网传书' => LucideIcons.router,
      'about' || '关于' => LucideIcons.info,
      '导入核心库' || '正在校验…' => LucideIcons.folder_plus,
      '恢复内置核心' => LucideIcons.rotate_ccw,
      '主题切换动画' => LucideIcons.droplet,
      '平板模式' => LucideIcons.tablet,
      '书架顶部样式' => LucideIcons.panels_top_left,
      '默认音色' => LucideIcons.headphones,
      '默认倍速' => LucideIcons.gauge,
      '振动反馈' => LucideIcons.vibrate,
      '代理设置' => LucideIcons.arrow_right_left,
      '全局播放快捷键' => LucideIcons.play,
      '启动默认页' => LucideIcons.house,
      '启动时自动打开上次阅读' => LucideIcons.book_open_check,
      '本地 TXT 目录规则' => LucideIcons.list_tree,
      '应用锁' => LucideIcons.lock,
      '截图与录屏保护' => LucideIcons.shield_ban,
      '离线缓存' => LucideIcons.hard_drive_download,
      '短剧功能' => LucideIcons.clapperboard,
      'AI 阅读优化' => LucideIcons.sparkles,
      'Legado HTTP 朗读' => LucideIcons.globe,
      '语言设置' => LucideIcons.globe,
      _ => classicSettingsIcon(title, fallback),
    };
