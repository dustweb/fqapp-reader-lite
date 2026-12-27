import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/shell_layout.dart';
import '../services/theme_package.dart';
import 'dock_liquid_mark.dart';

/// Package-owned bottom navigation. Opacity affects the plate, never labels.
class ThemePackageDock extends StatelessWidget {
  const ThemePackageDock({
    super.key,
    this.layout = const ShellLayout(),
    required this.spec,
    this.navigation = const ThemeNavigationSpec(),
    required this.selectedIndex,
    required this.onSelected,
    required this.showDrama,
    required this.overVideo,
  });
  final ThemeDockSpec spec;
  final ThemeNavigationSpec navigation;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool showDrama;
  final ShellLayout layout;
  final bool overVideo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final icons = switch (navigation.iconSet) {
      'filled' => (Icons.home, Icons.movie, Icons.library_books, Icons.person),
      'rounded' => (
        Icons.home_rounded,
        Icons.movie_rounded,
        Icons.video_library_rounded,
        Icons.person_rounded,
      ),
      _ => (
        Icons.home_outlined,
        Icons.movie_outlined,
        Icons.library_books_outlined,
        Icons.person_outline,
      ),
    };
    final l10n = AppLocalizations.of(context);
    final all = [
      ('home', icons.$1, l10n.navHome),
      ('drama', icons.$2, l10n.navDrama),
      ('shelf', icons.$3, l10n.navBookshelf),
      ('profile', icons.$4, l10n.navMine),
    ];
    final ids = layout.visibleIds(showDrama);
    final items = [for (final id in ids) all[id]];
    final selected = ids.indexOf(selectedIndex);
    final surface = overVideo ? const Color(0xff17191d) : scheme.surface;
    final text = overVideo ? Colors.white : scheme.onSurface;
    final accent = overVideo ? Colors.white : scheme.primary;
    final radius = spec.floating ? 28.0 : 0.0;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          spec.floating ? 16 : 0,
          0,
          spec.floating ? 16 : 0,
          spec.bottomInset + (spec.floating ? 8 : 0),
        ),
        child: Align(
          heightFactor: 1,
          alignment: switch (spec.position) {
            'left' => Alignment.centerLeft,
            'right' => Alignment.centerRight,
            _ => Alignment.center,
          },
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: spec.floating ? 336 : double.infinity,
            ),
            child: Material(
              key: const ValueKey('theme-package-dock'),
              color: surface.withValues(alpha: spec.opacity),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radius),
                side: BorderSide(color: text.withValues(alpha: .14), width: .6),
              ),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                height: 56,
                child: DockLiquidMark(
                  count: items.length,
                  position: selected.toDouble(),
                  color: accent,
                  child: Row(
                    children: [
                      for (final (index, item) in items.indexed)
                        Expanded(
                          child: Semantics(
                            selected: selected == index,
                            button: true,
                            child: InkWell(
                              onTap: () => onSelected(ids[index]),
                              child: Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _buildNavIcon(
                                      slot: item.$1,
                                      fallback: item.$2,
                                      color: selected == index ? accent : text,
                                    ),
                                    const SizedBox(height: 3),
                                    MediaQuery.withClampedTextScaling(
                                      maxScaleFactor: 1.3,
                                      child: Text(
                                        item.$3,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          height: 1.15,
                                          color: selected == index
                                              ? accent
                                              : text,
                                          fontWeight: selected == index
                                              ? FontWeight.w700
                                              : FontWeight.w400,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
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
  }

  Widget _buildNavIcon({
    required String slot,
    required IconData fallback,
    required Color color,
  }) {
    final customPath = navigation.customIcons[slot];
    if (customPath != null && customPath.isNotEmpty) {
      return Image.file(
        File(customPath),
        key: ValueKey('theme-nav-custom-icon-$slot'),
        width: 21,
        height: 21,
        fit: BoxFit.contain,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => Icon(fallback, size: 21, color: color),
      );
    }
    return Icon(fallback, size: 21, color: color);
  }
}
