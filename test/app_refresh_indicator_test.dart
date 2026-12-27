import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/app_theme.dart' show einkModeNotifier;
import 'package:fqapp/widgets/app_refresh_indicator.dart';
import 'package:fqapp/widgets/drama_pull_refresh_hint.dart';
import 'package:fqapp/widgets/home/home_design.dart';

void main() {
  Future<void> pumpList(
    WidgetTester tester,
    Future<void> Function() refresh, {
    bool loading = false,
    bool reduceMotion = false,
    bool highContrast = false,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            disableAnimations: reduceMotion,
            highContrast: highContrast,
          ),
          child: AppRefreshIndicator(
            edgeOffset: 64,
            loading: loading,
            onRefresh: refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [Text(loading ? '加载中' : '已有内容')],
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> pull(WidgetTester tester) async {
    await tester.fling(find.byType(ListView), const Offset(0, 360), 1000);
    // 等松手、吸附和刷新回调依次完成；请求未返回时圆环会一直转。
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('短列表下拉沿用主题色，等待期间重复下拉只发起一次请求', (tester) async {
    var calls = 0;
    final gate = Completer<void>();
    Future<void> refresh() {
      calls++;
      return gate.future;
    }

    await pumpList(tester, refresh);
    final indicator = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    final palette = HomePalette.of(
      tester.element(find.byType(RefreshIndicator)),
    );
    expect(indicator.color, palette.accentFill);
    expect(indicator.backgroundColor, palette.surface);
    expect(indicator.edgeOffset, 64);
    await pull(tester);
    await pumpList(tester, refresh, loading: true);
    expect(find.text('已有内容'), findsOneWidget);
    expect(find.text('加载中'), findsNothing);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    await pull(tester);
    expect(calls, 1);
    gate.complete();
    await pumpList(tester, refresh);
    await tester.pumpAndSettle();
    expect(find.byType(RefreshProgressIndicator), findsNothing);
  });

  testWidgets('运行时切换减少动态效果保留列表滚动位置', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    Future<void> show(bool reduce) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(disableAnimations: reduce),
            child: AppRefreshIndicator(
              onRefresh: () async {},
              child: ListView.builder(
                controller: controller,
                itemExtent: 60,
                itemCount: 80,
                itemBuilder: (_, i) => Text('$i'),
              ),
            ),
          ),
        ),
      ),
    );
    await show(false);
    controller.jumpTo(650);
    await tester.pumpAndSettle();
    final position = controller.position;
    await show(true);
    await tester.pumpAndSettle();
    expect(controller.position, same(position));
    expect(controller.offset, 650);
    await show(false);
    expect(controller.offset, 650);
  });

  testWidgets('高对比列表与辅助导航短剧刷新时使用同一条静态提示', (tester) async {
    final gate = Completer<void>();
    await pumpList(tester, () => gate.future, highContrast: true);
    await pull(tester);
    expect(find.byType(StaticRefreshHint), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(StaticRefreshHint), findsNothing);

    final distance = ValueNotifier<double>(0);
    addTearDown(distance.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(accessibleNavigation: true),
          child: DramaPullRefreshHint(distance: distance, refreshing: true),
        ),
      ),
    );
    expect(find.text('正在刷新内容'), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
  });

  for (final eink in [true, false]) {
    testWidgets('墨水屏或减少动态效果时使用静态提示，离开页面后请求可结束 (eink=$eink)', (tester) async {
      final old = einkModeNotifier.value;
      einkModeNotifier.value = eink;
      addTearDown(() => einkModeNotifier.value = old);
      final gate = Completer<void>();
      await pumpList(tester, () => gate.future, reduceMotion: !eink);
      await pull(tester);
      expect(find.text('正在刷新内容'), findsOneWidget);
      expect(find.byType(RefreshProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      gate.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }
}
