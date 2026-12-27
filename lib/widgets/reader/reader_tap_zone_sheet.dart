// The reader's 3×3 action editor uses the shared Wenku glass close button
// and tap feedback. Keep the original layout and result contract for callers.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/reader_preferences.dart';
import '../../services/reader_tap_zones.dart';
import '../system_insets_scope.dart';
import '../wenku/wenku_ui.dart';
import 'reader_theme.dart';

const _oneHandLabel = '单手模式';

String readerTapZoneLayoutLabel(List<ReaderTapZoneAction> zones) {
  if (listEquals(zones, defaultReaderTapZones)) return '默认';
  if (listEquals(zones, oneHandReaderTapZones)) return _oneHandLabel;
  if (listEquals(zones, fullscreenReaderTapZones)) return '全屏翻页';
  return '自定义';
}

/// 点击区域设置编辑器：全屏半透明弹窗里的 3x3 九宫格，布局参考 Legado 的
/// “点击区域设置”（每格显示当前动作，点格换动作），实现为 fqapp 自己的代码。
///
/// 返回新的九宫格；点 X 或点遮罩关闭时返回 null（不保存）。
Future<List<ReaderTapZoneAction>?> showReaderTapZoneEditor({
  required BuildContext context,
  required List<ReaderTapZoneAction> initialZones,
  ReaderThemePreset preset = ReaderThemePreset.light,
}) {
  return showDialog<List<ReaderTapZoneAction>>(
    context: context,
    barrierColor: Colors.black54,
    barrierDismissible: true,
    builder: (context) {
      final editor = _ReaderTapZoneEditor(
        initialZones: initialZones,
        preset: preset,
      );
      // 墨水屏：弹窗在独立路由里，必须自己声明轻量作用域，否则面板里的
      // 玻璃按钮仍会走实时折射并留残影。
      return preset.isEink
          ? PerformanceScope(
              preferences: const PerformancePreferences(enabled: true),
              explicitReduceMotion: true,
              child: editor,
            )
          : editor;
    },
  );
}

class _ReaderTapZoneEditor extends StatefulWidget {
  const _ReaderTapZoneEditor({
    required this.initialZones,
    required this.preset,
  });

  final List<ReaderTapZoneAction> initialZones;
  final ReaderThemePreset preset;

  @override
  State<_ReaderTapZoneEditor> createState() => _ReaderTapZoneEditorState();
}

class _ReaderTapZoneEditorState extends State<_ReaderTapZoneEditor> {
  late List<ReaderTapZoneAction> _zones = normalizeReaderTapZones(
    widget.initialZones,
  );

  Future<void> _pickAction(int index) async {
    final preset = widget.preset;
    final selected = await showModalBottomSheet<ReaderTapZoneAction>(
      context: context,
      backgroundColor: preset.paletteOf(context).panelColor,
      builder: (context) => RawSystemInsets(
        child: Theme(
          data: preset.theme(Theme.of(context)),
          child: SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const ListTile(title: Text('选择动作'), enabled: false),
                  for (final action in ReaderTapZoneAction.values)
                    ListTile(
                      title: Text(action.label),
                      trailing: action == _zones[index]
                          ? Icon(
                              LucideIcons.check,
                              color: preset.paletteOf(context).accentColor,
                            )
                          : null,
                      onTap: () => Navigator.pop(context, action),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (selected != null && mounted) {
      setState(() => _zones[index] = selected);
    }
  }

  void _applyPreset(List<ReaderTapZoneAction> preset) {
    setState(() => _zones = List<ReaderTapZoneAction>.of(preset));
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final hasMenu = _zones.contains(ReaderTapZoneAction.menu);
    final palette = preset.paletteOf(context);
    final oneHand = listEquals(_zones, oneHandReaderTapZones);
    return Dialog(
      backgroundColor: preset.paletteOf(context).sheetColor,
      insetPadding: const EdgeInsets.all(16),
      constraints: const BoxConstraints(maxWidth: 440),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Theme(
        data: preset.theme(Theme.of(context)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final gridHeight = (constraints.maxHeight - 244).clamp(
                240.0,
                constraints.maxWidth.clamp(240.0, 400.0),
              );
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            '点击区域设置',
                            style: TextStyle(
                              color: preset.paletteOf(context).textColor,
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        GlassIconButton(
                          icon: CupertinoIcons.xmark,
                          label: '关闭',
                          onPressed: () => Navigator.pop(context),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _PresetButtons(
                      zones: _zones,
                      onApplyPreset: _applyPreset,
                      palette: palette,
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      height: gridHeight,
                      child: Column(
                        children: [
                          for (var row = 0; row < 3; row++)
                            Expanded(
                              child: Row(
                                children: [
                                  for (var column = 0; column < 3; column++)
                                    Expanded(
                                      child: _ZoneCell(
                                        index: row * 3 + column,
                                        action: _zones[row * 3 + column],
                                        preset: preset,
                                        onTap: () =>
                                            _pickAction(row * 3 + column),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      !hasMenu
                          ? '保存时会将中间区域恢复为菜单'
                          : oneHand
                          ? '两侧翻到下一页，中间打开菜单'
                          : '点按格子修改操作，至少保留一个菜单区',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: preset.paletteOf(context).mutedTextColor,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          backgroundColor: palette.accentColor,
                          foregroundColor:
                              ThemeData.estimateBrightnessForColor(
                                    palette.accentColor,
                                  ) ==
                                  Brightness.dark
                              ? Colors.white
                              : Colors.black,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: () => Navigator.pop(
                          context,
                          ensureReaderTapZonesHaveMenu(_zones),
                        ),
                        child: const Text('完成'),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PresetButtons extends StatelessWidget {
  const _PresetButtons({
    required this.zones,
    required this.onApplyPreset,
    required this.palette,
  });

  final List<ReaderTapZoneAction> zones;
  final ValueChanged<List<ReaderTapZoneAction>> onApplyPreset;
  final ReaderThemePalette palette;

  Widget _button(String label, List<ReaderTapZoneAction> layout) {
    final selected = listEquals(zones, layout);
    final active = selected && !palette.preset.isEink;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: active ? palette.panelColor : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: selected && !active
                ? BorderSide(color: palette.textColor)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => onApplyPreset(layout),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Center(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                    color: selected ? palette.accentColor : palette.textColor,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: palette.fieldColor,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      children: [
        _button('默认', defaultReaderTapZones),
        _button(_oneHandLabel, oneHandReaderTapZones),
        _button('全屏翻页', fullscreenReaderTapZones),
      ],
    ),
  );
}

class _ZoneCell extends StatelessWidget {
  const _ZoneCell({
    required this.index,
    required this.action,
    required this.onTap,
    required this.preset,
  });

  static const _positions = [
    '左上',
    '中上',
    '右上',
    '左中',
    '正中',
    '右中',
    '左下',
    '中下',
    '右下',
  ];
  final int index;
  final ReaderTapZoneAction action;
  final VoidCallback onTap;
  final ReaderThemePreset preset;

  @override
  Widget build(BuildContext context) {
    final palette = preset.paletteOf(context);
    final menu = action == ReaderTapZoneAction.menu;
    final color = menu ? palette.accentColor : palette.textColor;
    final icon = switch (action) {
      ReaderTapZoneAction.menu => Icons.menu_rounded,
      ReaderTapZoneAction.nextPage => Icons.arrow_forward_rounded,
      ReaderTapZoneAction.prevPage => Icons.arrow_back_rounded,
      _ => null,
    };
    return Padding(
      padding: const EdgeInsets.all(3),
      child: JellyTapSurface(
        onTap: onTap,
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: menu && !preset.isEink
                ? color.withValues(alpha: .10)
                : palette.fieldColor,
            borderRadius: BorderRadius.circular(12),
            border: preset.isEink ? Border.all(color: color) : null,
          ),
          child: LayoutBuilder(
            builder: (context, bounds) => FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: bounds.maxWidth,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 21, color: color),
                      const SizedBox(height: 6),
                    ],
                    Text(
                      action.label,
                      semanticsLabel: '${_positions[index]}，${action.label}',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: color, fontSize: 14),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
