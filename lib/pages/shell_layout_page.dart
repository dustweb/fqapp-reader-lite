import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/app_theme.dart';
import '../services/classic_shelf_header_preferences.dart';
import '../services/desktop_platform.dart';
import '../services/drama_feature_preferences.dart';
import '../services/renderer_capabilities.dart';
import '../services/shell_layout.dart';
import '../services/theme_package.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_rank_shelf.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/shell_dock.dart';
import '../widgets/tablet_layout.dart';
import '../widgets/wenku/src/performance_preferences.dart';
import '../widgets/wenku/wenku_glass.dart';

class ShellLayoutPage extends StatefulWidget {
  const ShellLayoutPage({super.key});

  @override
  State<ShellLayoutPage> createState() => _ShellLayoutPageState();
}

class _ShellLayoutPageState extends State<ShellLayoutPage> {
  final _store = ShellLayoutStore.instance;
  final _headers = ClassicShelfHeaderPreferences.instance;
  late ShellLayout _draft = _store.value;
  ClassicShelfHeaderStyle? _header;
  bool _saving = false;
  int _preview = ShellTab.shelf.id;

  @override
  void initState() {
    super.initState();
    _headers.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  void _edit(ShellLayout value) => setState(() => _draft = value);

  // Keep the desktop drama slot in saved layouts, outside Android's editor.
  List<ShellTab> get _editableTabs => [
    for (final tab in _draft.order)
      if (!isAndroidPlatform || tab != ShellTab.drama) tab,
  ];

  void _move(int from, int to) {
    final tabs = _editableTabs;
    final tab = tabs.removeAt(from);
    tabs.insert(to, tab);
    var index = 0;
    final order = [
      for (final original in _draft.order)
        if (isAndroidPlatform && original == ShellTab.drama)
          original
        else
          tabs[index++],
    ];
    _edit(_draft.copyWith(order: order));
  }

  Future<void> _apply() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _headers.saveLayout(_draft, header: _header);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能保存布局，已保留本次编辑，请重试')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _title(String title, VoidCallback reset) => Row(
    children: [
      Expanded(child: SettingsSectionHeader(title: title)),
      TextButton(onPressed: reset, child: const Text('恢复默认')),
    ],
  );

  Widget _toggle(
    String title,
    bool value,
    ValueChanged<bool> update, {
    String? note,
    bool enabled = true,
  }) => SettingsRow(
    title: title,
    subtitle: note,
    enabled: enabled,
    showChevron: false,
    onTap: enabled ? () => update(!value) : null,
    trailing: SettingsSwitch(
      value: value,
      semanticLabel: title,
      onChanged: enabled ? update : null,
    ),
  );

  Widget _tabRow(int i, bool drama, HomePalette palette) {
    final tab = _editableTabs[i];
    final blocked = tab == ShellTab.drama && !drama;
    final hidden = _draft.hidden.contains(tab);
    final icons = [
      LucideIcons.house,
      LucideIcons.clapperboard,
      LucideIcons.library_big,
      LucideIcons.circle_user_round,
    ];
    return Material(
      key: ValueKey('layout-row-${tab.name}'),
      color: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: Row(
          children: [
            ReorderableDragStartListener(
              index: i,
              child: SizedBox(
                width: 38,
                height: 48,
                child: Icon(
                  Icons.drag_handle_rounded,
                  size: 21,
                  color: palette.muted,
                ),
              ),
            ),
            Icon(
              icons[tab.id],
              size: 19,
              color: hidden || blocked ? palette.muted : palette.ink,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                tab.label,
                style: TextStyle(
                  color: hidden || blocked ? palette.muted : palette.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (!tab.optional || blocked)
              Tooltip(
                message: blocked
                    ? DramaFeaturePreferences.hiddenReason
                    : '保留此入口方便返回',
                child: SizedBox(
                  width: 48,
                  child: Icon(
                    blocked
                        ? Icons.visibility_off_outlined
                        : Icons.lock_outline_rounded,
                    size: 18,
                    color: palette.muted,
                  ),
                ),
              )
            else
              IconButton(
                key: ValueKey('layout-visibility-${tab.name}'),
                tooltip: '${hidden ? "显示" : "隐藏"}${tab.label}',
                onPressed: () {
                  final next = {..._draft.hidden};
                  if (hidden) {
                    next.remove(tab);
                  } else {
                    next.add(tab);
                  }
                  _edit(_draft.copyWith(hidden: next));
                },
                icon: Icon(
                  hidden
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 21,
                  color: hidden ? palette.muted : palette.accentText,
                ),
              ),
            PopupMenuButton<int>(
              key: ValueKey('layout-move-${tab.name}'),
              tooltip: '移动${tab.label}',
              icon: Icon(Icons.more_horiz_rounded, color: palette.muted),
              onSelected: (target) => _move(i, target),
              itemBuilder: (_) => [
                if (i > 0) PopupMenuItem(value: i - 1, child: const Text('上移')),
                if (i < _editableTabs.length - 1)
                  PopupMenuItem(value: i + 1, child: const Text('下移')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _slider(
    String label,
    String text,
    double value,
    double min,
    double max,
    int steps,
    ValueChanged<double> update,
  ) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
    child: Column(
      children: [
        Row(
          children: [
            Expanded(child: Text(label)),
            Text(
              text,
              style: TextStyle(color: HomePalette.of(context).accentText),
            ),
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          divisions: steps,
          label: text,
          onChanged: update,
        ),
      ],
    ),
  );

  Widget _body(bool drama) {
    final palette = HomePalette.of(context);
    final ids = _draft.visibleIds(drama);
    final preview = ids.contains(_preview) ? _preview : ShellTab.shelf.id;
    final rail = isWindowsDesktop || TabletLayout.activeOf(context);
    final package = Theme.of(context).extension<ThemePresentation>()?.dock;
    final floating =
        _draft.floating ??
        package?.floating ??
        !(palette.isMinimal || palette.isExpressive);
    final opacity =
        _draft.opacity ??
        package?.opacity ??
        (palette.isArchive && floating
            ? GlassAppearance.of(context).opacity
            : palette.isMinimal || palette.isExpressive
            ? 1.0
            : palette.dark
            ? .72
            : .82);
    final inset = _draft.bottomInset ?? package?.bottomInset ?? 0;
    final opaque =
        !PerformanceScope.of(context).blur ||
        palette.eink ||
        MediaQuery.highContrastOf(context) ||
        oledActive() ||
        usesSoftwareGpuRendering;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(
                    HomePalette.panelRadiusOf(context),
                  ),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color.alphaBlend(
                        palette.accentFill.withValues(alpha: .15),
                        palette.surface,
                      ),
                      palette.soft,
                    ],
                  ),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              rail ? '导航预览' : '底栏预览',
                              style: TextStyle(
                                color: palette.ink,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            '轻点切换',
                            style: TextStyle(
                              color: palette.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    MediaQuery.removePadding(
                      context: context,
                      removeLeft: true,
                      removeRight: true,
                      removeBottom: true,
                      child: rail
                          ? SizedBox(
                              height: 220,
                              child: TabletNavigation(
                                layout: _draft,
                                selected: preview,
                                onSelected: (id) =>
                                    setState(() => _preview = id),
                                showDrama: drama,
                              ),
                            )
                          : ShellDock(
                              layout: _draft,
                              selectedIndex: preview,
                              onSelected: (id) => setState(() => _preview = id),
                              overVideo: false,
                              staticMaterial: shellDockStaticMaterial(
                                overVideo: false,
                              ),
                              showDrama: drama,
                            ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              _title(
                '导航顺序',
                () =>
                    _edit(_draft.copyWith(order: ShellTab.values, hidden: {})),
              ),
              SettingsGroupCard(
                children: [
                  ReorderableListView.builder(
                    shrinkWrap: true,
                    primary: false,
                    padding: EdgeInsets.zero,
                    physics: const NeverScrollableScrollPhysics(),
                    buildDefaultDragHandles: false,
                    itemCount: _editableTabs.length,
                    onReorderItem: _move,
                    itemBuilder: (_, i) => _tabRow(i, drama, palette),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 8, 6, 10),
                child: Text(
                  !isAndroidPlatform && !drama
                      ? DramaFeaturePreferences.hiddenReason
                      : '拖动左侧调整顺序。书架和我的始终保留。',
                  style: TextStyle(color: palette.muted, fontSize: 13),
                ),
              ),
              if (!rail && !palette.eink) ...[
                _title(
                  '底栏样式',
                  () => _edit(_draft.copyWith(resetDock: true, autoHide: true)),
                ),
                SettingsGroupCard(
                  children: [
                    _toggle(
                      '悬浮底栏',
                      floating,
                      (v) => _edit(_draft.copyWith(floating: v)),
                      note: _draft.customDock ? '本机自定义' : '跟随主题',
                    ),
                    if (!isMediaDesktop)
                      _toggle(
                        '滚动时自动隐藏',
                        _draft.autoHide,
                        (v) => _edit(_draft.copyWith(autoHide: v)),
                      ),
                    if (!opaque)
                      _slider(
                        '底色不透明度',
                        '${(opacity * 100).round()}%',
                        opacity,
                        .25,
                        1,
                        15,
                        (v) => _edit(_draft.copyWith(opacity: v)),
                      )
                    else
                      const SettingsRow(
                        title: '底色不透明度',
                        subtitle: '当前显示模式使用不透明底色',
                        enabled: false,
                      ),
                    _slider(
                      '底部间距',
                      '${inset.round()} dp',
                      inset,
                      0,
                      40,
                      20,
                      (v) => _edit(_draft.copyWith(bottomInset: v)),
                    ),
                  ],
                ),
              ],
              if (!palette.isArchive) ...[
                _title('书架顶栏', () {
                  _header = ClassicShelfHeaderStyle.minimal;
                  _edit(_draft.copyWith(searchLeft: false));
                }),
                SettingsGroupCard(
                  children: [
                    SettingsRow(
                      title: '顶部样式',
                      trailing: DropdownButtonHideUnderline(
                        child: DropdownButton<ClassicShelfHeaderStyle>(
                          value: _header ?? _headers.value,
                          items: [
                            for (final style in ClassicShelfHeaderStyle.values)
                              DropdownMenuItem(
                                value: style,
                                child: Text(
                                  style.shortLabel,
                                  style: const TextStyle(fontSize: 14),
                                ),
                              ),
                          ],
                          onChanged: (v) => setState(() => _header = v),
                        ),
                      ),
                    ),
                    if (!isWindowsDesktop)
                      _toggle(
                        '书城搜索放在左侧',
                        _draft.searchLeft,
                        (v) => _edit(_draft.copyWith(searchLeft: v)),
                      ),
                  ],
                ),
              ],
              if (ids.contains(0)) ...[
                _title(
                  '首页',
                  () => _edit(
                    _draft.copyWith(
                      continueReading: true,
                      rankStyle: HomeRankStyle.theme,
                    ),
                  ),
                ),
                SettingsGroupCard(
                  children: [
                    _toggle(
                      '显示继续阅读',
                      _draft.continueReading,
                      (v) => _edit(_draft.copyWith(continueReading: v)),
                      note: '在推荐页显示最近阅读的书',
                    ),
                    SettingsRow(
                      title: '首页排行榜样式',
                      subtitle: _draft.rankStyle != HomeRankStyle.shelf
                          ? null
                          : !PerformanceScope.of(context).shelf3d
                          ? '当前性能设置下使用平面轮播'
                          : HomeRankShelf.degraded
                          ? '检测到书架动画卡顿，本次启动期间使用平面轮播'
                          : null,
                      trailing: DropdownButtonHideUnderline(
                        child: DropdownButton<HomeRankStyle>(
                          key: const Key('layout-rank-style'),
                          value: _draft.rankStyle,
                          items: [
                            for (final style in HomeRankStyle.values)
                              DropdownMenuItem(
                                value: style,
                                child: Text(
                                  style.label,
                                  style: const TextStyle(fontSize: 14),
                                ),
                              ),
                          ],
                          onChanged: (style) =>
                              _edit(_draft.copyWith(rankStyle: style)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SettingsPresentation(
    child: PopScope(
      canPop: !_saving,
      child: SettingsScaffold(
        title: '界面布局',
        actions: [
          TextButton(
            key: const Key('layout-apply'),
            onPressed: _saving ? null : _apply,
            child: Text(_saving ? '保存中' : '应用'),
          ),
        ],
        body: SafeArea(
          top: false,
          child: AbsorbPointer(
            absorbing: _saving,
            child: ValueListenableBuilder<bool>(
              valueListenable: DramaFeaturePreferences.visibility,
              builder: (_, drama, _) => _body(drama),
            ),
          ),
        ),
      ),
    ),
  );
}
