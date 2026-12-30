import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/search_history_store.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/models/shuqi_book.dart';
import 'package:fqapp/widgets/search/expressive_search.dart'
    show DetailedSearchSkeleton;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('搜索保留输入，按分组及指定书源查询，不改变首页选源', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = LegadoSourceStore.instance..resetForTest();
    addTearDown(store.resetForTest);
    final a = _legado(
      'https://a.example.test',
      '青山书库',
    ).copyWith(bookSourceGroup: '常用');
    final b = _legado('https://b.example.test', '白水书屋');
    await store.upsertAll([a, b]);
    await store.setActiveSource(b.bookSourceUrl);
    final calls = <String>[];
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [],
      shuqiSearchLoader: (_) async => {'data': []},
      legadoSearchLoader: (src, query) async {
        calls.add('${src.bookSourceName}-$query');
        return [_legadoBook(src, '1', '山河有信')];
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: '山河', searchService: service),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, hasLength(2));
    for (final (label, result) in [
      ('分组 · 常用', '青山书库-山河'),
      ('白水书屋', '白水书屋-山河'),
    ]) {
      calls.clear();
      await tester.tap(find.byTooltip('选择搜索范围'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      expect(calls, [result]);
      expect(store.activeSourceUrl, b.bookSourceUrl);
    }
    expect(await SearchHistoryStore.instance.load(), ['山河']);
    await tester.tap(find.byTooltip('清空'));
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsOneWidget);
    await tester.tap(find.text('山河'));
    await tester.pumpAndSettle();
    expect(find.text('山河有信'), findsOneWidget);
  });

  testWidgets('窄屏大字下展开搜索历史、长按删除单条，清空共用记录前需确认', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = LegadoSourceStore.instance..resetForTest();
    addTearDown(store.resetForTest);
    await store.upsertAll([
      _legado('https://a.test', '甲').copyWith(bookSourceGroup: '常用'),
      _legado('https://b.test', '乙'),
      _legado('https://c.test', '音频', type: 1),
      _legado('https://d.test', '已禁用', enabled: false),
    ]);
    final history = SearchHistoryStore.instance;
    for (final word in ['最后一条记录', '星河故人', '山海之间', '山河']) {
      await history.add(word);
    }
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const MediaQuery(
          data: MediaQueryData(
            size: Size(320, 740),
            textScaler: TextScaler.linear(1.45),
          ),
          child: LegadoSearchPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('最后一条记录').hitTestable(), findsNothing);
    await tester.tap(find.byTooltip('展开搜索历史'));
    await tester.pumpAndSettle();
    expect(find.text('最后一条记录').hitTestable(), findsOneWidget);
    await tester.longPress(find.text('山河'));
    await tester.pumpAndSettle();
    expect(await history.load(), ['山海之间', '星河故人', '最后一条记录']);
    expect(find.text('山河'), findsNothing);
    await tester.tap(find.byTooltip('收起搜索历史'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清空最近搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await history.load(), hasLength(3));
    await tester.tap(find.byTooltip('清空最近搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(await history.load(), isEmpty);
    expect(find.textContaining('2 个可搜索的社区书源'), findsOneWidget);
    await tester.tap(find.byTooltip('选择搜索范围'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分组 · 常用'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 个可搜索的社区书源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首批结果返回前显示骨架，书名和作者按原样高亮提交的词', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final source = _legado('https://example.test', '测试源');
    final pending = Completer<List<LegadoBookItem>>();
    final service = AggregatedNovelSearchService(
      legadoCatalogLoader: () async => [source],
      legadoSearchLoader: (_, _) => pending.future,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(
          initialQuery: 'a.b',
          initialSource: source,
          searchService: service,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byType(DetailedSearchSkeleton), findsWidgets);
    pending.complete([
      _legadoBook(
        source,
        'book',
        'A1B 与 A.B',
      ).copyWith(author: '作家 A.b', wordCount: '50 万字', intro: '第一行\n第二行'),
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(DetailedSearchSkeleton), findsNothing);
    expect(find.text('第一行 第二行'), findsOneWidget);
    for (final (text, match) in [
      ('A1B 与 A.B', 'A.B'),
      ('作家 A.b · 50 万字', 'A.b'),
    ]) {
      final span = tester.widget<Text>(find.text(text)).textSpan! as TextSpan;
      expect(
        span.children!
            .whereType<TextSpan>()
            .singleWhere((s) => s.style?.fontWeight == FontWeight.bold)
            .text,
        match,
      );
    }
  });

  testWidgets('慢源尚未完成时优先显示精确匹配，同书补齐元数据并保留原来源', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final a = _legado('https://a.test', '甲站');
    final b = _legado('https://b.test', '乙站');
    final slow = _legado('https://slow.test', '慢站');
    final second = Completer<List<LegadoBookItem>>();
    final pending = Completer<List<LegadoBookItem>>();
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [],
      shuqiSearchLoader: (_) async => {'data': []},
      legadoCatalogLoader: () async => [a, b, slow],
      legadoSearchLoader: (source, _) async {
        if (source == b) return second.future;
        if (source == slow) return pending.future;
        return [_legadoBook(a, '1', '山河有信'), _legadoBook(a, '2', '山河')];
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: '山河', searchService: service),
      ),
    );
    await tester.pump();
    await tester.pump();
    final exact = find.descendant(
      of: find.byType(Card),
      matching: find.text('山河'),
    );
    expect(
      tester.getTopLeft(exact).dy,
      lessThan(tester.getTopLeft(find.text('山河有信')).dy),
    );
    second.complete([
      _legadoBook(
        b,
        '2',
        '山河',
      ).copyWith(kind: '历史', wordCount: '32 万字', lastChapter: '第十章 新雨'),
    ]);
    // Deliver the second provider's future, then render its merged group.
    await tester.pump();
    await tester.pump();
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('2 个书源 · 甲站'), findsOneWidget);
    expect(find.text('Author · 历史 · 32 万字'), findsOneWidget);
    expect(find.text('第十章 新雨'), findsOneWidget);
    await tester.tap(find.text('2 个书源 · 甲站'));
    await tester.pump();
    pending.complete([]);
    await tester.pumpAndSettle();
    final expanded = find.ancestor(of: exact, matching: find.byType(Card));
    for (final label in ['甲站', '乙站', '历史 · 第十章 新雨']) {
      expect(
        find.descendant(of: expanded, matching: find.text(label)),
        findsOneWidget,
      );
    }
    expect(
      find.descendant(
        of: find.widgetWithText(Card, '山河有信'),
        matching: find.text('甲站'),
      ),
      findsOneWidget,
    );
    expect(find.text('取消'), findsNothing);
  });

  testWidgets('浏览结果时晚到的精确匹配不挤走当前书，回到顶部恢复排序', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final a = _legado('https://a.test', '甲站');
    final b = _legado('https://b.test', '乙站');
    final pending = Completer<List<LegadoBookItem>>();
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [],
      shuqiSearchLoader: (_) async => {'data': []},
      legadoCatalogLoader: () async => [a, b],
      legadoSearchLoader: (source, _) async {
        if (source == b) return pending.future;
        return [for (var i = 0; i < 10; i++) _legadoBook(a, '$i', '远行 $i')];
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: '远行', searchService: service),
      ),
    );
    await tester.pump();
    await tester.pump();
    final list = find.byType(ListView);
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position;
    position.jumpTo(120);
    await tester.pump();
    double rowOffset() =>
        tester.getTopLeft(find.text('远行 1')).dy - tester.getTopLeft(list).dy;
    final before = rowOffset();
    pending.complete([_legadoBook(b, 'exact', '远行')]);
    await tester.pumpAndSettle();
    expect(find.text('取消'), findsNothing);
    expect(rowOffset(), before);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    final exact = find.descendant(of: list, matching: find.text('远行'));
    expect(
      tester.getTopLeft(exact).dy,
      lessThan(tester.getTopLeft(find.text('远行 0')).dy),
    );
  });

  testWidgets('同名书源仅重试失败的一个，修改并发保留重试，取消时可继续重试', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final a = _legado('https://a.test', '同名书源');
    final b = _legado('https://b.test', '同名书源');
    final calls = <String>[];
    final pending = Completer<List<LegadoBookItem>>();
    var attempts = 0;
    final engine = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [],
      shuqiSearchLoader: (_) async {
        calls.add('书旗');
        return {'data': []};
      },
      legadoCatalogLoader: () async => [a, b],
      legadoSearchLoader: (source, query) async {
        calls.add(source.sourceId);
        if (source == b) {
          attempts++;
          if (attempts == 1) throw StateError('站点暂时不可用');
          if (attempts == 2) return pending.future;
        }
        return [_legadoBook(source, '1', source == a ? '山河旧书' : '山河新书')];
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: '山河', searchService: engine),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, unorderedEquals(['书旗', a.sourceId, b.sourceId]));
    expect(find.text('山河旧书'), findsOneWidget);
    await tester.tap(find.text('查看失败来源'));
    await tester.pumpAndSettle();
    expect(find.textContaining('b.test'), findsOneWidget);
    expect(find.textContaining('站点暂时不可用'), findsOneWidget);
    expect(find.textContaining('Bad state:'), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    calls.clear();
    await tester.tap(find.text('仅重试失败项'));
    await tester.pump();
    expect(find.text('山河旧书'), findsOneWidget);
    await tester.tap(find.byTooltip('搜索并发数'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<int>, '同时搜索 2 个来源'),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, [b.sourceId]);
    expect(find.text('山河旧书'), findsOneWidget);
    expect(find.textContaining('重试 0/1 个来源'), findsOneWidget);
    expect(
      tester
          .widget<PopupMenuButton<int>>(find.byType(PopupMenuButton<int>))
          .initialValue,
      2,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅重试失败项'));
    await tester.pumpAndSettle();
    pending.complete([_legadoBook(b, 'old', '迟到的书')]);
    await tester.pumpAndSettle();
    expect(calls, [b.sourceId, b.sourceId]);
    expect(find.text('山河旧书'), findsOneWidget);
    expect(find.text('山河新书'), findsOneWidget);
    expect(find.text('迟到的书'), findsNothing);
    expect(find.text('查看失败来源'), findsNothing);
    expect(find.textContaining('3/3 个来源'), findsOneWidget);
  });

  test('搜索诊断保留阶段和 HTTP 状态，隐藏原始请求地址', () {
    const detail = '搜索失败（HTTP 503），站点服务异常，请稍后重试';
    expect(novelSourceError(StateError(detail)), detail);
    expect(
      novelSourceError(StateError('请求失败 https://example.test/private')),
      isNot(contains('private')),
    );
    expect(
      novelSourceError(TimeoutException('https://example.test/private')),
      contains('超时'),
    );
  });

  test('插件和社区来源 ID 相同，重试遇目录加载失败时也不扩大范围', () async {
    final a = _legado('https://a.test', '甲');
    final b = _legado('https://b.test', '乙');
    var catalogs = 0;
    var pluginCatalogs = 0;
    final calls = <String>[];
    final engine = AggregatedNovelSearchService(
      pluginCatalogLoader: () async {
        pluginCatalogs++;
        return [_plugin(id: a.sourceId, name: '甲')];
      },
      pluginSearchLoader: (_, _) async {
        calls.add('plugin');
        return [];
      },
      shuqiSearchLoader: (_) async {
        calls.add('shuqi');
        return {'data': []};
      },
      legadoCatalogLoader: () async {
        if (++catalogs == 2) throw StateError('列表出错');
        return [a, b];
      },
      legadoSearchLoader: (source, _) async {
        calls.add(source.sourceId);
        if (source == a && catalogs == 1) throw StateError('源失败');
        return [_legadoBook(source, '1', '夜行')];
      },
    );
    final first = await engine.search('夜行');
    expect(first.failures.single.sourceLabel, '甲');
    calls.clear();
    final second = await engine.search('夜行', onlyFailures: first.failures);
    expect(second.failures.single.message, contains('列表出错'));
    expect(calls, isEmpty);
    final finalResult = await engine.search(
      '夜行',
      onlyFailures: second.failures,
    );
    expect(pluginCatalogs, 1);
    expect(calls, [a.sourceId]);
    expect(finalResult.entries.single.legadoSource, same(a));
  });

  test('千源增量分组仅接收新增行，排序和来源身份与最终结果一致', () async {
    final sources = List.generate(
      1000,
      (i) => _legado('https://s$i.test', '站点$i'),
    );
    final engine = AggregatedNovelSearchService(
      legadoCatalogLoader: () async => sources,
      legadoSearchLoader: (source, query) async => [
        _legadoBook(source, 'other', '夜行 · ${source.bookSourceName}'),
        _legadoBook(source, 'exact', '夜行'),
        _legadoBook(source, 'also', '天明'),
      ],
    );
    final groups = NovelSearchGroups();
    var rows = 0;
    var finished = 0;
    final response = await engine.search(
      '夜行',
      legadoOnly: true,
      cancellation: AggregatedNovelSearchCancellation(),
      onProgress: (done, total, added, failed) {
        finished = done;
        rows += added.length;
        for (final item in added) {
          groups.add(item);
        }
      },
    );
    expect(finished, 1000);
    expect(rows, 3000);
    expect(response.entries, hasLength(rows));
    expect(
      response.entries.take(1000).map((e) => e.legadoSource),
      orderedEquals(sources),
    );
    expect(groups.values, hasLength(1002));
    final exact = groups.values.singleWhere((item) => item.title == '夜行');
    expect(exact.candidates.map((e) => e.identityKey).toSet(), hasLength(1000));
    expect(engine.activeProviderRequests, 0);
    expect(engine.queuedProviderRequests, 0);
    groups.clear();
    expect(groups.values, isEmpty);
  });

  testWidgets('千条书源按域名筛选范围，只构建可见的选项', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = LegadoSourceStore.instance..resetForTest();
    addTearDown(store.resetForTest);
    await store.upsertAll(
      List.generate(1000, (i) => _legado('https://s$i.test', '站点$i')),
    );
    await tester.pumpWidget(const MaterialApp(home: LegadoSearchPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择搜索范围'));
    await tester.pumpAndSettle();
    expect(find.text('站点999'), findsNothing);
    expect(find.byType(ListTile).evaluate().length, lessThan(30));
    await tester.enterText(find.byType(TextField).last, 's999.test');
    await tester.pumpAndSettle();
    await tester.tap(find.text('站点999'));
    await tester.pumpAndSettle();
    expect(find.text('站点999'), findsOneWidget);
    expect(find.textContaining('1 个可搜索的社区书源'), findsOneWidget);
    expect(store.activeSourceUrl, isNull);
  });

  test('取消不会提前释放正在运行的自定义书源加载器名额', () async {
    final source = _legado('https://custom.test', '自定义书源');
    final started = Completer<void>();
    final pending = Completer<List<LegadoBookItem>>();
    final calls = <String>[];
    final engine = AggregatedNovelSearchService(
      maxConcurrentSources: 1,
      legadoCatalogLoader: () async => [source],
      legadoSearchLoader: (source, query) async {
        calls.add(query);
        if (query == '旧书') {
          started.complete();
          return pending.future;
        }
        return [_legadoBook(source, '2', query)];
      },
    );
    final cancellation = AggregatedNovelSearchCancellation();
    final first = engine.search(
      '旧书',
      legadoOnly: true,
      cancellation: cancellation,
    );
    await started.future;
    cancellation.cancel();
    expect((await first).entries, isEmpty);
    final next = engine.search('新书', legadoOnly: true);
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['旧书']);
    expect(engine.activeProviderRequests, 1);
    expect(engine.queuedProviderRequests, 1);
    pending.complete([]);
    expect((await next).entries.single.title, '新书');
    expect(calls, ['旧书', '新书']);
    expect(engine.activeProviderRequests, 0);
    expect(engine.queuedProviderRequests, 0);
  });

  test('按搜索选择并发数，并受已有来源上限约束', () async {
    int active = 0, peak = 0;
    final service = AggregatedNovelSearchService(
      maxConcurrentSources: 2,
      legadoCatalogLoader: () async => [
        for (int i = 0; i < 3; i++) _legado('https://$i.test', '源 $i'),
      ],
      legadoSearchLoader: (src, q) async {
        if (++active > peak) peak = active;
        await Future<void>.delayed(Duration.zero);
        active--;
        return [];
      },
    );
    await service.search('云', legadoOnly: true, parallelism: 1);
    expect(peak, 1);
    await service.search('水', legadoOnly: true, parallelism: 6);
    expect(peak, 2);
  });

  test(
    'searches all enabled novel providers concurrently with a bound',
    () async {
      final plugins = [
        _plugin(id: 'org.fqapp.official', name: '官方书源', official: true),
        _plugin(id: 'org.community.one', name: '社区一号'),
        _plugin(id: 'org.community.two', name: '社区二号'),
      ];
      final legadoSources = [
        _legado('https://legado-one.example.test', 'Legado 一号'),
        _legado('https://legado-two.example.test', 'Legado 二号'),
        _legado('https://legado-audio.example.test', '音频源', type: 1),
        _legado('https://legado-disabled.example.test', '已禁用源', enabled: false),
      ];
      var active = 0;
      var maximumActive = 0;
      final searchedPlugins = <String>[];
      final searchedLegado = <String>[];
      final queries = <String>[];

      Future<void> enterSource() async {
        active++;
        if (active > maximumActive) maximumActive = active;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        active--;
      }

      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => plugins,
        legadoCatalogLoader: () async => legadoSources,
        maxConcurrentSources: 2,
        sourceTimeout: const Duration(seconds: 1),
        pluginSearchLoader: (plugin, query) async {
          queries.add(query);
          searchedPlugins.add(plugin.id);
          await enterSource();
          if (plugin.id == 'org.community.two') {
            throw StateError('community is unavailable');
          }
          return [_pluginBook('same-id', 'Exact Novel')];
        },
        shuqiSearchLoader: (query) async {
          queries.add(query);
          await enterSource();
          return {
            'data': [
              _shuqiBook('same-id', 'Exact Novel'),
              _shuqiBook('same-id', 'Exact Novel duplicate'),
            ],
          };
        },
        legadoSearchLoader: (source, query) async {
          queries.add(query);
          searchedLegado.add(source.bookSourceName);
          await enterSource();
          return [
            _legadoBook(source, 'same-url', 'Exact Novel'),
            _legadoBook(source, 'same-url', 'Exact Novel duplicate'),
          ];
        },
      );

      final response = await service.search('  Exact Novel  ');

      expect(maximumActive, 2);
      expect(searchedPlugins, [
        'org.fqapp.official',
        'org.community.one',
        'org.community.two',
      ]);
      expect(searchedLegado, ['Legado 一号', 'Legado 二号']);
      expect(queries, everyElement('Exact Novel'));
      expect(response.failures, hasLength(1));
      expect(response.failures.single.sourceLabel, '社区二号');
      expect(response.entries, hasLength(5));
      expect(response.entries.map((entry) => entry.kind).toSet(), {
        AggregatedNovelSourceKind.officialPlugin,
        AggregatedNovelSourceKind.shuqi,
        AggregatedNovelSourceKind.legado,
        AggregatedNovelSourceKind.thirdPartyPlugin,
      });
      expect(
        response.entries.every((entry) => entry.title == 'Exact Novel'),
        isTrue,
      );
    },
  );

  test(
    'exact title ranks above author and fuzzy results with source-scoped IDs',
    () async {
      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [
          _plugin(id: 'org.fqapp.official', name: '官方书源', official: true),
          _plugin(id: 'org.third.party', name: '第三方'),
        ],
        legadoCatalogLoader: () async => [
          _legado('https://legado.example.test', 'Legado'),
        ],
        pluginSearchLoader: (plugin, query) async => [
          if (plugin.isOfficial)
            _pluginBook('shared', 'Novel Plus', author: 'Wanted')
          else ...[
            _pluginBook('shared', 'Wanted'),
            _pluginBook('shared', 'Duplicate title'),
            _pluginBook('fuzzy', 'Wanted Volume Two', author: 'Another'),
          ],
        ],
        shuqiSearchLoader: (query) async => {
          'data': [_shuqiBook('shared', 'Wanted')],
        },
        legadoSearchLoader: (source, query) async => [
          _legadoBook(source, 'same-book-url', 'Wanted'),
        ],
      );

      final result = await service.search('Wanted');

      expect(result.entries, hasLength(5));
      expect(result.entries.take(3).map((entry) => entry.title), [
        'Wanted',
        'Wanted',
        'Wanted',
      ]);
      expect(
        result.entries.first.exactMatchField(' wanted '),
        AggregatedNovelExactMatchField.title,
      );
      expect(
        result.entries[3].exactMatchField('Wanted'),
        AggregatedNovelExactMatchField.author,
      );
      expect(result.entries.last.exactMatchField('Wanted'), isNull);
      expect(result.entries.last.title, 'Wanted Volume Two');
      expect(
        result.entries.map((entry) => entry.identityKey).toSet(),
        hasLength(5),
      );
    },
  );

  test(
    'groups only matching title and author and retains every candidate ID',
    () async {
      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [
          _plugin(id: 'org.example.one', name: '插件长名'),
        ],
        legadoCatalogLoader: () async => const [],
        pluginSearchLoader: (plugin, query) async => [
          _pluginBook(
            'plugin-edition',
            'Shared Novel',
            author: 'Shared Author',
          ),
          _pluginBook('other-author', 'Shared Novel', author: 'Another Author'),
          _pluginBook('unknown-author', 'Shared Novel', author: ''),
        ],
        shuqiSearchLoader: (_) async => {
          'data': [
            _shuqiBook(
              'shuqi-edition',
              'shared novel',
              author: 'Shared Author',
            ),
          ],
        },
      );

      final response = await service.search('Shared Novel');
      final groups = groupNovelSearchCandidates(response.entries);
      final matchingGroup = groups.singleWhere(
        (group) => group.candidates.any(
          (candidate) => candidate.candidateId == 'plugin-edition',
        ),
      );

      expect(matchingGroup.author, 'Shared Author');
      expect(matchingGroup.candidates, hasLength(2));
      expect(
        matchingGroup.candidates.map((candidate) => candidate.sourceId).toSet(),
        {'org.example.one', 'shuqi'},
      );
      expect(
        matchingGroup.candidates.map((candidate) => candidate.candidateId),
        containsAll(['plugin-edition', 'shuqi-edition']),
      );
      expect(
        groups.where((group) => group.author == 'Another Author'),
        hasLength(1),
      );
      expect(
        groups.where(
          (group) => group.candidates.any(
            (candidate) => candidate.candidateId == 'unknown-author',
          ),
        ),
        hasLength(1),
      );
    },
  );

  test('cancellation reaches the Shuqi request handle', () async {
    final shuqiStarted = Completer<void>();
    final shuqiResult = Completer<Map<String, dynamic>>();
    var shuqiRequestCancelled = false;
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => const [],
      legadoCatalogLoader: () async => const [],
      cancellableShuqiSearchLoader: (query, request) {
        request.whenCancelled.then((_) => shuqiRequestCancelled = true);
        if (!shuqiStarted.isCompleted) shuqiStarted.complete();
        return shuqiResult.future;
      },
    );
    final cancellation = AggregatedNovelSearchCancellation();
    final pending = service.search('query', cancellation: cancellation);

    await shuqiStarted.future;
    cancellation.cancel();
    final response = await pending.timeout(const Duration(milliseconds: 100));
    await Future<void>.delayed(Duration.zero);

    expect(cancellation.shuqiRequest.isCancelled, isTrue);
    expect(shuqiRequestCancelled, isTrue);
    expect(response.entries, isEmpty);
    shuqiResult.complete({'data': []});
  });

  test(
    'cancellation returns promptly and never starts queued sources',
    () async {
      final pluginStarted = Completer<void>();
      final pluginResult = Completer<List<PluginDiscoverItem>>();
      var shuqiSearches = 0;
      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [
          _plugin(id: 'org.fqapp.official', name: '官方书源', official: true),
        ],
        legadoCatalogLoader: () async => const [],
        maxConcurrentSources: 1,
        pluginSearchLoader: (plugin, query) {
          if (!pluginStarted.isCompleted) pluginStarted.complete();
          return pluginResult.future;
        },
        shuqiSearchLoader: (query) async {
          shuqiSearches++;
          return {'data': []};
        },
      );
      final cancellation = AggregatedNovelSearchCancellation();
      final pendingSearch = service.search('query', cancellation: cancellation);

      await pluginStarted.future;
      cancellation.cancel();
      final response = await pendingSearch.timeout(
        const Duration(milliseconds: 100),
      );

      expect(response.entries, isEmpty);
      expect(shuqiSearches, 0);
      pluginResult.complete([_pluginBook('late', 'Late result')]);
      await Future<void>.delayed(Duration.zero);
      expect(shuqiSearches, 0);
    },
  );

  testWidgets('cancelled and stale searches cannot publish late results', (
    tester,
  ) async {
    final oldStarted = Completer<void>();
    final oldResult = Completer<List<PluginDiscoverItem>>();
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [
        _plugin(id: 'org.fqapp.official', name: '官方书源', official: true),
      ],
      legadoCatalogLoader: () async => const [],
      sourceTimeout: const Duration(seconds: 5),
      pluginSearchLoader: (plugin, query) {
        if (query == 'old') {
          if (!oldStarted.isCompleted) oldStarted.complete();
          return oldResult.future;
        }
        return Future.value([_pluginBook('new-id', 'Fresh Result')]);
      },
      shuqiSearchLoader: (_) async => {'data': []},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: 'old', searchService: service),
      ),
    );
    await tester.pump();
    await oldStarted.future;
    await tester.pump();
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pump();
    oldResult.complete([_pluginBook('late-id', 'Late Result')]);
    await tester.pumpAndSettle();
    expect(find.text('Late Result'), findsNothing);

    await tester.enterText(find.byType(TextField), 'Fresh Result');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(Card),
        matching: find.text('Fresh Result'),
      ),
      findsOneWidget,
    );
    expect(find.text('官方书源 · 官方'), findsOneWidget);
    expect(find.text('书名精确匹配'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Unsubmitted query');
    await tester.pump();
    expect(find.text('书名精确匹配'), findsNothing);
    expect(find.text('Fresh Result'), findsNothing);
  });

  testWidgets('墨水屏切换时聚合搜索移除和恢复插件短剧结果', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [
        _plugin(id: 'org.example.reader', name: '社区书源'),
      ],
      legadoCatalogLoader: () async => const [],
      pluginSearchLoader: (_, _) async => [
        _pluginBook('book', '普通图书'),
        PluginDiscoverItem.fromJson({
          'bookId': 'video',
          'title': '热播剧集',
          'category': '都市',
          'tags': ['都市', '短剧'],
        }),
      ],
      shuqiSearchLoader: (_) async => {'data': []},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: '作品', searchService: service),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('热播剧集'), findsOneWidget);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.text('普通图书'), findsOneWidget);
    expect(find.text('热播剧集'), findsNothing);
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(find.text('热播剧集'), findsOneWidget);
  });

  testWidgets('exact author results show an author-specific badge', (
    tester,
  ) async {
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [
        _plugin(id: 'org.example.reader', name: '社区书源'),
      ],
      legadoCatalogLoader: () async => const [],
      pluginSearchLoader: (plugin, query) async => [
        _pluginBook(
          'author-match',
          'A Different Novel',
          author: 'Target Author',
        ),
      ],
      shuqiSearchLoader: (_) async => {'data': []},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(
          initialQuery: 'Target Author',
          searchService: service,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('A Different Novel'), findsOneWidget);
    expect(find.text('作者精确匹配'), findsOneWidget);
  });

  testWidgets('editing the query cancels Shuqi and drops stale results', (
    tester,
  ) async {
    final oldStarted = Completer<void>();
    final oldResult = Completer<Map<String, dynamic>>();
    BackendRequest? oldRequest;
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => const [],
      legadoCatalogLoader: () async => const [],
      cancellableShuqiSearchLoader: (query, request) {
        if (query == 'old query') {
          oldRequest = request;
          if (!oldStarted.isCompleted) oldStarted.complete();
          return oldResult.future;
        }
        return Future.value({
          'data': [_shuqiBook('fresh-id', 'Fresh Result')],
        });
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(
          initialQuery: 'old query',
          searchService: service,
        ),
      ),
    );
    await tester.pump();
    await oldStarted.future;
    expect(find.text('取消'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Fresh Result');
    await tester.pump();
    expect(oldRequest!.isCancelled, isTrue);
    expect(find.text('取消'), findsNothing);

    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.textContaining('条目 ID：fresh-id'), findsOneWidget);

    oldResult.complete({
      'data': [_shuqiBook('late-id', 'Late Old Result')],
    });
    await tester.pumpAndSettle();
    expect(find.text('Late Old Result'), findsNothing);
    expect(find.textContaining('条目 ID：fresh-id'), findsOneWidget);
  });

  testWidgets('exact-only mode filters out fuzzy title and author results', (
    tester,
  ) async {
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [
        _plugin(id: 'org.example.reader', name: '社区书源'),
      ],
      legadoCatalogLoader: () async => const [],
      pluginSearchLoader: (plugin, query) async => [
        _pluginBook('title-match', 'Target Query', author: 'Another Author'),
        _pluginBook('author-match', 'Another Title', author: 'Target Query'),
        _pluginBook('fuzzy-match', 'Target Query Volume Two', author: 'Other'),
      ],
      shuqiSearchLoader: (_) async => {'data': []},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(
          initialQuery: 'Target Query',
          searchService: service,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Target Query Volume Two'), findsOneWidget);

    await tester.tap(find.byKey(const Key('novel-search-exact-only-mode')));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(Card),
        matching: find.textContaining('条目 ID：title-match'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('条目 ID：author-match'), findsOneWidget);
    expect(find.text('Another Title'), findsOneWidget);
    expect(find.text('Target Query Volume Two'), findsNothing);

    await tester.tap(find.byKey(const Key('novel-search-exact-only-mode')));
    await tester.pumpAndSettle();
    expect(find.text('Target Query Volume Two'), findsOneWidget);
  });

  group('bookshelf result badges', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'aggregated-search-shelf-',
      );
      Hive.init(directory.path);
      await ShelfStore.instance.init();
    });

    tearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    testWidgets('uses the matching plugin source identity, not the book ID', (
      tester,
    ) async {
      const pluginId = 'org.example.reader';
      await tester.runAsync(
        () => ShelfStore.instance.add(
          _shelfItem(id: 'shared-book-id', source: 'org.example.other'),
        ),
      );
      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [_plugin(id: pluginId, name: '社区书源')],
        legadoCatalogLoader: () async => const [],
        pluginSearchLoader: (plugin, query) async => [
          _pluginBook('shared-book-id', 'Shelf Match'),
        ],
        shuqiSearchLoader: (_) async => {'data': []},
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LegadoSearchPage(
            initialQuery: 'Shelf Match',
            searchService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已在书架'), findsNothing);

      await tester.runAsync(
        () => ShelfStore.instance.add(
          _shelfItem(id: 'shared-book-id', source: pluginId),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已在书架'), findsOneWidget);
    });

    testWidgets(
      'groups source candidates and wraps long badges on a narrow screen',
      (tester) async {
        const pluginId = 'org.example.reader';
        const longSourceName = '社区小说书源名称特别特别长用于验证窄屏布局不会溢出';
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(
          () => ShelfStore.instance.add(
            _shelfItem(id: 'plugin-edition', source: pluginId),
          ),
        );

        final service = AggregatedNovelSearchService(
          pluginCatalogLoader: () async => [
            _plugin(id: pluginId, name: longSourceName),
          ],
          legadoCatalogLoader: () async => const [],
          pluginSearchLoader: (plugin, query) async => [
            _pluginBook('plugin-edition', 'Shared Novel'),
          ],
          shuqiSearchLoader: (_) async => {
            'data': [_shuqiBook('shuqi-edition', 'shared novel')],
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: LegadoSearchPage(
              initialQuery: 'Shared Novel',
              searchService: service,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Shared Novel'), findsOneWidget);
        expect(find.textContaining('plugin-edition'), findsOneWidget);
        expect(find.textContaining('shuqi-edition'), findsOneWidget);
        expect(find.text('书名精确匹配'), findsNWidgets(2));
        expect(find.text('已在书架'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('shelf badges use each provider source and shelf ID', (
      tester,
    ) async {
      const pluginId = 'org.example.reader';
      final source = _legado(
        'https://legado-shelf.example.test',
        'Legado Shelf',
      );
      final legadoBook = _legadoBook(source, 'shared-book', 'Same Novel');
      final pluginBook = _pluginBook('shared-book', 'Same Novel');
      final shuqiItem = shuqiMediaItemFromSearch(
        _shuqiBook('shared-book', 'Same Novel'),
      );
      final items = [
        pluginBook.toMediaItem(kind: 'book', source: pluginId),
        shuqiItem,
        LegadoReaderBridge.toShelfMediaItem(source, legadoBook),
      ];
      await tester.runAsync(() async {
        for (final item in items) {
          await ShelfStore.instance.add(item);
        }
      });

      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [
          _plugin(id: pluginId, name: 'Plugin Shelf'),
        ],
        legadoCatalogLoader: () async => [source],
        pluginSearchLoader: (plugin, query) async => [pluginBook],
        shuqiSearchLoader: (_) async => {
          'data': [_shuqiBook('shared-book', 'Same Novel')],
        },
        legadoSearchLoader: (source, query) async => [legadoBook],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LegadoSearchPage(
            initialQuery: 'Same Novel',
            searchService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('已在书架'), findsNWidgets(3));
      expect(find.textContaining('条目 ID：shared-book'), findsNWidgets(2));
      expect(
        find.text('来源 ID：${source.sourceKey}  ·  条目 ID：${legadoBook.bookUrl}'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}

InstalledPlugin _plugin({
  required String id,
  required String name,
  bool official = false,
}) => InstalledPlugin(
  id: id,
  name: name,
  version: '1.0.0',
  author: 'test',
  description: '',
  zipPath: '/test/$id.zip',
  capabilities: const ['search', 'detail', 'chapters', 'content'],
  httpHosts: const [],
  signedRequestHosts: const [],
  trustLevel: official ? 'official' : 'unsigned_third_party',
  enabled: true,
);

PluginDiscoverItem _pluginBook(
  String id,
  String title, {
  String author = 'Author',
}) => PluginDiscoverItem(
  bookId: id,
  title: title,
  author: author,
  category: 'Fantasy',
  intro: '',
  latestChapter: '',
  status: 'ongoing',
  tags: const [],
);

Map<String, dynamic> _shuqiBook(
  String id,
  String title, {
  String author = 'Author',
}) => {'bookId': id, 'name': title, 'author': author, 'kind': 'Fantasy'};

LegadoBookSource _legado(
  String url,
  String name, {
  int type = 0,
  bool enabled = true,
}) => LegadoBookSource(
  bookSourceUrl: url,
  bookSourceName: name,
  bookSourceType: type,
  enabled: enabled,
  searchUrl: '$url/search?q={{key}}',
  ruleSearch: const LegadoSearchRule(bookList: '.book'),
);

LegadoBookItem _legadoBook(
  LegadoBookSource source,
  String urlSuffix,
  String name,
) => LegadoBookItem(
  sourceUrl: source.bookSourceUrl,
  sourceName: source.bookSourceName,
  bookUrl: '${source.bookSourceUrl}/$urlSuffix',
  name: name,
  author: 'Author',
);

MediaItem _shelfItem({required String id, required String source}) => MediaItem(
  id: id,
  title: 'Shelf item $id',
  cover: '',
  author: 'Author',
  badge: '',
  ep: '',
  kind: 'book',
  source: source,
);
