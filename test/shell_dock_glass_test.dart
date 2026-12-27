import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/widgets/wenku/wenku_glass.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/widgets/dock_liquid_mark.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/widgets/wenku/glass_dock.dart';
import 'package:fqapp/widgets/wenku/src/easy_glass.dart';

void main() {
  setUp(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });
  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  for (final floating in [false, true]) {
    testWidgets('${floating ? '主题包' : '极简'}底栏切换减弱动画和高对比度后保留键盘焦点', (
      tester,
    ) async {
      final selections = <int>[];
      final theme = AppTheme.createTheme(
        Brightness.light,
        style: AppThemeStyle.minimal,
      );
      Future<void> show(MediaQueryData data, {int index = 0}) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              bottomNavigationBar: MediaQuery(
                data: data,
                child: ShellDock(
                  layout: floating
                      ? const ShellLayout(floating: true)
                      : const ShellLayout(),
                  selectedIndex: index,
                  onSelected: selections.add,
                  showDrama: false,
                  overVideo: false,
                  staticMaterial: true,
                ),
              ),
            ),
          ),
        );
      }

      const normal = MediaQueryData();
      await show(normal);
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          ValueKey(floating ? 'theme-package-dock' : 'minimal-navigation-bar'),
        ),
        findsOneWidget,
      );
      FocusNode shelfFocus() => Focus.of(tester.element(find.text('书架')));
      final focus = shelfFocus()..requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      // Interrupt the indicator tween with the first accessibility change.
      await show(normal, index: 3);
      await tester.pump(const Duration(milliseconds: 60));
      for (final media in const [
        MediaQueryData(disableAnimations: true),
        normal,
        MediaQueryData(highContrast: true),
        normal,
      ]) {
        await show(media, index: 3);
        await tester.pumpAndSettle();
        expect(shelfFocus(), same(focus));
        expect(focus.hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(selections, [2]);
        selections.clear();
      }
    });
  }

  testWidgets(
    'first external tab change moves the archive mark to its destination',
    (tester) async {
      final selected = ValueNotifier(0);
      addTearDown(selected.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.light),
          home: Scaffold(
            bottomNavigationBar: ValueListenableBuilder<int>(
              valueListenable: selected,
              builder: (_, index, _) => ShellDock(
                selectedIndex: index,
                onSelected: (_) {},
                overVideo: false,
                staticMaterial: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      double position() =>
          tester.widget<DockLiquidMark>(find.byType(DockLiquidMark)).position;
      expect(position(), 0);
      selected.value = 2;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      expect(position(), inExclusiveRange(0, 2));
      await tester.pumpAndSettle();
      expect(position(), 2);
    },
  );

  testWidgets(
    'narrow archive dock previews one moving mark and cancels without navigating',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(258, 580));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final changes = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.dark),
          home: Scaffold(
            bottomNavigationBar: MediaQuery(
              data: const MediaQueryData(
                size: Size(258, 580),
                textScaler: TextScaler.linear(1.8),
              ),
              child: ShellDock(
                selectedIndex: 0,
                onSelected: changes.add,
                overVideo: false,
                staticMaterial: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final dock = tester.getRect(find.byType(GlassDock));
      final home = tester.getCenter(find.text('首页'));
      final profile = tester.getCenter(find.text('我的'));
      expect(
        profile.dx - dock.center.dx,
        closeTo(dock.center.dx - home.dx, .1),
      );
      final mark = find.byType(DockLiquidMark);
      double position() => tester.widget<DockLiquidMark>(mark).position;
      final finger = await tester.startGesture(home);
      await finger.moveBy(const Offset(24, 0));
      await tester.pump();
      expect(position(), inExclusiveRange(0, 1));
      expect(changes, isEmpty);
      await finger.cancel();
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
      expect(position(), 0);
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(changes, [3]);
      expect(position(), 3);
      expect(tester.takeException(), isNull);
    },
  );

  Widget app(ValueNotifier<bool> animating) => MaterialApp(
    theme: AppTheme.createTheme(Brightness.light, style: AppThemeStyle.archive),
    themeAnimationDuration: Duration.zero,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: child!,
    ),
    home: Scaffold(
      bottomNavigationBar: ValueListenableBuilder<bool>(
        valueListenable: animating,
        builder: (context, value, _) => ShellDock(
          selectedIndex: 0,
          onSelected: (_) {},
          overVideo: false,
          staticMaterial: false,
          animating: value,
        ),
      ),
    ),
  );

  for (final style in AppThemeStyle.values) {
    testWidgets(
      'hidden drama keeps the library and profile destinations in $style',
      (tester) async {
        var selected = -1;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.createTheme(Brightness.light, style: style),
            home: Scaffold(
              bottomNavigationBar: ShellDock(
                selectedIndex: 2,
                onSelected: (index) => selected = index,
                overVideo: false,
                staticMaterial: false,
                showDrama: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('短剧'), findsNothing);
        await tester.tap(find.text('书架'));
        expect(selected, 2);
        await tester.tap(find.text('我的'));
        expect(selected, 3);
      },
    );
  }

  testWidgets('classic dock keeps its backdrop filter during page motion', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.classic,
        ),
        home: Scaffold(
          bottomNavigationBar: ShellDock(
            selectedIndex: 2,
            onSelected: (_) {},
            overVideo: false,
            staticMaterial: false,
            animating: true,
            showDrama: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('档案 dock 切页期间保持折射和边缘模糊', (tester) async {
    final animating = ValueNotifier<bool>(false);
    addTearDown(animating.dispose);
    await tester.pumpWidget(app(animating));
    await tester.pumpAndSettle();

    // 静止态：underlay 边缘模糊与胶囊实时折射都在。
    expect(find.byKey(const ValueKey('dock-underlay')), findsOneWidget);
    expect(find.byType(EasyGlassSurface), findsOneWidget);
    final stateBefore = tester.state(find.byType(GlassDock));

    animating.value = true;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dock-underlay')), findsOneWidget);
    expect(find.byType(EasyGlassSurface), findsOneWidget);
    // 预设切换只换材质分支，不能把 dock 的 State 换掉（选中/拖动状态
    // 会在动画结束后丢失）。
    expect(tester.state(find.byType(GlassDock)), same(stateBefore));

    // The same dock stays mounted after the transition.
    animating.value = false;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dock-underlay')), findsOneWidget);
    expect(find.byType(EasyGlassSurface), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('档案 dock 动画期间仍可点按切换，staticMaterial 行为不变', (tester) async {
    final animating = ValueNotifier<bool>(true);
    addTearDown(animating.dispose);
    var selected = -1;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.archive,
        ),
        themeAnimationDuration: Duration.zero,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          bottomNavigationBar: ValueListenableBuilder<bool>(
            valueListenable: animating,
            builder: (context, value, _) => ShellDock(
              selectedIndex: 0,
              onSelected: (index) => selected = index,
              overVideo: false,
              staticMaterial: false,
              animating: value,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Navigation stays interactive during the transition.
    await tester.tap(
      find.descendant(of: find.byType(GlassDock), matching: find.text('书架')),
    );
    await tester.pumpAndSettle();
    expect(selected, 2);

    // staticMaterial 单独成立时（视频流 / OLED）同样没有 underlay，
    // 与 animating 无关——既有契约不被本次改动破坏。
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.archive,
        ),
        themeAnimationDuration: Duration.zero,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          bottomNavigationBar: ShellDock(
            selectedIndex: 0,
            onSelected: (_) {},
            overVideo: false,
            staticMaterial: true,
            animating: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dock-underlay')), findsNothing);
    expect(find.byType(GlassDock), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('archive drag after changing spacing', (t) async {
    for (final layout in const [
      ShellLayout(),
      ShellLayout(bottomInset: 2),
      ShellLayout(opacity: .55),
      ShellLayout(
        bottomInset: 40,
        opacity: .7,
        order: [
          ShellTab.profile,
          ShellTab.shelf,
          ShellTab.home,
          ShellTab.drama,
        ],
        hidden: {ShellTab.drama},
      ),
    ]) {
      var selected = -1;
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.archive,
          ),
          home: Scaffold(
            bottomNavigationBar: ShellDock(
              layout: layout,
              selectedIndex: 0,
              onSelected: (id) => selected = id,
              overVideo: false,
              staticMaterial: true,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      if (layout.opacity != null) {
        expect(
          GlassAppearance.of(t.element(find.byType(GlassDock))).opacity,
          layout.opacity,
        );
      }
      await t.tap(find.text('我的'));
      await t.pumpAndSettle();
      expect(selected, 3);
      final start = t.getCenter(find.text('首页'));
      final end = t.getCenter(find.text('书架'));
      await t.timedDragFrom(
        start,
        end - start,
        const Duration(milliseconds: 500),
      );
      await t.pumpAndSettle();

      expect(selected, 2);
    }
  });
}
