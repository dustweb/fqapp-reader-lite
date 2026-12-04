import 'package:material_ui/material_ui.dart';

import '../../../services/reader_preferences.dart';
import '../reader_scroll_mode_setting.dart';
import 'reader_settings_widgets.dart';

/// 翻页与滚动跨章共用上游设置行；分页时不显示跨章选项。
class ReaderTurnSettings extends StatelessWidget {
  const ReaderTurnSettings({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final ReaderPreferences value;
  final ValueChanged<ReaderPreferences> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _turnRow(),
      if (value.pageMode == ReaderPageMode.scroll)
        ReaderScrollModeSetting(
          value: value.scrollChapterMode,
          onChanged: (mode) =>
              onChanged(value.copyWith(scrollChapterMode: mode)),
        ),
    ],
  );

  Widget _turnRow() {
    final paged =
        value.pageMode == ReaderPageMode.paged && !value.instantSwipeTurn;
    bool style(ReaderPageTurnStyle style) =>
        paged && value.pageTurnStyle == style;
    return ReaderSettingsRow(
      label: '翻页',
      child: ReaderSettingsChipRow(
        children: [
          ReaderSettingsChip(
            key: const ValueKey('reader-turn-curl'),
            label: '仿真',
            selected: style(ReaderPageTurnStyle.curl),
            onTap: () => _selectPagedStyle(ReaderPageTurnStyle.curl),
          ),
          ReaderSettingsChip(
            key: const ValueKey('reader-mode-paged'),
            label: '覆盖',
            selected: style(ReaderPageTurnStyle.cover),
            onTap: () => _selectPagedStyle(ReaderPageTurnStyle.cover),
          ),
          ReaderSettingsChip(
            key: const ValueKey('reader-turn-slide'),
            label: '平移',
            selected: style(ReaderPageTurnStyle.slide),
            onTap: () => _selectPagedStyle(ReaderPageTurnStyle.slide),
          ),
          // 与偏好设置页的「翻页动画」四项对齐。墨水屏用户在这一行找不到
          // 无动画入口，只能去别处翻「无动画翻页」开关，反馈见 #524。
          // 选中态不受 instantSwipeTurn 影响：那个开关同样意味着零动画，
          // 此时其余样式 chip 全灭，这一项仍要亮着才对得上现状。
          ReaderSettingsChip(
            key: const ValueKey('reader-turn-none'),
            label: '无动画',
            selected:
                value.pageMode == ReaderPageMode.paged &&
                value.pageTurnStyle == ReaderPageTurnStyle.none,
            onTap: () => _selectPagedStyle(ReaderPageTurnStyle.none),
          ),
          ReaderSettingsChip(
            key: const ValueKey('reader-mode-scroll'),
            label: '滚动',
            selected: value.pageMode == ReaderPageMode.scroll,
            onTap: () =>
                onChanged(value.copyWith(pageMode: ReaderPageMode.scroll)),
          ),
        ],
      ),
    );
  }

  /// 选具体翻页方式即回到分页模式，并关掉「无动画翻页」的滑动直翻；
  /// 选「无动画」时翻页方式本身就是 none，滑动直翻交回那个开关单独控制。
  void _selectPagedStyle(ReaderPageTurnStyle style) => onChanged(
    value.copyWith(
      pageMode: ReaderPageMode.paged,
      pageTurnStyle: style,
      instantSwipeTurn: false,
    ),
  );
}
