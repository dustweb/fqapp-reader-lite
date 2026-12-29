import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';
import 'support/app_ui_host.dart';

void main() {
  setUp(() {
    desktopTab.reset(0);
    DesktopPlatform.fullscreen.value = false;
    DesktopPlatform.maximized.value = false;
    DesktopShellState.reset();
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  tearDown(() {
    desktopTab.reset(0);
    DesktopPlatform.fullscreen.value = false;
    DesktopPlatform.maximized.value = false;
    DesktopShellState.reset();
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  Future<void> side(WidgetTester t, [int button = kBackMouseButton]) async {
    final gesture = await t.startGesture(
      const Offset(400, 300),
      kind: PointerDeviceKind.mouse,
      buttons: button,
    );
    await gesture.up();
    await t.pumpAndSettle();
  }

  testWidgets('鼠标后退逐层关闭对话框、详情，再回到上个标签，不退出应用', (t) async {
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: DesktopPlatform.navigatorKey,
        builder: (_, child) => DesktopAppFrame(child: child!),
        home: const Scaffold(body: Text('首页内容')),
      ),
    );
    await t.tap(find.byKey(const ValueKey('desktop-nav-tab-2')));
    await t.pumpAndSettle();
    expect(desktopTab.value, 2);
    final nav = DesktopPlatform.navigatorKey.currentState!;
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('书籍详情')),
      ),
    );
    await t.pumpAndSettle();
    showDialog<void>(
      context: t.element(find.text('书籍详情')),
      builder: (_) => const AlertDialog(title: Text('确认操作')),
    );
    await t.pumpAndSettle();
    await side(t, kForwardMouseButton);
    expect(find.text('确认操作'), findsOneWidget);
    await side(t);
    expect(find.text('确认操作'), findsNothing);
    expect(find.text('书籍详情'), findsOneWidget);
    await side(t);
    expect(find.text('首页内容'), findsOneWidget);
    expect(desktopTab.value, 2);
    await side(t);
    expect(desktopTab.value, 0);
    await side(t);
    expect(desktopTab.value, 0);
    expect(find.text('首页内容'), findsOneWidget);
  });

  testWidgets('鼠标侧键已由正文处理或 PopScope 拦截时，不再后退', (t) async {
    var consume = true;
    var blocked = 0;
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: DesktopPlatform.navigatorKey,
        builder: (_, child) => DesktopAppFrame(child: child!),
        home: PopScope<void>(
          canPop: false,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) blocked++;
          },
          child: Builder(
            builder: (context) => Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) {
                if (consume) {
                  DesktopShellScope.markMouseBackHandled(
                    context,
                    event.pointer,
                  );
                }
              },
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    desktopTab.value = 2;
    await t.pumpAndSettle();
    await side(t);
    expect(blocked, 0);
    consume = false;
    await side(t);
    expect(blocked, 1);
    expect(desktopTab.value, 2);
  });

  test('标签后退跳过隐藏页面，启动页不产生额外历史', () {
    final layout = ShellLayoutStore.instance;
    final initial = layout.value;
    addTearDown(() => layout.value = initial);
    desktopTab.reset(2);
    desktopTab.value = 0;
    desktopTab.value = 3;
    layout.value = const ShellLayout(hidden: {ShellTab.home});
    desktopTab.back();
    expect(desktopTab.value, 2);
    desktopTab.back();
    expect(desktopTab.value, 2);
  });

  testWidgets('sidebar display order changes without changing page IDs', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(home: DesktopAppFrame(child: SizedBox.expand())),
    );
    ShellLayoutStore.instance.value = const ShellLayout(
      order: [ShellTab.shelf, ShellTab.profile, ShellTab.home, ShellTab.drama],
      hidden: {ShellTab.home},
    );
    addTearDown(() => ShellLayoutStore.instance.value = const ShellLayout());
    await t.pumpAndSettle();
    Finder nav(int id) => find.byKey(ValueKey('desktop-nav-tab-$id'));
    expect(nav(0), findsNothing);
    expect(t.getCenter(nav(3)).dy, lessThan(t.getCenter(nav(1)).dy));
    await t.tap(nav(3));
    await t.pump();
    expect(desktopTab.value, 3);
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('Windows 侧栏可往返沉浸首页，隐藏重复的标题栏搜索', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        const MaterialApp(home: DesktopAppFrame(child: SizedBox.expand())),
      );
      await tester.tap(find.byKey(const ValueKey('desktop-nav-tab-4')));
      await tester.pumpAndSettle();
      expect(desktopTab.value, 4);
      expect(find.byKey(const Key('desktop-search')), findsNothing);
      desktopTab.back();
      await tester.pumpAndSettle();
      expect(desktopTab.value, 0);
      expect(find.byKey(const Key('desktop-search')), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('frame title is 什锦铺; global search hides on the drama tab', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: DesktopAppFrame(child: SizedBox.expand())),
    );
    await tester.pump();

    expect(find.text('什锦铺'), findsOneWidget);
    expect(find.text('番茄小铺'), findsNothing);
    expect(find.byKey(const Key('desktop-search')), findsOneWidget);

    // 短剧分区自带搜索入口：壳层全局搜索隐藏，只留一处搜索。
    desktopTab.value = 1;
    await tester.pump();
    expect(find.byKey(const Key('desktop-search')), findsNothing);
    expect(find.text('什锦铺'), findsOneWidget);

    // 切回其它分区，全局搜索恢复。
    desktopTab.value = 0;
    await tester.pump();
    expect(find.byKey(const Key('desktop-search')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('window bar caption buttons and back state react cleanly', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    try {
      await tester.pumpWidget(
        const MaterialApp(home: DesktopAppFrame(child: SizedBox.expand())),
      );
      await tester.pump();

      expect(find.byKey(const Key('desktop-window-bar')), findsOneWidget);
      expect(find.byKey(const Key('desktop-back')), findsOneWidget);
      expect(find.byKey(const Key('desktop-window-minimize')), findsOneWidget);
      expect(find.byKey(const Key('desktop-window-maximize')), findsOneWidget);
      expect(find.byKey(const Key('desktop-window-close')), findsOneWidget);
      expect(find.byTooltip('最大化'), findsOneWidget);

      DesktopPlatform.maximized.value = true;
      await tester.pump();
      expect(find.byTooltip('还原'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      await tester.binding.setSurfaceSize(null);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('navigation pane adapts to window width and toggles cleanly', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.binding.setSurfaceSize(const Size(960, 700));
      await tester.pumpWidget(
        const MaterialApp(home: DesktopAppFrame(child: SizedBox.expand())),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(const Key('desktop-nav-pane'))).width,
        68,
      );
      expect(find.byKey(const Key('desktop-sidebar-toggle')), findsNothing);

      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(const Key('desktop-nav-pane'))).width,
        200,
      );
      expect(find.byKey(const Key('desktop-sidebar-toggle')), findsOneWidget);

      await tester.tap(find.byKey(const Key('desktop-sidebar-toggle')));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(const Key('desktop-nav-pane'))).width,
        68,
      );

      await tester.tap(find.byKey(const Key('desktop-sidebar-toggle')));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(const Key('desktop-nav-pane'))).width,
        200,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      await tester.binding.setSurfaceSize(null);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Hongguo floating navigation yields to utility routes', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() async {
      desktopTab.value = 0;
      DesktopShellState.reset();
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(
      const MaterialApp(home: DesktopAppFrame(child: SizedBox.expand())),
    );
    desktopTab.value = 1;
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const Key('desktop-nav-pane'))).width, 88);
    expect(find.byKey(const Key('desktop-sidebar-toggle')), findsNothing);

    DesktopShellState.enterWindowsAuxiliaryRoute();
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const Key('desktop-nav-pane'))).width,
      200,
    );
    expect(find.byKey(const Key('desktop-sidebar-toggle')), findsOneWidget);

    DesktopShellState.exitWindowsAuxiliaryRoute();
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const Key('desktop-nav-pane'))).width, 88);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shell hides search bar when active route is SearchPage', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: DesktopAppFrame(child: SizedBox.expand())),
    );
    await tester.pump();
    expect(find.byKey(const Key('desktop-search')), findsOneWidget);

    DesktopShellState.enterSearch();
    await tester.pump();
    expect(find.byKey(const Key('desktop-search')), findsNothing);

    DesktopShellState.exitSearch();
    await tester.pump();
    expect(find.byKey(const Key('desktop-search')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Fluent shell renders all themes without exceptions', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    final store = AppThemeStyleStore();
    try {
      for (final config in [
        (style: AppThemeStyle.archive, oled: false, eink: false),
        (style: AppThemeStyle.classic, oled: false, eink: false),
        (style: AppThemeStyle.expressive, oled: false, eink: false),
        (style: AppThemeStyle.archive, oled: true, eink: false),
        (style: AppThemeStyle.archive, oled: false, eink: true),
      ]) {
        store.value = config.style;
        oledModeNotifier.value = config.oled;
        einkModeNotifier.value = config.eink;
        await tester.pumpWidget(
          AppUiHost(
            store: store,
            home: const DesktopAppFrame(child: SizedBox.expand()),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('desktop-window-bar')), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      store.dispose();
      await tester.binding.setSurfaceSize(null);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'reader chrome hides nav pane, syncs dark colors, and restores on clear',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      final owner = Object();
      var toggled = false;
      const darkBarBg = Color(0xFF1E1E1E);
      try {
        await tester.pumpWidget(
          const MaterialApp(home: DesktopAppFrame(child: SizedBox.expand())),
        );
        await tester.pump();

        expect(find.byKey(const Key('desktop-nav-pane')), findsOneWidget);
        expect(find.byKey(const Key('desktop-search')), findsOneWidget);

        DesktopShellState.setReaderChrome(
          DesktopReaderChrome(
            owner: owner,
            title: '测试书名',
            isDark: true,
            isEink: false,
            barBackground: darkBarBg,
            surface: const Color(0xFF282828),
            hoverBackground: const Color(0x18FFFFFF),
            border: const Color(0x1FD2D2D2),
            ink: const Color(0xFFD2D2D2),
            muted: const Color(0xA6D2D2D2),
            accent: const Color(0xFFE9AD82),
            canToggleSidebar: true,
            sidebarOpen: true,
            canToggleFullscreen: true,
            onToggleSidebar: () => toggled = true,
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('desktop-nav-pane')), findsNothing);
        expect(find.byKey(const Key('desktop-sidebar-toggle')), findsNothing);
        expect(find.byKey(const Key('desktop-search')), findsNothing);
        expect(find.byKey(const Key('desktop-back')), findsOneWidget);
        expect(find.byKey(const Key('desktop-reader-title')), findsOneWidget);
        expect(find.text('测试书名'), findsOneWidget);
        expect(
          find.byKey(const Key('desktop-reader-toc-toggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('desktop-reader-fullscreen-toggle')),
          findsOneWidget,
        );

        final bar = tester.widget<Container>(
          find.byKey(const Key('desktop-window-bar')),
        );
        expect(bar.color, darkBarBg);

        await tester.tap(find.byKey(const Key('desktop-reader-toc-toggle')));
        await tester.pump();
        expect(toggled, isTrue);

        DesktopShellState.clearReaderChrome(owner);
        await tester.pump();
        expect(find.byKey(const Key('desktop-nav-pane')), findsOneWidget);
        expect(find.byKey(const Key('desktop-search')), findsOneWidget);
        expect(find.byKey(const Key('desktop-reader-title')), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        await tester.binding.setSurfaceSize(null);
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
