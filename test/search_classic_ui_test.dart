import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/rendering.dart';
import 'package:material_3_expressive/material_3_expressive.dart'
    show M3ESearchBar, M3EButtonGroup;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/author_profile.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/search_discovery.dart';
import 'package:fqapp/pages/author_page.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/search_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/services/search_history_store.dart';
import 'package:fqapp/widgets/home/home_hero.dart';
import 'package:fqapp/widgets/home/home_media_card.dart';
import 'package:fqapp/widgets/search/classic_search_content_toolbar.dart';
import 'package:fqapp/widgets/search/classic_search_result_row.dart';
import 'package:fqapp/widgets/search/classic_search_scope_bar.dart';
import 'package:fqapp/widgets/search/search_author_tile.dart';
import 'package:fqapp/widgets/search/expressive_search.dart';
import 'package:fqapp/widgets/search/search_media_tile.dart';
import 'package:fqapp/widgets/search/search_score_filter.dart';
import 'package:fqapp/widgets/wenku/book_collection_layout.dart';

import 'support/app_ui_host.dart';
import 'support/search_finders.dart';

/// 经典主题的搜索页。
///
/// 这里只验证展示分支与当前业务 State 的连接：关键词/ID、番茄/书旗、分类、
/// 分页/取消、评分、列表/网格、样式来回切换和详情入口。档案主题的原有断言
/// 仍在 search_*_test.dart 里跑，本文件末尾另加一条 archive 回归。
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BookOpenPreferences.instance.resetForTest();
    PluginManager.instance.resetForTest();
    LegadoSourceStore.instance.resetForTest();
  });
  tearDown(() {
    PluginManager.instance.resetForTest();
    LegadoSourceStore.instance.resetForTest();
  });

  testWidgets(
    'M3 narrow dark search keeps loading and empty states accessible',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 520);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final pending = Completer<List<SearchTab>>();
      await t.pumpWidget(
        AppUiHost(
          store: _store(AppThemeStyle.expressive),
          brightness: Brightness.dark,
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.5)),
              child: SearchPage(
                initialQuery: '试读',
                searchLoader: (query, {required tabType, required offset}) =>
                    pending.future,
              ),
            ),
          ),
        ),
      );
      await t.pump();
      expect(find.byType(DetailedSearchSkeleton), findsWidgets);
      pending.complete([
        SearchTab(title: '综合', items: const [], hasMore: false),
      ]);
      await t.pumpAndSettle();
      expect(find.byType(DetailedSearchSkeleton), findsNothing);
      expect(find.text('试试其他书名、作者或书源'), findsOneWidget);
      await t.tap(find.byKey(const Key('search-filter-toggle')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('search-filter-panel')), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'M3 inline retry replaces the failed query with a detailed cover',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 780);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      var requests = 0;
      await t.pumpWidget(
        _host(
          AppThemeStyle.expressive,
          SearchPage(
            initialQuery: '山海',
            searchLoader: _loader((query, {required tabType, required offset}) {
              if (++requests == 1) throw Exception('网络错误');
              return [
                SearchTab(
                  title: '综合',
                  items: [_item('12', '山海集')],
                  hasMore: false,
                ),
              ];
            }),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('加载失败，点击重试'));
      await t.pumpAndSettle();
      expect(requests, 2);
      expect(
        find.descendant(
          of: find.byType(DetailedSearchResult),
          matching: find.byType(Hero),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('Expressive search uses the existing query and filter pipeline', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _host(
        AppThemeStyle.expressive,
        SearchPage(
          initialQuery: '海',
          searchLoader: _loader(
            (query, {required tabType, required offset}) => [
              SearchTab(
                title: '综合',
                items: [
                  _item('a', '高分', score: 9.4),
                  _item('b', '普通', score: 7.1),
                ],
                hasMore: false,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(M3ESearchBar), findsOneWidget);
    expect(tester.getSize(find.byType(M3ESearchBar)).height, 48);
    expect(find.byKey(const Key('search-source-menu')), findsOneWidget);
    expect(find.byType(DetailedSearchResult), findsNWidgets(2));
    await tester.tap(find.byKey(const Key('search-filter-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('8 分及以上').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(M3EButtonGroup), findsNWidgets(3));
    expect(find.byType(DetailedSearchResult), findsOneWidget);
    await tester.tap(find.byKey(const Key('search-filter-reset')));
    await tester.pumpAndSettle();
    expect(find.byType(DetailedSearchResult), findsNWidgets(2));
    final input = find.descendant(
      of: find.byType(M3ESearchBar),
      matching: find.byType(EditableText),
    );
    await tester.tap(input);
    await tester.pumpAndSettle();
    await tester.enterText(input, '山海');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(input).controller.text, '山海');
    expect(find.byType(DetailedSearchResult), findsNWidgets(2));
  });

  testWidgets('M3 更多书源带回输入中的关键词并保留首页书源', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 800);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    const source = LegadoBookSource(
      bookSourceUrl: 'https://home.example.test',
      bookSourceName: '首页社区源',
    );
    final store = LegadoSourceStore.instance;
    await store.upsertAll(const [source]);
    await store.setActiveSource(source.sourceId);
    final observer = _SearchRouteObserver();
    await t.pumpWidget(
      _host(
        AppThemeStyle.expressive,
        Navigator(
          observers: [observer],
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => SearchPage(
              fromAggregate: true,
              initialQuery: '旧关键词',
              searchLoader: _loader(
                (query, {required tabType, required offset}) => const [],
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byType(EditableText), '  雾港夜航  ');
    await t.tap(find.byKey(const Key('search-source-menu')));
    await t.pumpAndSettle();
    await t.tap(find.text('更多书源'));
    await t.pumpAndSettle();
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, '内置默认（番茄）'),
        matching: find.text('当前'),
      ),
      findsOneWidget,
    );

    // 只检查路由参数，避免挂载聚合页后发起真实的多书源搜索。
    final context = t.element(find.byType(SearchPage));
    await t.tap(find.text('聚合搜索'));
    await t.idle();
    final page = (observer.lastRoute! as MaterialPageRoute).builder(context);
    expect(page, isA<LegadoSearchPage>());
    expect((page as LegadoSearchPage).initialQuery, '雾港夜航');
    expect(store.activeSourceUrl, source.sourceId);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('从更多书源进入聚合搜索清空历史后，返回内置搜索不再显示旧记录', (t) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 800);
    addTearDown(t.view.reset);
    final history = SearchHistoryStore.instance;
    await history.add('雾港');
    await t.pumpWidget(
      _host(
        AppThemeStyle.expressive,
        SearchPage(
          searchLoader: _loader(
            (query, {required tabType, required offset}) => const [],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byTooltip('删除 雾港'), findsOneWidget);
    await t.tap(find.byKey(const Key('search-source-menu')));
    await t.pumpAndSettle();
    await t.tap(find.text('更多书源'));
    await t.pumpAndSettle();
    await t.tap(find.text('聚合搜索'));
    await t.pumpAndSettle();
    expect(find.byType(LegadoSearchPage), findsOneWidget);
    await t.tap(find.byTooltip('清空最近搜索'));
    await t.pumpAndSettle();
    await t.tap(find.text('清空'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('返回'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('search-source-menu')), findsOneWidget);
    expect(find.byTooltip('删除 雾港'), findsNothing);
    expect(find.text('雾港'), findsNothing);
    expect(await history.load(), isEmpty);
  });

  testWidgets(
    'M3 discovery moves source selection into the field and keeps history actions',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(393, 852);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final history = _MemoryHistory(['雾港', '长安']);
      await t.pumpWidget(
        _host(
          AppThemeStyle.expressive,
          SearchPage(
            historyStore: history,
            hotSearchLoader: () async => const HotSearch(
              entries: [
                HotSearchEntry(title: '热搜词', badge: '新', hotValue: '67万'),
              ],
            ),
            searchLoader: _loader(
              (query, {required tabType, required offset}) => [
                SearchTab(
                  title: '综合',
                  items: [_item('1', '雾港夜航')],
                  hasMore: false,
                ),
              ],
            ),
            shuqiSearchLoader: (_) async => _shuqiPayload('书旗作品'),
          ),
        ),
      );
      await t.pumpAndSettle();
      final source = find.byKey(const Key('search-source-menu'));
      final filters = find.byKey(const Key('search-filter-toggle'));
      final layout = find.byKey(const Key('search-layout-toggle'));
      expect(filters, findsNothing);
      expect(layout, findsNothing);
      expect(
        find.byKey(const ValueKey('search-tab-听书')).hitTestable(),
        findsOneWidget,
      );
      await t.tap(find.byTooltip('删除 长安'));
      await t.pumpAndSettle();
      expect(history.items, ['雾港']);
      await t.tap(source);
      await t.pumpAndSettle();
      expect(find.text('更多书源'), findsOneWidget);
      await t.tap(find.text('书旗'));
      await t.pumpAndSettle();
      expect(find.text('热搜榜'), findsNothing);
      await t.tap(find.text('雾港'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<DetailedSearchResult>(find.byType(DetailedSearchResult))
            .item
            .title,
        '书旗作品',
      );
      await t.tap(source);
      await t.pumpAndSettle();
      await t.tap(find.text('番茄'));
      await t.pumpAndSettle();
      expect(filters, findsOneWidget);
      expect(
        t
            .widget<DetailedSearchResult>(find.byType(DetailedSearchResult))
            .item
            .title,
        '雾港夜航',
      );
      await t.tap(find.byTooltip('清空'));
      await t.pumpAndSettle();
      expect(find.text('热搜词'), findsOneWidget);
      expect(filters, findsNothing);
      await t.tap(find.text('热搜词'));
      await t.pumpAndSettle();
      expect(layout, findsOneWidget);
    },
  );

  testWidgets(
    'M3 cycles detailed, grid and text layouts without replacing legacy preference',
    (t) async {
      SharedPreferences.setMockInitialValues({'search_list_view': false});
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 800);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      var requests = 0;
      Widget page(int id) => _host(
        AppThemeStyle.expressive,
        SearchPage(
          key: ValueKey(id),
          initialQuery: '雾港',
          searchLoader: _loader((q, {required tabType, required offset}) {
            requests++;
            return [
              SearchTab(
                title: '综合',
                items: [
                  _item(
                    '1',
                    '迷雾港湾',
                    score: 9.2,
                    wordNumber: 187000,
                    creationStatus: 0,
                  ).copyWith(intro: '一座港湾', categories: ['治愈']),
                ],
                hasMore: false,
              ),
            ];
          }),
        ),
      );
      await t.pumpWidget(page(0));
      await t.pumpAndSettle();
      final toggle = find.byKey(const Key('search-layout-toggle'));
      expect(find.byType(HomeMediaCard), findsOneWidget);
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(find.byType(ClassicSearchResultRow), findsOneWidget);
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(find.byType(DetailedSearchResult), findsOneWidget);
      expect(find.text('9.2'), findsOneWidget);
      expect(find.text('一座港湾'), findsOneWidget);
      expect(find.text('治愈'), findsOneWidget);
      expect(find.textContaining('18.7万字'), findsOneWidget);
      expect(requests, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('search_list_view'), false);
      await t.pumpWidget(page(1));
      await t.pumpAndSettle();
      expect(find.byType(DetailedSearchResult), findsOneWidget);
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(find.byType(HomeMediaCard), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('classic search renders the old chrome and list/grid', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: '测试',
          searchLoader: _loader((query, {required tabType, required offset}) {
            return [
              SearchTab(
                title: '综合',
                items: [_item('one', '第一本'), _item('two', '第二本')],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ClassicSearchScopeBar), findsOneWidget);
    expect(find.byKey(const Key('search-input')), findsOneWidget);
    final searchBar = find.byKey(const ValueKey('expanded-search-bar'));
    expect(tester.getSize(searchBar).height, HomeHero.searchBarHeight);
    expect(find.byType(ClassicSearchContentToolbar), findsOneWidget);
    expect(find.byType(HomeMediaCard), findsNWidgets(2));
    expect(find.byType(ClassicSearchResultRow), findsNothing);

    await tester.tap(find.byKey(const Key('search-layout-toggle')));
    await tester.pumpAndSettle();

    expect(find.byType(HomeMediaCard), findsNothing);
    expect(find.byType(ClassicSearchResultRow), findsNWidgets(2));
    expect(
      (await SharedPreferences.getInstance()).getBool('search_list_view'),
      isTrue,
    );

    // Reopening the page remembers the user's list choice.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: '测试',
          searchLoader: _loader((query, {required tabType, required offset}) {
            return [
              SearchTab(
                title: '综合',
                items: [_item('one', '第一本'), _item('two', '第二本')],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ClassicSearchResultRow), findsNWidgets(2));
    expect(find.byType(HomeMediaCard), findsNothing);

    await tester.tap(find.byTooltip('清空'));
    await tester.pumpAndSettle();
    expect(tester.getSize(searchBar).height, HomeHero.searchBarHeight);
  });

  testWidgets(
    'classic search embeds the compact default source switcher inside the search bar and collapses filters initially',
    (tester) async {
      await tester.pumpWidget(
        _host(
          AppThemeStyle.classic,
          SearchPage(
            searchLoader: _loader(
              (query, {required tabType, required offset}) => const [],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final source = find.byKey(const Key('home_source_switcher_button'));
      final searchBar = find.byKey(const ValueKey('expanded-search-bar'));
      expect(source, findsOneWidget);
      expect(find.text('默认书源'), findsNothing);
      expect(find.descendant(of: searchBar, matching: source), findsOneWidget);
      expect(
        find.descendant(
          of: source,
          matching: find.byIcon(LucideIcons.book_open),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: source,
          matching: find.byIcon(LucideIcons.chevron_down),
        ),
        findsOneWidget,
      );

      final sourceRect = tester.getRect(source);
      final searchRect = tester.getRect(searchBar);
      expect(sourceRect.left, greaterThanOrEqualTo(searchRect.left));
      expect(sourceRect.right, lessThan(searchRect.right));
      expect(sourceRect.center.dy, closeTo(searchRect.center.dy, 0.5));
      expect(searchRect.height, HomeHero.searchBarHeight);
      final searchDecoration =
          tester.widget<Container>(searchBar).decoration! as BoxDecoration;
      final border = searchDecoration.border! as Border;
      expect(border.top.width, 0.8);

      // 初始页默认收起评分/状态/字数筛选，只保留合并的「筛选」入口与视图切换。
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byKey(const Key('search-filter-toggle')), findsOneWidget);
      expect(find.byKey(const Key('search-filter-panel')), findsNothing);
      expect(find.text('评分不限'), findsNothing);
      expect(find.text('状态不限'), findsNothing);
      expect(find.text('字数不限'), findsNothing);
      expect(find.byKey(const Key('search-layout-toggle')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'choosing a Legado source from classic search replaces the page and keeps the query',
    (tester) async {
      const source = LegadoBookSource(
        bookSourceUrl: 'https://search.example.test',
        bookSourceName: '社区搜索源',
        enabled: true,
      );
      await LegadoSourceStore.instance.upsertAll(const [source]);
      await tester.pumpWidget(
        _host(
          AppThemeStyle.classic,
          SearchPage(
            initialQuery: '测试',
            searchLoader: _loader(
              (query, {required tabType, required offset}) => [
                SearchTab(
                  title: '综合',
                  items: [_item('one', '第一本')],
                  hasMore: false,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('home_source_switcher_button')));
      await tester.pumpAndSettle();
      expect(find.text('切换书源'), findsOneWidget);
      await tester.tap(find.text('社区搜索源'));
      await tester.pumpAndSettle();

      expect(find.byType(LegadoSearchPage), findsOneWidget);
      final input = tester.widget<TextField>(
        find.byKey(const Key('search-input')),
      );
      expect(input.controller!.text, '测试');
      expect(
        Navigator.of(tester.element(find.byType(LegadoSearchPage))).canPop(),
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow classic search constrains a long active source name beside the back button',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      const sourceName = '这是一个非常非常长的社区书源名称';
      const sourceUrl = 'https://search.example.test/long-name';
      await LegadoSourceStore.instance.upsertAll(const [
        LegadoBookSource(
          bookSourceUrl: sourceUrl,
          bookSourceName: sourceName,
          enabled: true,
        ),
      ]);
      await LegadoSourceStore.instance.setActiveSource(sourceUrl);

      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppUiHost(
          store: _store(AppThemeStyle.classic),
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('搜索入口')),
        ),
      );
      navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => SearchPage(
            searchLoader: _loader(
              (query, {required tabType, required offset}) => const [],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final source = find.byKey(const Key('home_source_switcher_button'));
      final searchBar = find.byKey(const ValueKey('expanded-search-bar'));
      expect(find.byType(BackButton), findsOneWidget);
      expect(source, findsOneWidget);
      expect(tester.getSize(source).width, lessThanOrEqualTo(90));
      final sourceLabel = find.text(sourceName);
      expect(
        tester.renderObject<RenderParagraph>(sourceLabel).didExceedMaxLines,
        isTrue,
      );
      expect(searchBar, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('classic search shows author results in both layouts', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: '菜鸟卫',
          searchLoader: _loader((query, {required tabType, required offset}) {
            return [
              SearchTab(
                title: '综合',
                items: [_item('book-1', '普通作品')],
                authors: const [
                  SearchAuthor(
                    id: '3883065818228779',
                    name: '菜鸟卫',
                    representativeWorkTitle: '剧透铠甲：传奇抗压王李昊天',
                    level: '作家Lv.4',
                  ),
                ],
                hasMore: false,
              ),
            ];
          }),
          authorLoader: (authorId) async => const AuthorProfile(
            id: '3883065818228779',
            name: '菜鸟卫',
            level: '作家Lv.4',
            works: [
              AuthorWork(id: '7451956009628601369', title: '剧透铠甲：传奇抗压王李昊天'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SearchAuthorTile), findsOneWidget);
    expect(find.byType(HomeMediaCard), findsOneWidget);
    expect(find.text('代表作《剧透铠甲：传奇抗压王李昊天》'), findsOneWidget);

    await tester.tap(find.byKey(const Key('search-layout-toggle')));
    await tester.pumpAndSettle();
    expect(find.byType(SearchAuthorTile), findsOneWidget);
    expect(find.byType(ClassicSearchResultRow), findsOneWidget);

    await tester.tap(find.byType(SearchAuthorTile));
    await tester.pumpAndSettle();
    expect(find.byType(AuthorPage), findsOneWidget);
    expect(find.text('剧透铠甲：传奇抗压王李昊天'), findsOneWidget);
  });

  testWidgets(
    'novel tab keeps the matching author without refetching general',
    (tester) async {
      final calls = <int>[];
      await tester.pumpWidget(
        _host(
          AppThemeStyle.classic,
          SearchPage(
            initialQuery: '菜鸟卫',
            shuqiSearchLoader: (_) async => _shuqiPayload('书旗作品'),
            searchLoader: _loader((query, {required tabType, required offset}) {
              calls.add(tabType);
              return [
                SearchTab(
                  title: tabType == 1 ? '综合' : '书籍',
                  items: [_item('book', '普通作品')],
                  authors: tabType == 1
                      ? const [SearchAuthor(id: 'a', name: '菜鸟卫')]
                      : const [],
                  hasMore: false,
                ),
              ];
            }),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(searchSegment('小说'));
      await tester.pumpAndSettle();
      expect(find.byType(SearchAuthorTile), findsOneWidget);
      expect(calls, [1, 3]);
      await tester.tap(find.byKey(const Key('search-shuqi-source')));
      await tester.pumpAndSettle();
      expect(find.text('书旗作品'), findsOneWidget);
      expect(find.byType(SearchAuthorTile), findsNothing);
      expect(calls, [1, 3]);
      await tester.tap(find.byKey(const Key('search-source-fanqie')));
      await tester.pumpAndSettle();
      expect(find.byType(SearchAuthorTile), findsOneWidget);
      expect(calls, [1, 3, 3]);
    },
  );

  testWidgets('switching style keeps the query, results and request count', (
    tester,
  ) async {
    final store = _store(AppThemeStyle.classic);
    final requests = <String>[];
    await tester.pumpWidget(
      _hostStore(
        store,
        SearchPage(
          initialQuery: '旧词',
          searchLoader: _loader((query, {required tabType, required offset}) {
            requests.add(query);
            return [
              SearchTab(
                title: '综合',
                items: [_item(query, '$query 作品')],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, ['旧词']);

    await tester.enterText(find.byKey(const Key('search-input')), '新词');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(requests, ['旧词', '新词']);
    expect(find.text('新词 作品'), findsOneWidget);
    expect(find.byType(HomeMediaCard), findsOneWidget);

    await store.select(AppThemeStyle.archive);
    await tester.pumpAndSettle();
    expect(find.byType(ClassicSearchScopeBar), findsNothing);
    expect(find.byType(BookCollectionView), findsOneWidget);
    expect(find.text('新词 作品'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '新词',
    );

    await store.select(AppThemeStyle.classic);
    await tester.pumpAndSettle();
    expect(find.byType(ClassicSearchScopeBar), findsOneWidget);
    expect(find.byType(HomeMediaCard), findsOneWidget);
    expect(find.text('新词 作品'), findsOneWidget);
    expect(requests, ['旧词', '新词'], reason: '换样式不重发请求');
  });

  testWidgets('classic categories and the source switch reuse one state', (
    tester,
  ) async {
    final requests = <(String, int, int)>[];
    final shuqiCalls = <String>[];
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: '测试',
          searchLoader: _loader((query, {required tabType, required offset}) {
            requests.add((query, tabType, offset));
            return [
              SearchTab(
                title: tabType == 3 ? '书籍' : '综合',
                items: [_item('$tabType-$offset', '$tabType 分类作品')],
                hasMore: false,
              ),
            ];
          }),
          shuqiSearchLoader: (query) async {
            shuqiCalls.add(query);
            return _shuqiPayload('书旗作品');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, [('测试', 1, 0)]);

    await tester.tap(searchSegment('小说'));
    await tester.pumpAndSettle();
    expect(requests.last, ('测试', 3, 0));
    expect(find.text('3 分类作品'), findsOneWidget);

    const fanqie = Key('search-source-fanqie');
    const shuqi = Key('search-shuqi-source');
    BoxDecoration sourcePill(Key key) =>
        tester
                .widget<Container>(
                  find.descendant(
                    of: find.byKey(key),
                    matching: find.byType(Container),
                  ),
                )
                .decoration!
            as BoxDecoration;

    expect(sourcePill(fanqie).boxShadow, isNull);
    await tester.tap(find.byKey(shuqi));
    await tester.pumpAndSettle();
    expect(sourcePill(shuqi).boxShadow, isNull);
    expect(shuqiCalls, ['测试']);
    expect(find.text('书旗作品'), findsOneWidget);
    expect(find.text('书旗来源暂不提供评分'), findsOneWidget);
    expect(requests, hasLength(2), reason: '书旗不请求番茄分类');

    await tester.tap(find.byKey(fanqie));
    await tester.pumpAndSettle();
    expect(shuqiCalls, ['测试']);
    expect(requests.last, ('测试', 3, 0));
    expect(find.text('3 分类作品'), findsOneWidget);
  });

  testWidgets('classic rating filter only filters loaded results', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: '评分',
          searchLoader: _loader((query, {required tabType, required offset}) {
            return [
              SearchTab(
                title: '综合',
                items: [
                  _item('low', '低分作品', score: 8.2),
                  _item('high', '高分作品', score: 9.3),
                ],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('低分作品'), findsOneWidget);
    expect(find.text('高分作品'), findsOneWidget);

    await _selectClassicScore(tester, '9 分及以上');
    expect(find.text('低分作品'), findsNothing);
    expect(find.text('高分作品'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getDouble('search_minimum_score'),
      9,
    );

    await _selectClassicScore(tester, '评分不限');
    expect(find.text('低分作品'), findsOneWidget);
    expect(find.text('高分作品'), findsOneWidget);
  });

  testWidgets('classic ID lookup keeps the hint and keyword fallback', (
    tester,
  ) async {
    final ids = <String>[];
    final keywords = <String>[];
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: 'ID: 1984',
          idSearchLoader: (id) async {
            ids.add(id);
            return _item(id, 'ID 作品');
          },
          searchLoader: _loader((query, {required tabType, required offset}) {
            keywords.add(query);
            return [
              SearchTab(
                title: '综合',
                items: [_item('other', '关键词作品')],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(ids, ['1984']);
    expect(keywords, isEmpty);
    expect(find.text('按作品 ID 查找'), findsOneWidget);
    expect(find.text('ID 作品'), findsOneWidget);

    await tester.tap(find.text('按关键词搜索'));
    await tester.pumpAndSettle();
    expect(keywords, isNotEmpty);
    expect(find.text('关键词作品'), findsOneWidget);
    expect(find.text('按作品 ID 查找'), findsNothing);
  });

  testWidgets('classic pagination merges pages at the real cursor', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final offsets = <int>[];
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: '分页',
          searchLoader: _loader((query, {required tabType, required offset}) {
            offsets.add(offset);
            return [
              SearchTab(
                title: '综合',
                items: [_item('p$offset', offset == 0 ? '第一页' : '第二页')],
                hasMore: offset == 0,
                nextOffset: offset == 0 ? 14 : 0,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(offsets, [0, 14]);
    expect(find.text('第一页'), findsOneWidget);
    expect(find.text('第二页'), findsOneWidget);
    expect(find.text('没有更多了'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
  });

  testWidgets('a new query ignores a late classic page', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final stale = Completer<List<SearchTab>>();
    final requests = <(String, int)>[];
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: '旧',
          searchLoader:
              (query, {required int tabType, required int offset}) async {
                requests.add((query, offset));
                if (query == '旧' && offset == 0) {
                  return [
                    SearchTab(
                      title: '综合',
                      items: [_item('old', '旧查询作品')],
                      hasMore: true,
                      nextOffset: 14,
                    ),
                  ];
                }
                if (query == '旧') return stale.future;
                return [
                  SearchTab(
                    title: '综合',
                    items: [_item('new', '新词作品')],
                    hasMore: false,
                  ),
                ];
              },
        ),
      ),
    );
    // 第 2 页一直未返回，加载圈会持续动画，不能等 pumpAndSettle。
    for (var i = 0; i < 5 && requests.length < 2; i++) {
      await tester.pump();
    }
    expect(requests, [('旧', 0), ('旧', 14)]);
    await tester.enterText(find.byKey(const Key('search-input')), '新词');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('新词作品'), findsOneWidget);

    stale.complete([
      SearchTab(
        title: '综合',
        items: [_item('stale', '过期作品')],
        hasMore: true,
        nextOffset: 27,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('过期作品'), findsNothing);
    expect(find.text('新词作品'), findsOneWidget);
    expect(find.text('加载失败，点击重试'), findsNothing);
  });

  testWidgets('classic discovery keeps history, hot words and suggestions', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'search_history_v1': ['修仙', '夜行司'],
    });
    final queries = <String>[];
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          historyStore: _MemoryHistory(['修仙', '夜行司']),
          suggestLoader: (query) async => const [
            SearchSuggestion(text: '修仙小说'),
          ],
          hotSearchLoader: () async => const HotSearch(
            entries: [
              HotSearchEntry(title: '热搜词', badge: '巅峰榜'),
              HotSearchEntry(title: '第二条热搜'),
            ],
          ),
          searchLoader: _loader((query, {required tabType, required offset}) {
            queries.add(query);
            return [
              SearchTab(
                title: '综合',
                items: [_item(query, '$query 作品')],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('搜索历史'), findsOneWidget);
    expect(find.text('热搜榜'), findsOneWidget);
    expect(find.byKey(const ValueKey('search_history_修仙')), findsOneWidget);
    expect(find.byKey(const ValueKey('search_hot_热搜词')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('search-input')), '修');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('search_suggestions')), findsOneWidget);
    expect(find.text('热搜榜'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('search_suggestion_修仙小说')));
    await tester.pumpAndSettle();
    expect(queries, ['修仙小说']);
    expect(find.text('修仙小说 作品'), findsOneWidget);

    await tester.tap(find.byTooltip('清空'));
    await tester.pumpAndSettle();
    expect(find.text('搜索历史'), findsOneWidget);
    await tester.tap(find.byTooltip('删除 夜行司'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search_history_夜行司')), findsNothing);
    expect(find.byKey(const ValueKey('search_history_修仙')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('search_hot_热搜词')));
    await tester.pumpAndSettle();
    expect(queries, ['修仙小说', '热搜词']);
    expect(find.text('热搜词 作品'), findsOneWidget);
  });

  testWidgets('classic category results open the shared detail route', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          initialQuery: '测试',
          searchLoader: _loader((query, {required tabType, required offset}) {
            return [
              SearchTab(
                title: tabType == 3 ? '书籍' : '综合',
                items: [_item('book', '进入详情')],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(searchSegment('小说'));
    await tester.pumpAndSettle();
    expect(find.text('进入详情'), findsOneWidget);

    await tester.tap(find.byType(HomeMediaCard).first);
    // openBookDetail 先等偏好加载完再 push，两个 pump 才保证路由已建好。
    await tester.pump();
    await tester.pump();
    expect(find.byType(DetailPage), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('classic hot board results open the shared detail route', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AppThemeStyle.classic,
        SearchPage(
          hotSearchLoader: () async =>
              const HotSearch(entries: [HotSearchEntry(title: '热搜词')]),
          searchLoader: _loader((query, {required tabType, required offset}) {
            return [
              SearchTab(
                title: '综合',
                items: [_item('hot-book', '热搜作品')],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('search_hot_热搜词')));
    await tester.pumpAndSettle();
    expect(find.text('热搜作品'), findsOneWidget);

    await tester.tap(find.byType(HomeMediaCard).first);
    await tester.pump();
    await tester.pump();
    expect(find.byType(DetailPage), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'classic merged filter panel filters by score, status and words and collapses to active chips',
    (tester) async {
      await tester.pumpWidget(
        _host(
          AppThemeStyle.classic,
          SearchPage(
            initialQuery: '作品',
            searchLoader: _loader((query, {required tabType, required offset}) {
              return [
                SearchTab(
                  title: '综合',
                  items: [
                    _item(
                      'match',
                      '高分完结长篇',
                      score: 9.4,
                      creationStatus: 0,
                      wordNumber: 1500000,
                    ),
                    _item(
                      'serial',
                      '高分连载中篇',
                      score: 9.2,
                      creationStatus: 1,
                      wordNumber: 500000,
                    ),
                    _item(
                      'low',
                      '低分完结短篇',
                      score: 7.8,
                      creationStatus: 0,
                      wordNumber: 200000,
                    ),
                  ],
                  hasMore: false,
                ),
              ];
            }),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-filter-panel')), findsNothing);
      expect(find.text('高分完结长篇'), findsOneWidget);
      expect(find.text('高分连载中篇'), findsOneWidget);
      expect(find.text('低分完结短篇'), findsOneWidget);

      await tester.tap(find.byKey(const Key('search-filter-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-filter-panel')), findsOneWidget);

      await tester.tap(find.text('9 分及以上'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已完结'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('100–300 万字'));
      await tester.pumpAndSettle();

      expect(find.text('筛选 · 3'), findsOneWidget);
      expect(find.text('高分完结长篇'), findsOneWidget);
      expect(find.text('高分连载中篇'), findsNothing);
      expect(find.text('低分完结短篇'), findsNothing);

      // 收起后单行展示可移除的已选摘要胶囊。
      await tester.tap(find.byKey(const Key('search-filter-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-filter-panel')), findsNothing);
      expect(
        find.byKey(const Key('search-active-filter-score')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('search-active-filter-status')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('search-active-filter-words')),
        findsOneWidget,
      );

      // 点单个已选胶囊移除字数筛选。
      await tester.tap(find.byKey(const Key('search-active-filter-words')));
      await tester.pumpAndSettle();
      expect(find.text('筛选 · 2'), findsOneWidget);
      expect(find.byKey(const Key('search-active-filter-words')), findsNothing);

      // 展开后一键重置所有筛选。
      await tester.tap(find.byKey(const Key('search-filter-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('search-filter-reset')));
      await tester.pumpAndSettle();
      expect(find.text('筛选'), findsOneWidget);
      expect(find.text('高分完结长篇'), findsOneWidget);
      expect(find.text('高分连载中篇'), findsOneWidget);
      expect(find.text('低分完结短篇'), findsOneWidget);
    },
  );

  testWidgets(
    'classic search top area stays clean without overflow in dark mode, RTL and 1.5x text scale',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final brightness in [Brightness.light, Brightness.dark]) {
        for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
          await tester.pumpWidget(
            Directionality(
              textDirection: direction,
              child: MediaQuery(
                data: const MediaQueryData(
                  size: Size(360, 780),
                  textScaler: TextScaler.linear(1.5),
                ),
                child: AppUiHost(
                  store: _store(AppThemeStyle.classic),
                  brightness: brightness,
                  home: Directionality(
                    textDirection: direction,
                    child: SearchPage(
                      key: ValueKey((brightness, direction)),
                      historyStore: _MemoryHistory(['修仙', '夜行司']),
                      hotSearchLoader: () async => const HotSearch(
                        entries: [HotSearchEntry(title: '热搜词', badge: '巅峰榜')],
                      ),
                      searchLoader: _loader(
                        (query, {required tabType, required offset}) =>
                            const [],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ClassicSearchScopeBar), findsOneWidget);
          expect(find.byKey(const Key('search-filter-toggle')), findsOneWidget);
          expect(find.text('搜索历史'), findsOneWidget);
          expect(find.text('热搜榜'), findsOneWidget);
          expect(tester.takeException(), isNull);

          await tester.tap(find.byKey(const Key('search-filter-toggle')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('search-filter-panel')), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets('archive search keeps the existing collection shell', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AppThemeStyle.archive,
        SearchPage(
          initialQuery: '测试',
          searchLoader: _loader((query, {required tabType, required offset}) {
            return [
              SearchTab(
                title: '综合',
                items: [_item('book', '档案作品', score: 9.1)],
                hasMore: false,
              ),
            ];
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(BookCollectionView), findsOneWidget);
    expect(find.byType(SearchBookGridTile), findsOneWidget);
    expect(find.byType(SearchNovelRow), findsNothing);
    expect(find.byType(SearchScoreFilter), findsOneWidget);
    expect(find.byType(ClassicSearchScopeBar), findsNothing);
    expect(find.byType(ClassicSearchContentToolbar), findsNothing);
    expect(find.text('档案作品'), findsOneWidget);
  });
}

AppThemeStyleStore _store(AppThemeStyle style) =>
    AppThemeStyleStore()..value = style;

Widget _host(AppThemeStyle style, Widget home) =>
    _hostStore(_store(style), home);

Widget _hostStore(AppThemeStyleStore store, Widget home) =>
    AppUiHost(store: store, home: home);

Future<void> _selectClassicScore(WidgetTester tester, String label) async {
  if (find.byKey(const Key('search-filter-panel')).evaluate().isEmpty) {
    await tester.tap(find.byKey(const Key('search-filter-toggle')));
    await tester.pumpAndSettle();
  }
  await tester.tap(
    find.descendant(
      of: find.byKey(const Key('search-filter-panel')),
      matching: find.text(label),
    ),
  );
  await tester.pumpAndSettle();
}

SearchPageLoader _loader(
  List<SearchTab> Function(
    String query, {
    required int tabType,
    required int offset,
  })
  body,
) =>
    (query, {required int tabType, required int offset}) async =>
        body(query, tabType: tabType, offset: offset);

MediaItem _item(
  String id,
  String title, {
  double? score,
  int creationStatus = -1,
  int wordNumber = 0,
}) => MediaItem(
  id: id,
  title: title,
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: 'book',
  score: score,
  creationStatus: creationStatus,
  wordNumber: wordNumber,
);

Map<String, dynamic> _shuqiPayload(String title) => {
  'source': 'shuqi',
  'data': [
    {
      'bookId': '34078',
      'name': title,
      'author': '忘语',
      'coverUrl': '',
      'intro': '',
      'wordCount': '2451万字',
      'status': '完结',
      'kind': '玄幻',
    },
  ],
};

class _SearchRouteObserver extends NavigatorObserver {
  Route<dynamic>? lastRoute;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    lastRoute = route;
  }
}

class _MemoryHistory implements SearchHistoryRepository {
  _MemoryHistory(List<String> initial) : items = [...initial];

  List<String> items;

  @override
  Future<List<String>> load() async => List.unmodifiable(items);

  @override
  Future<List<String>> add(String query) async {
    items = [query, ...items.where((item) => item != query)];
    return List.unmodifiable(items);
  }

  @override
  Future<List<String>> remove(String query) async {
    items = [...items.where((item) => item != query)];
    return List.unmodifiable(items);
  }

  @override
  Future<void> clear() async => items = [];
}
