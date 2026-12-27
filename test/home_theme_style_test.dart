import 'package:material_3_expressive/material_3_expressive.dart'
    show M3ELoadingIndicator, M3ECarousel, M3EFab;
import 'package:fqapp/widgets/home/classic_home_rank_rail.dart';
import 'package:fqapp/widgets/home/home_feed_states.dart';
import 'package:fqapp/widgets/home/classic_home_skeleton.dart';
import 'package:fqapp/widgets/home/classic_home_stream_footer.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smooth_page_indicator/smooth_page_indicator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/home_cell.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/expressive/expressive_button_group.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/home_feed_cache.dart';
import 'package:fqapp/widgets/home/classic_home_tab_bar.dart';
import 'package:fqapp/widgets/home/home_archive.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/home/home_hero.dart';
import 'package:fqapp/widgets/home/home_masthead.dart';
import 'package:fqapp/widgets/home/home_media_card.dart';
import 'package:fqapp/widgets/home/home_shelf.dart';

MediaItem _book(int index) => MediaItem(
  id: '$index',
  title: '小说 $index',
  cover: '',
  author: '作者',
  badge: '',
  ep: '',
  kind: 'book',
);

ThemeData _theme(AppThemeStyle style, {bool dark = false}) => ThemeData(
  brightness: dark ? Brightness.dark : Brightness.light,
  extensions: [AppStyleTokens.forStyle(style)],
);

Widget _switchable(ValueNotifier<AppThemeStyle> style, Widget child) =>
    ValueListenableBuilder<AppThemeStyle>(
      valueListenable: style,
      child: child,
      builder: (context, value, child) => MaterialApp(
        theme: value == AppThemeStyle.expressive
            ? AppTheme.createTheme(Brightness.light, style: value)
            : _theme(value),
        themeAnimationDuration: const Duration(milliseconds: 300),
        home: child,
      ),
    );

Finder _coverClip(Finder card) =>
    find.descendant(of: card, matching: find.byType(ClipRRect)).first;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HomeFeedCache.hiveReady = false;
  });
  tearDown(() => HomeFeedCache.hiveReady = false);

  testWidgets(
    'pressing a segment moves both edges without moving hit targets',
    (t) async {
      var choice = -1;
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.expressive,
          ),
          home: Scaffold(
            body: ExpressiveButtonGroup(
              segments: [
                for (var i = 0; i < 3; i++)
                  ExpressiveSegment(
                    key: ValueKey(i),
                    label: '$i',
                    width: 80,
                    selected: i == 0,
                    onTap: () => choice = i,
                  ),
              ],
            ),
          ),
        ),
      );
      Finder slot(int i) => find.byKey(ValueKey(i));
      Rect fill(int i) => t.getRect(
        find.descendant(of: slot(i), matching: find.byType(AnimatedContainer)),
      );
      final original = t.getRect(slot(1));
      final gesture = await t.startGesture(original.center);
      await t.pump(const Duration(milliseconds: 150));
      await t.pumpAndSettle();
      expect(fill(1).width, greaterThan(original.width));
      expect(fill(0).width, lessThan(80));
      expect(fill(2).width, lessThan(80));
      expect(t.getRect(slot(1)), original);
      await gesture.cancel();
      await t.pumpAndSettle();
      expect(fill(1), original);
      expect(choice, -1);
      await t.tap(slot(2));
      expect(choice, 2);
      await t.pump();
      await t.pump(const Duration(milliseconds: 70));
      expect(fill(2).width, greaterThan(80));
      await t.pumpAndSettle();
      expect(fill(2).width, 80);
    },
  );

  testWidgets('home morphs only in expressive with motion enabled', (t) async {
    final oldEink = einkModeNotifier.value;
    addTearDown(() => einkModeNotifier.value = oldEink);
    Future<void> mount({
      bool reduce = false,
      AppThemeStyle style = AppThemeStyle.expressive,
    }) => t.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light, style: style),
        themeAnimationDuration: Duration.zero,
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: const Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  HomeFeedLoading(),
                  ClassicHomeStreamFooter.loading(),
                  ClassicHomeSkeleton(showLoadingStatus: true),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await mount();
    await t.pump(const Duration(milliseconds: 680));
    expect(find.byType(M3ELoadingIndicator), findsNWidgets(3));
    await mount(reduce: true);
    await t.pumpAndSettle();
    expect(find.byType(M3ELoadingIndicator), findsNothing);
    expect(find.text('正在刷新内容'), findsOneWidget);
    einkModeNotifier.value = true;
    await mount();
    await t.pumpAndSettle();
    expect(find.byType(M3ELoadingIndicator), findsNothing);
    einkModeNotifier.value = false;
    await mount(style: AppThemeStyle.classic);
    expect(find.byType(CircularProgressIndicator), findsNWidgets(3));
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'expressive category and rank carousel preserve destinations after a swipe',
    (t) async {
      await t.binding.setSurfaceSize(const Size(390, 820));
      addTearDown(() => t.binding.setSurfaceSize(null));
      var categories = 0;
      final opened = <String>[];
      Future<void> mount({bool reduce = false}) => t.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.expressive,
          ),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 820),
              disableAnimations: reduce,
            ),
            child: Scaffold(
              body: Column(
                children: [
                  HomeHero(onSearch: () {}, onCategory: () => categories++),
                  ClassicHomeRankRail(
                    title: '榜单',
                    names: const ['热门', '完本'],
                    selectedIndex: 0,
                    books: [for (var i = 1; i <= 10; i++) _book(i)],
                    loading: false,
                    onSelect: (_) {},
                    onOpen: (item) => opened.add(item.id),
                    onMore: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await mount();
      await t.pumpAndSettle();
      expect(find.byType(M3EFab), findsOneWidget);
      await t.tap(find.byKey(const Key('home_category_button')));
      await t.pumpAndSettle();
      expect(categories, 1);
      final rail = find.byType(M3ECarousel);
      expect(rail, findsOneWidget);
      // The carousel handles input above the artwork.
      await t.tapAt(t.getCenter(find.text('小说 1')));
      await t.pumpAndSettle();
      expect(opened, ['1']);
      await t.drag(rail, const Offset(-240, 0));
      await t.pumpAndSettle();
      expect(
        t
            .widget<AnimatedSmoothIndicator>(
              find.byType(AnimatedSmoothIndicator),
            )
            .activeIndex,
        greaterThan(0),
      );
      final viewport = t.getRect(rail).deflate(12);
      final next = find
          .textContaining('小说 ')
          .evaluate()
          .firstWhere(
            (element) =>
                viewport.contains(t.getCenter(find.byWidget(element.widget))),
          );
      final id = (next.widget as Text).data!.split(' ').last;
      expect(id, isNot('1'));
      await t.tapAt(t.getCenter(find.byWidget(next.widget)));
      await t.pumpAndSettle();
      expect(opened, ['1', id]);
      await mount(reduce: true);
      await t.pumpAndSettle();
      expect(rail, findsNothing);
      expect(find.byKey(const Key('classic_home_rank_rail')), findsOneWidget);
    },
  );

  test('archive defaults and OLED/e-ink priority remain unchanged', () {
    expect(const HomePalette(false).canvas, const Color(0xFFF4F3EF));
    expect(const HomePalette(false).surface, const Color(0xFFFDFCFA));
    expect(const HomePalette(true).canvas, const Color(0xFF191919));
    expect(const HomePalette(true).surface, const Color(0xFF242424));
    for (final style in AppThemeStyle.values) {
      final oled = HomePalette(true, oled: true, style: style);
      expect(oled.canvas, Colors.black);
      expect(oled.surface, const Color(0xFF0C0C0E));
      final eink = HomePalette(true, oled: true, eink: true, style: style);
      expect(eink.canvas, Colors.white);
      expect(eink.surface, Colors.white);
      expect(eink.ink, Colors.black);
      expect(eink.line, Colors.black);
      expect(
        HomePalette(false, oled: true, style: style).canvas,
        HomePalette(false, style: style).canvas,
      );
    }
  });

  testWidgets('classic palette matches f329399 light and dark colours', (
    tester,
  ) async {
    for (final dark in [false, true]) {
      late HomePalette palette;
      await tester.pumpWidget(
        MaterialApp(
          theme: _theme(AppThemeStyle.classic, dark: dark),
          themeAnimationDuration: Duration.zero,
          home: Builder(
            builder: (context) {
              palette = HomePalette.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(palette.style, AppThemeStyle.classic);
      expect(palette.canvas, Color(dark ? 0xFF151517 : 0xFFF6F6F6));
      expect(palette.surface, Color(dark ? 0xFF242427 : 0xFFFFFFFF));
      expect(palette.ink, Color(dark ? 0xFFF5F1EB : 0xFF262522));
      expect(palette.muted, Color(dark ? 0xFFA7A39E : 0xFF706C66));
      expect(palette.grid, Colors.transparent);
    }
  });

  for (final scale in [1.0, 1.8]) {
    testWidgets('card geometry matches each style at scale $scale', (
      tester,
    ) async {
      final heights = <AppThemeStyle, double>{};
      for (final style in AppThemeStyle.values) {
        final classic = style != AppThemeStyle.archive;
        late double extent;
        await tester.pumpWidget(
          MaterialApp(
            theme: _theme(style),
            themeAnimationDuration: Duration.zero,
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: Center(
                    child: Builder(
                      builder: (context) {
                        extent = homeCardExtent(
                          context,
                          120,
                          TextScaler.linear(scale),
                        );
                        return SizedBox(
                          width: 120,
                          child: HomeMediaCard(
                            item: _book(1),
                            onTap: () {},
                            coverWidth: 120,
                            titleSize: classic ? 15 : homeCardTitleSize,
                            radius: classic
                                ? 12
                                : AppStyleTokens.of(context).coverRadius,
                            archiveCode: 'NOV-00001',
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final card = find.byType(HomeMediaCard);
        final clip = tester.widget<ClipRRect>(_coverClip(card));
        expect(clip.borderRadius, BorderRadius.circular(classic ? 12 : 3));
        expect(find.text('NOV-00001'), classic ? findsNothing : findsOneWidget);
        expect(find.text('作者'), findsOneWidget);
        final height = tester.getSize(card).height;
        heights[style] = height;
        expect(extent - height, closeTo(2, 1.1));
        if (classic) {
          final titleTop = tester.getTopLeft(find.text('小说 1')).dy;
          final metaTop = tester.getTopLeft(find.text('作者')).dy;
          expect(metaTop - titleTop, closeTo(15 * scale * 1.35 * 2 + 4, .01));
          expect(tester.widget<Text>(find.text('小说 1')).style!.fontSize, 15);
        }
        expect(tester.takeException(), isNull);
      }
      expect(
        heights[AppThemeStyle.archive]! - heights[AppThemeStyle.classic]!,
        closeTo(
          3 +
              homeCardCodeSize * scale * 1.35 -
              (15 - homeCardTitleSize) * scale * 1.35 * 2,
          1.1,
        ),
      );
    });
  }

  for (final blocks in [false, true]) {
    testWidgets(
      '${blocks ? 'block' : 'fallback'} cached feed switches in place without reload',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final style = ValueNotifier(AppThemeStyle.archive);
        final scroll = ScrollController();
        addTearDown(style.dispose);
        addTearDown(scroll.dispose);
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        final books = [for (var i = 1; i <= 40; i++) _book(i)];
        var loads = 0;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              homeProvider.overrideWith(
                () => HomeNotifier(
                  usesLocalTabs: true,
                  homepageLoader:
                      ({
                        int tabType = 2,
                        int offset = 0,
                        String? sessionId,
                      }) async {
                        loads++;
                        return HomepagePage(
                          items: books,
                          cells: blocks
                              ? [
                                  HomeCell(
                                    showType: 385,
                                    name: '',
                                    id: '',
                                    style: const {},
                                    items: books,
                                    children: const [],
                                  ),
                                ]
                              : const [],
                          nextOffset: null,
                          sessionId: null,
                        );
                      },
                  searchLoader: (query, {int page = 1}) async => const [],
                ),
              ),
            ],
            child: _switchable(style, HomePage(scrollController: scroll)),
          ),
        );
        await tester.pumpAndSettle();
        final pageState = tester.state(find.byType(HomePage));
        final container = ProviderScope.containerOf(
          tester.element(find.byType(HomePage)),
        );
        final notifier = container.read(homeProvider.notifier);
        final feedState = container.read(homeProvider);
        SliverGrid grid() => tester.widget<SliverGrid>(find.byType(SliverGrid));
        SliverGridDelegateWithFixedCrossAxisCount geometry() =>
            grid().gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
        final archiveExtent = geometry().mainAxisExtent!;
        final archiveGrid = grid();
        final initialLoads = loads;
        expect(find.byType(HomeMasthead), findsOneWidget);
        expect(find.byType(HomeHero), findsNothing);
        expect(geometry().crossAxisCount, 3);
        expect(grid().delegate.estimatedChildCount, 40);
        scroll.jumpTo(100);
        await tester.pumpAndSettle();
        style.value = AppThemeStyle.classic;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 160));
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(HomePage)), same(pageState));
        expect(container.read(homeProvider.notifier), same(notifier));
        expect(container.read(homeProvider), same(feedState));
        expect(grid(), isNot(same(archiveGrid)));
        expect(scroll.offset, 100);
        expect(loads, initialLoads);
        expect(grid().delegate.estimatedChildCount, 40);
        expect(geometry().crossAxisCount, 3);
        expect(
          geometry().mainAxisExtent,
          closeTo(
            archiveExtent -
                3 -
                homeCardCodeSize * 1.35 +
                (15 - homeCardTitleSize) * 1.35 * 2,
            .01,
          ),
        );
        expect(find.byType(HomeHero), findsOneWidget);
        expect(find.byType(ClassicHomeTabBar), findsOneWidget);
        expect(find.byType(HomeMasthead), findsNothing);
        expect(find.byType(HomeSectionLabel), findsNothing);
        final cards = tester.widgetList<HomeMediaCard>(
          find.byType(HomeMediaCard),
        );
        expect(cards, isNotEmpty);
        expect(
          cards.every(
            (card) =>
                card.radius == 12 &&
                card.titleSize == 15 &&
                card.archiveCode == null,
          ),
          isTrue,
        );
        expect(
          tester
              .widget<ClipRRect>(_coverClip(find.byType(HomeMediaCard).first))
              .borderRadius,
          BorderRadius.circular(12),
        );
        expect(find.textContaining('NOV-'), findsNothing);
        style.value = AppThemeStyle.expressive;
        await tester.pumpAndSettle();
        expect(find.byType(ExpressiveButtonGroup), findsWidgets);
        expect(tester.state(find.byType(HomePage)), same(pageState));
        expect(scroll.offset, 100);
        expect(loads, initialLoads);
        expect(tester.takeException(), isNull);
        style.value = AppThemeStyle.archive;
        await tester.pumpAndSettle();
        expect(geometry().mainAxisExtent, archiveExtent);
        expect(
          tester.widget<HomeMediaCard>(find.byType(HomeMediaCard).first).radius,
          3,
        );
        expect(find.byType(HomeMasthead), findsOneWidget);
        expect(find.byType(HomeHero), findsNothing);
        expect(find.textContaining('NOV-'), findsWidgets);
        expect(scroll.offset, 100);
        expect(loads, initialLoads);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
