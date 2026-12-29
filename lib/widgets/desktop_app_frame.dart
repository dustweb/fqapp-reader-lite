import 'package:flutter/gestures.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_3_expressive/material_3_expressive.dart'
    show
        M3ENavigationRail,
        M3ENavigationRailType,
        M3ENavigationRailSection,
        M3ENavigationRailDestination;
import 'package:material_ui/material_ui.dart';
import 'expressive/expressive_motion.dart';

import '../services/shell_layout.dart';
import '../services/startup_preferences.dart';
import '../pages/settings_page.dart';
import '../services/desktop_platform.dart';
import '../services/drama_feature_preferences.dart';
import 'desktop_shell_scope.dart';
import 'app_motion.dart';
import 'desktop_window_bar.dart';
import 'expressive/expressive_navigation.dart';
import 'home/home_design.dart';

final desktopTab = DesktopTabs();

// Keep mobile tab IDs and the user's saved ordering intact.
List<int> _desktopDestinations(bool showDrama) {
  final ids = [...ShellLayoutStore.instance.value.visibleIds(showDrama)];
  if (isWindowsDesktop) {
    ids.insert(
      ids.indexOf(StartupPage.home.tabIndex) + 1,
      StartupPage.immersive.tabIndex,
    );
  }
  return ids;
}

/// 桌面端主导航用保活的标签页，不会为切换标签创建路由。
class DesktopTabs extends ValueNotifier<int> {
  DesktopTabs() : super(0);

  final _previous = <int>[];

  void reset(int initial) {
    _previous.clear();
    super.value = initial;
  }

  @override
  set value(int next) {
    if (value == next) return;
    // 每个标签只保留最近一次访问，连续后退不会在两页间循环。
    _previous.remove(next);
    _previous.add(value);
    super.value = next;
  }

  void back() {
    final visible = _desktopDestinations(DramaFeaturePreferences.visible);
    while (_previous.isNotEmpty) {
      final tab = _previous.removeLast();
      if (visible.contains(tab)) {
        super.value = tab;
        return;
      }
    }
  }
}

class DesktopAppFrame extends StatefulWidget {
  const DesktopAppFrame({
    super.key,
    required this.child,
    this.windowsChrome = true,
  });
  final Widget child;
  final bool windowsChrome;

  static const _destinations = <({IconData icon, String label})>[
    (icon: LucideIcons.house, label: '首页'),
    (icon: LucideIcons.clapperboard, label: '短剧'),
    (icon: LucideIcons.library_big, label: '书架'),
    (icon: LucideIcons.circle_user_round, label: '我的'),
    (icon: Icons.blur_circular, label: '沉浸首页'),
  ];

  @override
  State<DesktopAppFrame> createState() => _DesktopAppFrameState();
}

class _DesktopAppFrameState extends State<DesktopAppFrame> {
  // Preserve the hosted subtree across fullscreen, mini-window, and
  // clean-screen/reader chrome reparenting so playback and reading state stay
  // mounted in place.
  final _childKey = GlobalKey();
  int? _handledBackPointer;

  Future<void> _onPointerDown(PointerDownEvent event) async {
    if (event.kind != PointerDeviceKind.mouse ||
        event.buttons != kBackMouseButton) {
      return;
    }
    // 正文先收到同一次按下，已回到阅读位置时不能再弹出整个阅读页。
    if (_handledBackPointer == event.pointer) {
      _handledBackPointer = null;
      return;
    }
    final nav = DesktopPlatform.navigatorKey.currentState;
    if (nav == null || await nav.maybePop()) return;
    if (mounted && nav.mounted) desktopTab.back();
  }

  void _select(int index) {
    if (index == 1 && !DramaFeaturePreferences.visible) return;
    DesktopPlatform.navigatorKey.currentState?.popUntil(
      (route) => route.isFirst,
    );
    desktopTab.value = index;
  }

  void _openSettings() {
    if (DesktopShellState.onSettingsPage.value) return;
    DesktopPlatform.navigatorKey.currentState?.push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: _onPointerDown,
    child: widget.windowsChrome
        ? _windowsFrame(context)
        : DesktopShellScope(
            hasFrame: false,
            onMouseBackHandled: (pointer) => _handledBackPointer = pointer,
            child: widget.child,
          ),
  );

  // MaterialApp.builder is above its Navigator. The frame's own tooltips need
  // an overlay here; the page Navigator below cannot host a sibling's tooltip.
  Widget _windowsFrame(BuildContext context) {
    final hostedChild = KeyedSubtree(key: _childKey, child: widget.child);
    return Overlay.wrap(
      child: ListenableBuilder(
        listenable: Listenable.merge([
          DesktopPlatform.fullscreen,
          DesktopPlatform.miniWindowMode,
          DesktopShellState.readerChrome,
          DesktopShellState.playerCleanScreen,
        ]),
        builder: (context, _) {
          final chromeVisible =
              !DesktopPlatform.fullscreen.value &&
              !DesktopPlatform.isMiniWindow;
          final palette = HomePalette.of(context);
          final readerChrome = chromeVisible
              ? DesktopShellState.readerChrome.value
              : null;
          final playerCleanScreen = chromeVisible && readerChrome == null
              ? DesktopShellState.playerCleanScreen.value
              : null;
          final hideNavPane =
              !chromeVisible ||
              readerChrome != null ||
              playerCleanScreen != null;
          final frameCanvas = !chromeVisible
              ? Colors.transparent
              : (readerChrome?.barBackground ??
                    (playerCleanScreen != null
                        ? const Color(0xFF0A0B0E)
                        : palette.canvas));
          final frameLine =
              readerChrome?.border ??
              (playerCleanScreen != null
                  ? const Color(0xFF1F2026)
                  : palette.line);
          final roundedCorner = chromeVisible && !hideNavPane;
          return DesktopShellScope(
            hasFrame: chromeVisible,
            onMouseBackHandled: (pointer) => _handledBackPointer = pointer,
            child: Material(
              type: chromeVisible
                  ? MaterialType.canvas
                  : MaterialType.transparency,
              color: frameCanvas,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final canExpand = constraints.maxWidth >= 1100;
                  return ValueListenableBuilder<bool>(
                    valueListenable: DesktopShellState.sidebarExpanded,
                    builder: (context, userExpanded, _) {
                      final expanded = canExpand && userExpanded;
                      return Column(
                        children: [
                          if (chromeVisible)
                            DesktopWindowBar(
                              canToggleSidebar: !hideNavPane && canExpand,
                              sidebarExpanded: expanded,
                              readerChrome: readerChrome,
                              playerCleanScreen: playerCleanScreen,
                            ),
                          Expanded(
                            child: Row(
                              children: [
                                if (!hideNavPane)
                                  _DesktopNavPane(
                                    key: const Key('desktop-nav-pane'),
                                    expanded: expanded,
                                    palette: palette,
                                    onSelectTab: _select,
                                    onOpenSettings: _openSettings,
                                  ),
                                Expanded(
                                  child: DecoratedBox(
                                    decoration: !chromeVisible
                                        ? const BoxDecoration()
                                        : hideNavPane
                                        ? BoxDecoration(
                                            color: frameCanvas,
                                            border: Border(
                                              top: BorderSide(color: frameLine),
                                            ),
                                          )
                                        : BoxDecoration(
                                            color: palette.canvas,
                                            border: Border(
                                              top: BorderSide(
                                                color: palette.line,
                                              ),
                                              left: BorderSide(
                                                color: palette.line,
                                              ),
                                            ),
                                            borderRadius:
                                                const BorderRadius.only(
                                                  topLeft: Radius.circular(10),
                                                ),
                                          ),
                                    child: ClipRRect(
                                      borderRadius: roundedCorner
                                          ? const BorderRadius.only(
                                              topLeft: Radius.circular(10),
                                            )
                                          : BorderRadius.zero,
                                      clipBehavior: roundedCorner
                                          ? Clip.antiAlias
                                          : Clip.none,
                                      child: hostedChild,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DesktopNavPane extends StatelessWidget {
  const _DesktopNavPane({
    super.key,
    required this.expanded,
    required this.palette,
    required this.onSelectTab,
    required this.onOpenSettings,
  });

  final bool expanded;
  final HomePalette palette;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final width = expanded ? 200.0 : 68.0;
    return ValueListenableBuilder<int>(
      valueListenable: desktopTab,
      builder: (context, selected, _) {
        return ListenableBuilder(
          listenable: Listenable.merge([
            DesktopShellState.onSearchPage,
            DesktopShellState.onSettingsPage,
            DesktopShellState.windowsAuxiliaryRoute,
            ShellLayoutStore.instance,
          ]),
          builder: (context, _) {
            final floating =
                isWindowsDesktop &&
                selected == 1 &&
                !DesktopShellState.onSearchPage.value &&
                !DesktopShellState.onSettingsPage.value &&
                !DesktopShellState.windowsAuxiliaryRoute.value;
            if (!floating && useExpressiveControls(context, palette)) {
              return ValueListenableBuilder<bool>(
                valueListenable: DramaFeaturePreferences.visibility,
                builder: (context, showDrama, _) {
                  final ids = _desktopDestinations(showDrama);
                  final settings = DesktopShellState.onSettingsPage.value;
                  return M3ENavigationRail(
                    type: expanded
                        ? M3ENavigationRailType.alwaysExpand
                        : M3ENavigationRailType.alwaysCollapse,
                    expandedWidth: 220,
                    background: palette.canvas,
                    selectedIndex: settings
                        ? ids.length
                        : ids.indexOf(selected).clamp(0, ids.length - 1),
                    onDestinationSelected: (i) => i == ids.length
                        ? onOpenSettings()
                        : onSelectTab(ids[i]),
                    sections: [
                      M3ENavigationRailSection(
                        destinations: [
                          for (final i in ids)
                            M3ENavigationRailDestination(
                              icon: Icon(DesktopAppFrame._destinations[i].icon),
                              label: DesktopAppFrame._destinations[i].label,
                            ),
                        ],
                      ),
                      const M3ENavigationRailSection(
                        destinations: [
                          M3ENavigationRailDestination(
                            icon: Icon(
                              LucideIcons.settings,
                              key: Key('desktop-settings'),
                            ),
                            label: '设置',
                          ),
                        ],
                      ),
                    ],
                  );
                },
              );
            }
            return LayoutBuilder(
              builder: (context, paneConstraints) => AnimatedContainer(
                duration: palette.eink
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                width: floating ? 68 : width,
                height: floating
                    ? 360
                    : isWindowsDesktop
                    ? paneConstraints.maxHeight
                    : null,
                margin: floating
                    ? const EdgeInsets.symmetric(horizontal: 10)
                    : EdgeInsets.zero,
                decoration: BoxDecoration(
                  color: palette.canvas,
                  borderRadius: BorderRadius.circular(floating ? 24 : 0),
                  border: floating ? Border.all(color: palette.line) : null,
                  boxShadow: floating
                      ? const [
                          BoxShadow(color: Color(0x12000000), blurRadius: 16),
                        ]
                      : null,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final visualExpanded =
                        expanded && constraints.maxWidth >= 140;
                    return ValueListenableBuilder<int>(
                      valueListenable: desktopTab,
                      builder: (context, selectedIndex, _) =>
                          ValueListenableBuilder<bool>(
                            valueListenable: DesktopShellState.onSettingsPage,
                            builder: (context, inSettings, _) =>
                                ValueListenableBuilder<bool>(
                                  valueListenable:
                                      DramaFeaturePreferences.visibility,
                                  builder: (context, showDrama, _) => Column(
                                    children: [
                                      const SizedBox(height: 6),
                                      Expanded(
                                        child: SingleChildScrollView(
                                          padding: const EdgeInsets.only(
                                            bottom: 8,
                                          ),
                                          child: Column(
                                            children: [
                                              for (final i
                                                  in _desktopDestinations(
                                                    showDrama,
                                                  ))
                                                _FluentNavItem(
                                                  key: ValueKey(
                                                    'desktop-nav-tab-$i',
                                                  ),
                                                  icon: DesktopAppFrame
                                                      ._destinations[i]
                                                      .icon,
                                                  label: DesktopAppFrame
                                                      ._destinations[i]
                                                      .label,
                                                  selected:
                                                      !inSettings &&
                                                      selectedIndex == i,
                                                  expanded: visualExpanded,
                                                  palette: palette,
                                                  onTap: () => onSelectTab(i),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                        ),
                                        child: Divider(
                                          height: 1,
                                          thickness: 1,
                                          color: palette.line,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      _FluentNavItem(
                                        key: const Key('desktop-settings'),
                                        icon: LucideIcons.settings,
                                        label: '设置',
                                        selected: inSettings,
                                        expanded: visualExpanded,
                                        palette: palette,
                                        onTap: onOpenSettings,
                                      ),
                                      const SizedBox(height: 10),
                                    ],
                                  ),
                                ),
                          ),
                    );
                  },
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _FluentNavItem extends StatefulWidget {
  const _FluentNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.expanded,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool expanded;
  final HomePalette palette;
  final VoidCallback onTap;

  @override
  State<_FluentNavItem> createState() => _FluentNavItemState();
}

class _FluentNavItemState extends State<_FluentNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final accent = palette.eink ? palette.ink : HomePalette.accentOf(context);
    final expressive = palette.isExpressive && !palette.eink;
    final scheme = Theme.of(context).colorScheme;
    final bg = widget.selected
        ? expressive
              ? scheme.secondaryContainer
              : palette.surface
        : (_hovered ? palette.soft : Colors.transparent);
    final fg = widget.selected
        ? (expressive ? scheme.onSecondaryContainer : palette.ink)
        : palette.muted;
    final icon = Icon(
      widget.icon,
      size: 18,
      color: widget.selected && !expressive ? accent : fg,
    );
    final navIcon = expressive
        ? ExpressiveNavIcon(selected: widget.selected, icon: icon)
        : icon;
    final motion = !palette.eink && AppMotion.enabled(context);
    final content = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.25,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Semantics(
            button: true,
            selected: widget.selected,
            label: widget.label,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: widget.onTap,
                child: AnimatedContainer(
                  duration: motion
                      ? const Duration(milliseconds: 150)
                      : Duration.zero,
                  curve: Curves.easeOutCubic,
                  height: widget.expanded ? 40 : 48,
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(8),
                    border: widget.selected
                        ? Border.all(color: palette.line)
                        : null,
                  ),
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Positioned(
                        left: 0,
                        child: AnimatedContainer(
                          duration: motion
                              ? const Duration(milliseconds: 210)
                              : Duration.zero,
                          curve: widget.selected
                              ? Curves.easeOutBack
                              : Curves.easeOutCubic,
                          width: 3,
                          height: !widget.selected
                              ? 0
                              : (widget.expanded ? 16 : 18),
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      if (widget.expanded)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Row(
                            children: [
                              navIcon,
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  widget.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: widget.selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: palette.ink,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              navIcon,
                              const SizedBox(height: 2),
                              Text(
                                widget.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: widget.selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: fg,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.expanded) return content;
    return Tooltip(message: widget.label, child: content);
  }
}
