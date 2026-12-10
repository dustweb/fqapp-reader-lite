// One category inventory and existing controls, with a flat mobile shell.
// Windows retains the archive/classic panels from Wenku8_Flutter ebcd7f1.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart' show Theme, Divider;

import '../services/app_style_tokens.dart';
import '../services/drama_feature_preferences.dart';
import '../services/desktop_platform.dart' show isWindowsDesktop;
import '../widgets/home/home_design.dart';
import '../widgets/settings/classic_settings_icons.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/settings/settings_scroll_anchor.dart';
import '../widgets/settings/settings_presentation.dart';

import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Grouping for mobile settings home cards.
enum SettingsCategoryGroup { experience, dataAndNetwork, system }

/// PiliPlus-style settings category entry (shown on the settings home page).
class SettingsCategory {
  final IconData icon;
  final String title;
  final String subtitle;
  final SettingsCategoryGroup group;
  final List<SettingsItem> items;

  /// 行会随全局偏好增删的分类（如外观的 OLED）用 builder：分类页每次重建
  /// 都重新生成行，否则主题切到深色后 OLED 行要退出重进才能看到。
  final List<SettingsItem> Function(BuildContext context)? itemsBuilder;

  /// When set, tapping the category opens [pageBuilder] directly instead of
  /// the generic category page (e.g. the About entry jumps straight to the
  /// About page).
  final WidgetBuilder? pageBuilder;

  /// Optional current value shown on the trailing side (e.g. the selected
  /// theme). It sits next to the chevron, leaving [subtitle] free for the
  /// description on every presentation.
  final String? value;

  const SettingsCategory({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.group = SettingsCategoryGroup.experience,
    this.items = const [],
    this.itemsBuilder,
    this.pageBuilder,
    this.value,
  });
}

/// One row inside a settings category page.
class SettingsItem {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget Function(BuildContext context)? trailingBuilder;
  final void Function(BuildContext context, StateSetter setState)? onTap;

  /// Full-width custom row (e.g. an upstream `GlassSettingMenu`). When set,
  /// the standard icon/title/trailing fields are ignored.
  final Widget Function(BuildContext context)? rowBuilder;

  const SettingsItem({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.trailingBuilder,
    this.onTap,
    this.rowBuilder,
  });
}

/// Archive address shown under a category title. fqapp category names are its
/// own; the upstream `SYSTEM / ...` vocabulary is kept for the ported chrome.
String settingsCategoryCode(String title) => switch (title) {
  '外观设置' => 'SYSTEM / APPEARANCE',
  '阅读设置' => 'SYSTEM / READING',
  '听书设置' => 'SYSTEM / LISTENING',
  '短剧设置' => 'SYSTEM / DRAMA',
  '网络设置' => 'SYSTEM / NETWORK',
  '功能设置' => 'SYSTEM / FEATURES',
  '核心库' => 'SYSTEM / CORE LIBRARY',
  '数据管理' => 'SYSTEM / STORAGE',
  '同步设置' => 'SYSTEM / SYNC',
  '关于' => 'SYSTEM / ABOUT',
  _ => 'SYSTEM / SETTINGS',
};

/// Category rows retain their callbacks and use the selected presentation.
class SettingsCategoryPage extends StatefulWidget {
  final String title;
  final List<SettingsItem> items;

  /// 固定行 items 之外的可选来源：每次 build 重新生成，响应主题 / 墨水屏等
  /// 全局偏好变化（OLED 行会随深色外观出现或消失）。
  final List<SettingsItem> Function(BuildContext context)? itemsBuilder;

  final String? code;
  final String? highlightedTitle;

  const SettingsCategoryPage({
    super.key,
    required this.title,
    this.items = const [],
    this.itemsBuilder,
    this.code,
    this.highlightedTitle,
  });

  @override
  State<SettingsCategoryPage> createState() => _SettingsCategoryPageState();
}

class _SettingsCategoryPageState extends State<SettingsCategoryPage> {
  final _scroll = ScrollController();
  late final _anchor = SettingsScrollAnchor(_scroll);
  final _listKey = GlobalKey();
  String? _highlighted;
  Animation<double>? _entryAnimation;

  @override
  void initState() {
    super.initState();
    _highlighted = widget.highlightedTitle;
    if (_highlighted != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final animation = ModalRoute.of(context)?.animation;
        if (animation != null && !animation.isCompleted) {
          _entryAnimation = animation;
          animation.addStatusListener(_onEntryAnimation);
        } else {
          _revealItem();
        }
      });
    }
  }

  void _onEntryAnimation(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _entryAnimation?.removeStatusListener(_onEntryAnimation);
    // Wait for the route and the dismissed search keyboard to finish layout.
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealItem());
  }

  void _revealItem() {
    if (!mounted || !_scroll.hasClients) return;
    final target = _anchor
        .keyFor(_highlighted!)
        .currentContext
        ?.findRenderObject();
    if (target is! RenderBox || !target.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(target);
    if (viewport == null) return;
    final inset = !isWindowsDesktop || AppStyleTokens.of(context).isClassic
        ? 12.0
        : archiveChromeInset(context) + 12;
    final position = _scroll.position;
    _scroll.jumpTo(
      (viewport.getOffsetToReveal(target, 0).offset - inset).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  void dispose() {
    _entryAnimation?.removeStatusListener(_onEntryAnimation);
    _anchor.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DramaFeaturePreferences.instance.enabled,
    builder: (context, enabled, _) => _buildPage(context, enabled),
  );

  Widget _buildPage(BuildContext context, bool dramaEnabled) {
    _anchor.track(AppStyleTokens.of(context).style);
    if (!dramaEnabled && widget.title == '短剧设置') {
      return SettingsScaffold(
        title: widget.title,
        showBack: Navigator.of(context).canPop(),
        body: const SizedBox.shrink(),
      );
    }
    final items = widget.itemsBuilder?.call(context) ?? widget.items;
    if (!isWindowsDesktop) {
      final classic = AppStyleTokens.of(context).isClassic;
      final page = SettingsPresentation(
        child: Builder(
          builder: (context) {
            final rows = [for (final item in items) _buildItem(item, context)];
            final safe = MediaQuery.paddingOf(context);
            return SettingsScaffold(
              title: widget.title,
              showBack: Navigator.of(context).canPop(),
              body: ListView(
                key: _listKey,
                controller: _scroll,
                padding: EdgeInsets.fromLTRB(
                  16 + safe.left,
                  12,
                  16 + safe.right,
                  24 + safe.bottom,
                ),
                children: [
                  if (classic)
                    SettingsGroupCard(children: rows)
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var index = 0; index < rows.length; index++) ...[
                          if (index > 0)
                            Divider(
                              height: 0,
                              thickness: 0,
                              indent: 48,
                              color: HomePalette.of(context).line,
                            ),
                          rows[index],
                        ],
                      ],
                    ),
                ],
              ),
            );
          },
        ),
      );
      return classic ? page : WenkuScope(entrance: false, child: page);
    }
    if (AppStyleTokens.of(context).isClassic) {
      return SettingsScaffold(
        title: widget.title,
        showBack: Navigator.of(context).canPop(),
        body: ListView(
          key: _listKey,
          controller: _scroll,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          children: [
            SettingsGroupCard(
              children: [for (final item in items) _buildItem(item, context)],
            ),
          ],
        ),
      );
    }
    return SettingsArchivePage(
      title: widget.title,
      code: widget.code ?? settingsCategoryCode(widget.title),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            key: _listKey,
            controller: _scroll,
            padding: featurePadding(context).add(
              EdgeInsets.only(
                left: MediaQuery.paddingOf(context).left,
                right: MediaQuery.paddingOf(context).right,
              ),
            ),
            children: [
              SettingsPanel(
                children: [for (final item in items) _buildItem(item, context)],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildItem(SettingsItem item, BuildContext context) {
    final row = _buildRow(item, context);
    final highlight = isWindowsDesktop
        ? Theme.of(context).colorScheme.primary
        : HomePalette.of(context).accentText;
    return Container(
      key: _anchor.keyFor(item.title),
      decoration: BoxDecoration(
        color: item.title == _highlighted
            ? highlight.withValues(alpha: .14)
            : null,
        borderRadius: BorderRadius.circular(isWindowsDesktop ? 10 : 8),
        border: item.title == _highlighted
            ? Border.all(color: highlight)
            : null,
      ),
      child: row,
    );
  }

  Widget _buildRow(SettingsItem item, BuildContext context) {
    final rowBuilder = item.rowBuilder;
    if (rowBuilder != null) return rowBuilder(context);
    final trailing = item.trailingBuilder?.call(context) ?? item.trailing;
    if (!isWindowsDesktop || AppStyleTokens.of(context).isClassic) {
      return SettingsRow(
        icon: isWindowsDesktop
            ? classicSettingsIcon(item.title, item.icon)
            : settingsPresentationIcon(item.title, item.icon),
        iconTile: AppStyleTokens.of(context).isClassic,
        title: item.title,
        subtitle: !isWindowsDesktop && item.title == '主题风格'
            ? null
            : item.subtitle,
        trailing: trailing,
        onTap: item.onTap == null
            ? null
            : () {
                if (!isWindowsDesktop &&
                    !AppStyleTokens.of(context).isClassic) {
                  AppHaptics.play(context, HapticCue.action);
                }
                item.onTap!(context, setState);
              },
      );
    }
    return SettingsLinkRow(
      icon: item.icon,
      title: item.title,
      subtitle: item.subtitle,
      trailing: trailing,
      onTap: item.onTap == null ? null : () => item.onTap!(context, setState),
    );
  }
}

/// Upstream settings rows use Cupertino glyphs; the home page maps fqapp
/// category icons here so category entries and their rows share a vocabulary.
abstract final class SettingsCategoryIcons {
  static const appearance = CupertinoIcons.paintbrush;
  static const reading = CupertinoIcons.book;
  static const listening = CupertinoIcons.waveform;
  static const drama = CupertinoIcons.play_rectangle;
  static const bossKey = CupertinoIcons.eye_slash;
  static const data = CupertinoIcons.folder;
  static const service = CupertinoIcons.wifi;
  static const about = CupertinoIcons.info;
}
