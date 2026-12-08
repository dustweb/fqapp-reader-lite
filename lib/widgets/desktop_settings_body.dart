import 'package:material_ui/material_ui.dart';

import '../pages/settings_category_page.dart';
import 'home/home_design.dart';
import 'settings/settings_home_list.dart';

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
  int _navigation = 0;

  @override
  void didUpdateWidget(DesktopSettingsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final title = oldWidget.categories[_selected].title;
    final index = widget.categories.indexWhere((item) => item.title == title);
    _selected = index < 0 ? 0 : index;
  }

  void _open(SettingsCategory category, String? itemTitle) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selected = widget.categories.indexOf(category);
      _highlightedTitle = itemTitle;
      _navigation++;
    });
    _search.clear();
    _searchChanged('');
  }

  void _searchChanged(String value) {
    setState(() {});
    widget.onSearchChanged?.call(value);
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final railWidth = constraints.maxWidth >= 960 ? 264.0 : 232.0;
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
                        selectedTitle: category.title,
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
                child: KeyedSubtree(
                  key: ValueKey('${category.title}-$_navigation'),
                  child: Navigator(
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder:
                          category.pageBuilder ??
                          (_) => SettingsCategoryPage(
                            title: category.title,
                            items: category.items,
                            itemsBuilder: category.itemsBuilder,
                            highlightedTitle: _highlightedTitle,
                          ),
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
