import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/search_discovery.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme.dart' show einkModeNotifier;
import 'package:fqapp/widgets/home/home_hero.dart';
import 'package:fqapp/widgets/home/home_chip.dart';
import 'package:fqapp/widgets/home/home_tab_bar.dart';
import 'package:fqapp/widgets/home/home_reading_row.dart';
import 'package:fqapp/widgets/search/classic_search_discovery.dart';
import 'package:fqapp/widgets/shelf/shelf_removal_notice.dart';

void main() {
  const feedback = ShelfRemovalNotice('已移出 1 本，阅读记录会保留');
  final fragments = find.byKey(const Key('shelf-bookmark-dissolve'));
  testWidgets('home tabs and shelf filters follow a theme package font', (
    tester,
  ) async {
    for (final tokens in const [
      AppStyleTokens.archive(),
      AppStyleTokens.classic(),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(fontFamily: 'PackageFont', extensions: [tokens]),
          home: Scaffold(
            body: Column(
              children: [
                HomeTabBar(selectedIndex: 0, onSelect: (_) {}),
                HomeChip(label: '全部', selected: true, onTap: () {}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final label in ['推荐', '全部']) {
        final style = DefaultTextStyle.of(
          tester.element(find.text(label)),
        ).style;
        expect(style.fontFamily, 'PackageFont');
      }
    }
  });

  Widget host(
    Widget child, {
    double width = 300,
    double scale = 1,
    bool reduce = false,
    bool contrast = false,
  }) => MaterialApp(
    theme: ThemeData(
      brightness: Brightness.dark,
      extensions: const [AppStyleTokens.minimal()],
    ),
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(
          disableAnimations: reduce,
          highContrast: contrast,
          textScaler: TextScaler.linear(scale),
        ),
        child: SizedBox(width: width, child: child),
      ),
    ),
  );

  testWidgets('search cues pause while hidden and in reduced motion', (
    tester,
  ) async {
    final hero = HomeHero(
      onSearch: () {},
      cueLoader: () async =>
          const SearchCue(words: ['第一条', '第二条'], rotateIntervalMs: 1000),
    );
    Widget page({bool visible = true, bool reduce = false}) => host(
      TickerMode(enabled: visible, child: hero),
      reduce: reduce,
    );
    await tester.pumpWidget(page(reduce: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('第一条'), findsOneWidget);
    await tester.pumpWidget(page(visible: false));
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('第一条'), findsOneWidget);
    await tester.pumpWidget(page());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 130));
    final next = tester.getRect(find.text('第二条'));
    final old = tester.getRect(find.text('第一条'));
    expect(next.top, closeTo(old.bottom, .1));
    await tester.pumpAndSettle();
    expect(find.text('第二条'), findsOneWidget);
    expect(find.text('第一条'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the bookmark dissolves once and the text stays still', (
    tester,
  ) async {
    await tester.pumpWidget(host(feedback));
    expect(fragments, findsOneWidget);
    final text = find.text(feedback.message);
    final bounds = tester.getRect(text);
    final first = tester.widget<CustomPaint>(fragments).painter!;
    await tester.pump(const Duration(milliseconds: 385));
    final middle = tester.widget<CustomPaint>(fragments).painter!;
    expect(middle.shouldRepaint(first), isTrue);
    expect(tester.getRect(text), bounds);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.getRect(text), bounds);
  });

  testWidgets(
    'accessibility modes and narrow notices keep the full text only',
    (tester) async {
      addTearDown(() => einkModeNotifier.value = false);
      for (final body in [
        host(feedback, reduce: true),
        host(feedback, contrast: true),
        host(feedback, width: 184, scale: 1.6),
      ]) {
        await tester.pumpWidget(body);
        expect(fragments, findsNothing);
        expect(find.text(feedback.message), findsOneWidget);
      }
      einkModeNotifier.value = true;
      await tester.pumpWidget(host(feedback));
      expect(fragments, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'continue row keeps one stable title and dismiss target through the reveal',
    (tester) async {
      var opened = 0;
      var dismissed = 0;
      final row = HomeContinueRow(
        now: ReadingNow(
          item: MediaItem(
            id: 'a',
            title: '很长的书名和一个同样很长的副标题',
            cover: '',
            author: '作者',
            badge: '',
            ep: '',
            kind: 'book',
          ),
          verb: '继续阅读',
          detail: '第二章',
          progress: .25,
        ),
        onOpen: () => opened++,
        onDismiss: () => dismissed++,
      );
      await tester.pumpWidget(host(row, width: 280, scale: 1.6));
      final title = find.text(row.now.item.title);
      final bounds = tester.getRect(title);
      final close = find.byTooltip('隐藏继续阅读');
      expect(tester.getSize(close).width, greaterThanOrEqualTo(44));
      await tester.pump(const Duration(milliseconds: 130));
      expect(tester.getRect(title), bounds);
      await tester.tap(close);
      expect(dismissed, 1);
      expect(opened, 0);
      await tester.pumpAndSettle();
      expect(tester.getRect(title), bounds);
      await tester.pumpWidget(
        host(row, width: 280, scale: 1.6, contrast: true),
      );
      expect(tester.getRect(title), bounds);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'long history keeps a separate delete target on a narrow layout',
    (tester) async {
      const query = '非常长的一条搜索记录用来检查窄屏和大字号';
      String? searched;
      String? removed;
      await tester.pumpWidget(
        host(
          ClassicSearchDiscoveryView(
            hot: const HotSearch(entries: []),
            history: const [query],
            historyLoading: false,
            filter: '',
            onSearch: (value) => searched = value,
            onClearHistory: () {},
            onRemoveHistory: (value) => removed = value,
          ),
          width: 266,
          scale: 1.65,
        ),
      );
      final delete = find.byTooltip('删除 $query');
      expect(tester.getSize(delete), const Size.square(44));
      await tester.tap(delete);
      expect(searched, isNull);
      expect(removed, query);
      await tester.tap(find.text(query));
      expect(searched, query);
      expect(tester.takeException(), isNull);
    },
  );
}
