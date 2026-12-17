import 'package:flutter/widgets.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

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

IconData settingsPresentationIcon(String title, IconData fallback) =>
    switch (title) {
      '外观设置' || '主题风格' => LucideIcons.palette,
      '阅读设置' => LucideIcons.book_open,
      '听书设置' => LucideIcons.headphones,
      '短剧设置' => LucideIcons.film,
      '网络设置' || '接口服务' => LucideIcons.wifi,
      '功能设置' => LucideIcons.sliders_horizontal,
      '数据管理' => LucideIcons.folder,
      '同步设置' || '多端同步' => LucideIcons.refresh_cw,
      '核心库' || '当前核心' => LucideIcons.layers,
      '导入核心库' || '正在校验…' => LucideIcons.folder_plus,
      '恢复内置核心' => LucideIcons.rotate_ccw,
      '主题切换动画' => LucideIcons.droplet,
      '平板模式' => LucideIcons.tablet,
      '默认音色' => LucideIcons.headphones,
      '默认倍速' => LucideIcons.gauge,
      '振动反馈' => LucideIcons.vibrate,
      '代理设置' => LucideIcons.arrow_right_left,
      '全局播放快捷键' => LucideIcons.play,
      '启动默认页' => LucideIcons.house,
      '启动时自动打开上次阅读' => LucideIcons.book_open_check,
      '本地 TXT 目录规则' => LucideIcons.list_tree,
      _ => classicSettingsIcon(title, fallback),
    };
