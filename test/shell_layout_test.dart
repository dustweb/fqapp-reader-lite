import 'package:fqapp/widgets/home/home_shelf.dart';
import 'package:fqapp/widgets/shell_dock_spacing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/widgets/tablet_layout.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const reordered = ShellLayout(
    order: [ShellTab.profile, ShellTab.drama, ShellTab.home, ShellTab.shelf],
    hidden: {ShellTab.home},
  );

  test('unknown and duplicate ids cannot remove protected destinations', () {
    final layout = ShellLayout.decode(
      '{"order":["other","profile","profile",3],"hidden":["profile","shelf","home"],"opacity":-2}',
    );
    expect(layout.visibleIds(true), [3, 1, 2]);
    expect(layout.visibleIds(false), [3, 2]);
    expect(layout.opacity, isNull);
    for (final bad in [42, '{', 'null', '{}']) {
      expect(ShellLayout.decode(bad).visibleIds(true), [0, 1, 2, 3]);
    }
  });

  test('persisted order survives the drama capability being toggled', () async {
    SharedPreferences.setMockInitialValues({});
    final store = ShellLayoutStore();
    await store.save(reordered);
    final loaded = ShellLayoutStore()
      ..load(await SharedPreferences.getInstance());
    expect(loaded.value.visibleIds(false), [3, 2]);
    expect(loaded.value.visibleIds(true), [3, 1, 2]);
  });

  for (final style in [...AppThemeStyle.values, null]) {
    testWidgets(
      'dock maps reordered labels to stable pages for ${style ?? "package"}',
      (t) async {
        var selected = -1;
        var theme = AppTheme.createTheme(
          Brightness.light,
          style: style ?? AppThemeStyle.classic,
        );
        if (style == null) {
          theme = theme.copyWith(
            extensions: [...theme.extensions.values, const ThemePresentation()],
          );
        }
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              bottomNavigationBar: ShellDock(
                layout: reordered,
                selectedIndex: 2,
                onSelected: (id) => selected = id,
                overVideo: false,
                staticMaterial: true,
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.text('首页'), findsNothing);
        double previous = -1;
        for (final tab in [ShellTab.profile, ShellTab.drama, ShellTab.shelf]) {
          final item = find.text(tab.label);
          final x = t.getCenter(item).dx;
          expect(x, greaterThan(previous));
          previous = x;
          await t.tap(item);
          expect(selected, tab.id);
          await t.pumpAndSettle();
        }
      },
    );
  }

  testWidgets('tablet rail keeps the shelf selected in the second position', (
    t,
  ) async {
    var selected = -1;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TabletNavigation(
            selected: 2,
            onSelected: (id) => selected = id,
            showDrama: false,
            layout: reordered,
          ),
        ),
      ),
    );
    final rail = t.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail.selectedIndex, 1);
    expect(rail.destinations, hasLength(2));
    await t.tap(find.text('我的'));
    expect(selected, 3);
  });
  testWidgets('root clearance delta', (t) async {
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final samples = <double>[];
    for (final gap in [0.0, 40.0]) {
      double result = 0;
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: Scaffold(
            extendBody: true,
            bottomNavigationBar: ShellDock(
              layout: ShellLayout(bottomInset: gap),
              selectedIndex: 0,
              onSelected: (_) {},
              overVideo: false,
              staticMaterial: true,
            ),
            body: ShellDockSpacing(
              gap: gap,
              child: Builder(
                builder: (c) {
                  result = homeBottomClearance(c);
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      samples.add(result);
    }

    expect(samples.last - samples.first, 40.0);
  });
}
