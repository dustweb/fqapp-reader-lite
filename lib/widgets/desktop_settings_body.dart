import 'package:material_ui/material_ui.dart';

import '../pages/settings_category_page.dart';
import 'home/home_design.dart';
import 'settings/settings_home_list.dart';
import 'settings/settings_widgets.dart';
import 'tablet_layout.dart';

class DesktopSettingsBody extends StatefulWidget {
  const DesktopSettingsBody({
    super.key,
    required this.categories,
    this.search,
    this.onSearchChanged,
  });

  final List<SettingsCategory> categories;
  final TextEditingController? search;
  final ValueChanged<String>? onSearchChanged;

  @override
  State<DesktopSettingsBody> createState() => _DesktopSettingsBodyState();
}

class _DesktopSettingsBodyState extends State<DesktopSettingsBody> {
  final _localSearch = TextEditingController();
  TextEditingController get _search => widget.search ?? _localSearch;
  int _selected = 0;
  String? _highlightedTitle;
  var _navigator = GlobalKey<NavigatorState>();

  @override
  void didUpdateWidget(DesktopSettingsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final selectedId = oldWidget.categories[_selected].stableId;
    final index = widget.categories.indexWhere(
      (item) => item.stableId == selectedId,
    );
    if (index < 0) _navigator = GlobalKey<NavigatorState>();
    _selected = index < 0 ? 0 : index;
  }

  void _open(SettingsCategory category, String? itemTitle) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selected = widget.categories.indexOf(category);
      _highlightedTitle = itemTitle;
      _navigator = GlobalKey<NavigatorState>();
    });
    _search.clear();
    _searchChanged('');
  }

  void _searchChanged(String value) {
    setState(() {});
    widget.onSearchChanged?.call(value);
  }

  Widget _categoryView(BuildContext context, SettingsCategory category) {
    final page =
        category.pageBuilder?.call(context) ??
        SettingsCategoryPage(
          title: category.title,
          code: settingsCategoryCode(category.stableId),
          items: category.items,
          sections: category.sections,
          itemsBuilder: category.itemsBuilder,
          sectionsBuilder: category.sectionsBuilder,
          bannerBuilder: category.bannerBuilder,
          highlightedTitle: _highlightedTitle,
        );
    final palette = HomePalette.of(context);
    final material = isMaterialSettings(palette);
    // Constrain the heading and the list together, leaving subsequent routes
    // and their overlays free to use the full pane.
    return ColoredBox(
      color: palette.canvas,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: !material
                ? double.infinity
                : TabletLayout.activeOf(context)
                ? 780
                : 840,
          ),
          child: page,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _localSearch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final category = widget.categories[_selected];
    final searching = _search.text.isNotEmpty;
    return LayoutBuilder(
      builder: (context, constraints) {
        final railWidth = isMaterialSettings(palette)
            ? (constraints.maxWidth * .24).clamp(260.0, 288.0)
            : constraints.maxWidth >= 960
            ? 264.0
            : 232.0;
        return Row(
          children: [
            SizedBox(
              width: railWidth,
              child: ColoredBox(
                color: palette.canvas,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 18, 16, 0),
                      child: Text(
                        '应用设置',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: palette.ink,
                        ),
                      ),
                    ),
                    Expanded(
                      child: SettingsHomeList(
                        categories: widget.categories,
                        search: _search,
                        onSearchChanged: _searchChanged,
                        selectedId: category.stableId,
                        onOpen: _open,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            VerticalDivider(width: 1, thickness: 1, color: palette.line),
            Expanded(
              child: ColoredBox(
                color: palette.canvas,
                child: NavigatorPopHandler<Object?>(
                  key: ObjectKey(_navigator),
                  // 搜索时由外层先清空搜索。编辑器可通过 PopScope 确认放弃修改。
                  enabled: !searching,
                  onPopWithResult: (_) {
                    if (!searching) _navigator.currentState?.maybePop();
                  },
                  child: Navigator(
                    key: _navigator,
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (context) => _categoryView(context, category),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
