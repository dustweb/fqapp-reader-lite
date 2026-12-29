import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/author_profile.dart';
import 'package:fqapp/models/category_front.dart';
import 'package:fqapp/models/rank.dart';
import 'package:fqapp/pages/author_page.dart';
import 'package:fqapp/pages/category_page.dart';
import 'package:fqapp/pages/rank_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/widgets/discovery/expressive_discovery.dart';
import 'package:fqapp/widgets/search/expressive_search.dart';

import 'support/app_ui_host.dart';

void main() {
  Future<void> pump(WidgetTester t, Widget page) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 740);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      AppUiHost(
        store: AppThemeStyleStore()..value = AppThemeStyle.expressive,
        brightness: Brightness.dark,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.6),
              disableAnimations: true,
            ),
            child: page,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('M3 category rail tracks scaled rows and channel positions', (
    t,
  ) async {
    String? selected;
    await pump(
      t,
      CategoryPage(
        onSearch: (value) => selected = value,
        loader: ({int tab = 1}) async => CategoryFront(
          tabs: const [
            CategoryTab(name: '男生', value: '1'),
            CategoryTab(name: '女生', value: '2'),
          ],
          dims: const [CategoryDim(name: '主题', value: '11')],
          tiles: List.generate(
            40,
            (i) =>
                CategoryTile(name: '长名称测试$i', id: '$i', dim: '11', hot: true),
          ),
        ),
      ),
    );
    expect(find.byType(DiscoveryTabs), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('category_dim_1')));
    await t.pumpAndSettle();
    final first = find
        .byKey(const ValueKey('category_tile_0_长名称测试0'))
        .hitTestable();
    await t.tap(first);
    expect(selected, '长名称测试0');
    double pixels() => t
        .widget<ListView>(find.byKey(const ValueKey('category_tile_list')))
        .controller!
        .offset;
    final before = pixels();
    expect(before, greaterThan(0));
    await t.tap(find.text('女生'));
    await t.pumpAndSettle();
    expect(pixels(), 0);
    await t.tap(find.text('男生'));
    await t.pumpAndSettle();
    expect(pixels(), closeTo(before, 1));
  });

  testWidgets('M3 rankings keep metadata and clear a stale board on failure', (
    t,
  ) async {
    await pump(
      t,
      RankPage(
        catalogLoader: () async => const RankCatalog(
          rankId: 'expressive-test',
          tabs: [
            RankTab(name: '热榜', algo: 1),
            RankTab(name: '新榜', algo: 2),
          ],
          categories: [RankCategory(name: '全部', id: 0)],
        ),
        pageLoader:
            ({
              required rankId,
              required algo,
              required categoryId,
              required offset,
              required startAt,
            }) async {
              if (algo == 2) throw Exception('offline');
              return const RankBoard(
                entries: [
                  RankEntry(
                    position: 1,
                    id: 'id',
                    title: '一本名字很长很长并且需要折行展示的悬疑小说',
                    category: '悬疑',
                    abstract: '作品介绍',
                    tags: ['多人二刷'],
                  ),
                ],
              );
            },
      ),
    );
    expect(find.byType(DetailedSearchResult), findsOneWidget);
    final row = find.byType(DetailedSearchResult);
    final badge = find.descendant(of: row, matching: find.text('1'));
    final title = find.descendant(
      of: row,
      matching: find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
    );
    expect(t.getTopLeft(badge).dx, greaterThan(t.getTopRight(title).dx));
    expect(find.text('作品介绍'), findsOneWidget);
    expect(find.text('多人二刷'), findsOneWidget);
    await t.tap(find.text('新榜'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('rank_retry')), findsOneWidget);
    expect(find.byType(DetailedSearchResult), findsNothing);
  });

  testWidgets('M3 author supports long names, levels and work status', (
    t,
  ) async {
    await pump(
      t,
      AuthorPage(
        authorId: '42',
        fallbackName: '笔名',
        loader: (_) async => const AuthorProfile(
          id: '42',
          name: '一位笔名特别长的作家',
          level: '作家等级很长',
          works: [
            AuthorWork(
              id: 'id',
              title: '新作',
              abstract: '一座山',
              creationStatus: 1,
            ),
          ],
        ),
      ),
    );
    expect(find.byKey(const Key('author_name')), findsOneWidget);
    expect(find.text('一座山'), findsOneWidget);
    expect(
      t
          .widget<DetailedSearchResult>(find.byType(DetailedSearchResult))
          .item
          .creationStatus,
      1,
    );
  });
  testWidgets('return to an expanded category', (t) async {
    await pump(
      t,
      CategoryPage(
        loader: ({int tab = 1}) async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return CategoryFront(
            tabs: const [
              CategoryTab(name: '男生', value: '1'),
              CategoryTab(name: '女生', value: '2'),
            ],
            dims: const [CategoryDim(name: '主题', value: '11')],
            tiles: List.generate(
              60,
              (i) => CategoryTile(name: '标签$i', id: '$i', dim: '11', hot: true),
            ),
          );
        },
      ),
    );
    ScrollController controller() => t
        .widget<ListView>(find.byKey(const ValueKey('category_tile_list')))
        .controller!;
    await t.tap(find.byKey(const ValueKey('category_dim_1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('category_expand_toggle_1')));
    await t.pumpAndSettle();
    controller().jumpTo(controller().position.maxScrollExtent);
    await t.pumpAndSettle();
    final before = controller().offset;
    await t.tap(find.text('女生'));
    await t.pumpAndSettle();
    await t.tap(find.text('男生'));
    await t.pumpAndSettle();
    expect(controller().offset, closeTo(before, 1));
  });
  testWidgets('return to page 2 of board', (t) async {
    await pump(
      t,
      RankPage(
        catalogLoader: () async => const RankCatalog(
          rankId: 'abc',
          tabs: [
            RankTab(name: '热榜', algo: 1),
            RankTab(name: '新榜', algo: 2),
          ],
          categories: [RankCategory(name: '全部', id: 0)],
        ),
        pageLoader:
            ({
              required rankId,
              required algo,
              required categoryId,
              required offset,
              required startAt,
            }) async {
              await Future<void>.delayed(const Duration(milliseconds: 100));
              return RankBoard(
                entries: List.generate(
                  16,
                  (i) => RankEntry(
                    position: i + startAt,
                    id: '${offset + i}',
                    title: '作品${offset + i}',
                  ),
                ),
                hasMore: true,
              );
            },
      ),
    );
    ScrollPosition position() => t
        .state<ScrollableState>(
          find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        )
        .position;
    final firstExtent = position().maxScrollExtent;
    position().jumpTo(firstExtent - 100);
    await t.pumpAndSettle();
    position().jumpTo(position().maxScrollExtent - 700);
    await t.pumpAndSettle();
    final before = position().pixels;
    expect(before, greaterThan(firstExtent));
    await t.tap(find.text('新榜'));
    await t.pumpAndSettle();
    await t.tap(find.text('热榜'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(position().pixels, closeTo(before, 1));
  });
}
