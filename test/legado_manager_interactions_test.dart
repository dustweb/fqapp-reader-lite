import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/legado_source_debug_page.dart';
import 'package:fqapp/pages/legado_source_manager_page.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_source_probe.dart';
import 'package:fqapp/services/legado_source_store.dart';

const _source = LegadoBookSource(
  bookSourceName: '海棠书屋',
  bookSourceUrl: 'https://hits.test',
  bookSourceGroup: '常用',
  searchUrl: '/search?q={{key}}',
  ruleSearch: LegadoSearchRule(bookList: 'a', name: 'text', bookUrl: 'href'),
  ruleToc: LegadoTocRule(
    chapterList: '.chapter a',
    chapterName: 'text',
    chapterUrl: 'href',
  ),
);

final _others = [
  _source.copyWith(bookSourceName: '春江书社', bookSourceUrl: 'https://empty.test'),
  _source.copyWith(bookSourceName: '山海文库', bookSourceUrl: 'https://error.test'),
];

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });
  tearDown(store.resetForTest);

  testWidgets('全部和带分组前缀的导入标签均可独立选择', (tester) async {
    await store.upsertAll([
      _source.copyWith(bookSourceGroup: '全部'),
      _others.first.copyWith(bookSourceGroup: '分组 · 全部'),
      _others.last,
    ]);
    await tester.pumpWidget(const MaterialApp(home: LegadoSourceManagerPage()));
    await tester.pumpAndSettle();
    await _tap(tester, find.widgetWithText(ChoiceChip, '分组 · 全部'));
    expect(find.text('海棠书屋'), findsOneWidget);
    expect(find.text('春江书社'), findsNothing);
    await _tap(tester, find.widgetWithText(ChoiceChip, '分组 · 「分组 · 全部」'));
    expect(find.text('海棠书屋'), findsNothing);
    expect(find.text('春江书社'), findsOneWidget);
    await _tap(tester, find.widgetWithText(ChoiceChip, '全部'));
    expect(find.text('海棠书屋'), findsOneWidget);
    expect(find.text('春江书社'), findsOneWidget);
    expect(find.text('山海文库'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同名分组和启用状态分开筛选，批量禁用只修改分组内的书源', (tester) async {
    await store.upsertAll([
      _source.copyWith(bookSourceGroup: '已启用'),
      ..._others,
    ]);
    await tester.pumpWidget(const MaterialApp(home: LegadoSourceManagerPage()));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('分组 · 已启用'));
    expect(find.text('海棠书屋'), findsOneWidget);
    expect(find.text('春江书社'), findsNothing);
    await _tap(tester, find.text('多选'));
    await _tap(tester, find.text('全选'));
    await _tap(tester, find.text('禁用'));
    expect(store.findByUrl(_source.sourceId)!.enabled, isFalse);
    expect(
      store.enabledSources.map((s) => s.sourceId),
      _others.map((s) => s.sourceId),
    );
    expect(find.text('海棠书屋'), findsOneWidget);
    await _tap(tester, find.widgetWithText(ChoiceChip, '已启用'));
    expect(find.text('海棠书屋'), findsNothing);
    expect(find.text('春江书社'), findsOneWidget);
    expect(find.text('山海文库'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快速校验分别显示命中、无匹配和请求错误，单源反馈带书源名', (tester) async {
    await store.upsertAll([_source, ..._others]);
    final requests = <String>[];
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(home: LegadoSourceManagerPage()),
        );
        await tester.pumpAndSettle();
        await _tap(tester, find.text('多选'));
        await _tap(tester, find.text('全选'));
        await _tap(tester, find.byTooltip('选择校验方式'));
        await _tap(tester, find.text('快速校验搜索'));
        expect(
          requests,
          unorderedEquals(['hits.test', 'empty.test', 'error.test']),
        );
        expect(
          find.text('搜索校验完成：命中 1 个，未命中 1 个，网络或站点异常 1 个，失败 0 个'),
          findsOneWidget,
        );
        expect(find.textContaining('找到 2 本'), findsOneWidget);
        expect(find.textContaining('搜索未命中'), findsOneWidget);
        expect(find.textContaining('网络或站点异常（搜索）：连接失败'), findsOneWidget);
        expect(find.text('重试失败项'), findsOneWidget);
        expect(find.text('禁用失效源'), findsNothing);
        expect(store.checkResultOf(_source.sourceId)?.searchHitCount, 2);
        expect(store.checkResultOf(_others.first.sourceId)?.searchHitCount, 0);
        expect(
          store.checkResultOf(_others.last.sourceId)!.searchHitCount,
          isNull,
        );
        await _tap(tester, find.byTooltip('书源操作').at(1));
        await _tap(tester, find.text('快速校验搜索'));
        expect(find.textContaining('「春江书社」搜索未命中'), findsOneWidget);
        expect(find.textContaining('搜索校验完成'), findsNothing);
        expect(requests.last, 'empty.test');
        expect(store.enabledSources, hasLength(3));
        await _tap(tester, find.byTooltip('更多操作'));
        await _tap(tester, find.text('禁用当前列表的失效源'));
        expect(store.enabledSources.map((source) => source.sourceId), [
          _source.sourceId,
          _others.first.sourceId,
          _others.last.sourceId,
        ]);
        expect(store.findByUrl(_others.last.sourceId)!.groups, ['常用']);
        expect(store.findByUrl(_others.first.sourceId)!.groups, ['常用']);
      },
      () => MockClient((request) async {
        requests.add(request.url.host);
        final html = switch (request.url.host) {
          'hits.test' => '<a href="/a">春山</a><a href="/b">星辰</a>',
          'empty.test' => '<p>暂无相关书籍</p>',
          _ => throw http.ClientException('连接失败'),
        };
        return http.Response.bytes(utf8.encode(html), 200);
      }),
    );
  });

  testWidgets('快速校验区分登录和站点异常，重试仅复测异常来源且沿用快速方式', (tester) async {
    await store.upsertAll([_source, ..._others]);
    final paths = <String>[];
    var recovered = false;
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(home: LegadoSourceManagerPage()),
        );
        await tester.pumpAndSettle();
        await _tap(tester, find.byTooltip('更多操作'));
        await _tap(tester, find.text('快速校验搜索'));
        expect(find.textContaining('网络或站点异常 1 个，需要登录或验证 1 个'), findsOneWidget);
        expect(
          find.textContaining('需要登录或验证（搜索）：搜索失败（HTTP 401）'),
          findsOneWidget,
        );
        expect(
          find.textContaining('网络或站点异常（搜索）：搜索失败（HTTP 403）'),
          findsOneWidget,
        );
        expect(find.text('禁用失效源'), findsNothing);
        expect(await store.disableFailedSources(), 0);
        paths.clear();
        recovered = true;
        await _tap(tester, find.text('重试失败项'));
        expect(
          paths,
          unorderedEquals(['empty.test/search', 'error.test/search']),
        );
        expect(find.text('搜索校验完成：命中 2 个，未命中 0 个，失败 0 个'), findsOneWidget);
        expect(find.text('重试失败项'), findsNothing);
        expect(store.enabledSources, hasLength(3));
      },
      () => MockClient((request) async {
        paths.add('${request.url.host}${request.url.path}');
        if (!recovered && request.url.host != 'hits.test') {
          return http.Response(
            'denied',
            request.url.host == 'empty.test' ? 401 : 403,
          );
        }
        return http.Response('<a href="/book">Example</a>', 200);
      }),
    );
  });

  testWidgets('仅校验搜索未命中时保留响应耗时和分组，首页与管理页不报失效', (tester) async {
    await store.upsertAll([_source]);
    await const LegadoCheckOptions(steps: {LegadoCheckStep.search}).save();
    await http.runWithClient(() async {
      await tester.pumpWidget(
        const MaterialApp(home: LegadoSourceManagerPage()),
      );
      await tester.pumpAndSettle();
      await _tap(tester, find.byTooltip('批量校验失效源'));
    }, () => MockClient((_) async => http.Response('<p>nothing</p>', 200)));
    final check = store.checkResultOf(_source.sourceId)!;
    expect(check.ok, isFalse);
    expect(check.failed, isFalse);
    expect(check.searchHitCount, 0);
    expect(check.checkedGroups, isEmpty);
    expect(check.failedGroups, isEmpty);
    expect(store.sources.single.respondTime, check.elapsedMs);
    expect(store.sources.single.groups, ['常用']);
    expect(find.text('搜索校验完成：命中 0 个，未命中 1 个，失败 0 个'), findsOneWidget);
    expect(find.text('重试失败项'), findsNothing);
    expect(find.text('禁用失效源'), findsNothing);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LegadoSourceHomeBody(source: store.sources.single),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('当前 Legado 书源未配置「发现」频道'), findsOneWidget);
    expect(find.textContaining('该书源最近校验失效'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    store.resetForTest();
    await store.init();
    expect(store.sources.single.respondTime, check.elapsedMs);
    expect(store.sources.single.groups, ['常用']);
    expect(store.sources.single.enabled, isTrue);
  });

  testWidgets('完整校验保留未命中与 HTTP 503 的源，批量禁用只处理规则失效', (tester) async {
    final empty = _others.first.copyWith(bookSourceGroup: '常用,搜索目录失效');
    final offline = _others.last;
    final broken = _source.copyWith(searchUrl: '');
    await store.upsertAll([empty, offline, broken]);
    final requests = <String>[];
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(home: LegadoSourceManagerPage()),
        );
        await tester.pumpAndSettle();
        await _tap(tester, find.byTooltip('批量校验失效源'));
      },
      () => MockClient((request) async {
        requests.add('${request.url.host}${request.url.path}');
        return request.url.host == 'empty.test'
            ? http.Response('<p>nothing</p>', 200)
            : http.Response('unavailable', 503);
      }),
    );
    expect(
      requests,
      unorderedEquals(['empty.test/search', 'error.test/search']),
    );
    expect(
      find.text('批量校验完成：共 3 个，可用 0 个，搜索未命中 1 个，网络或站点异常 1 个，失效 1 个'),
      findsOneWidget,
    );
    expect(find.textContaining('搜索未命中 · '), findsOneWidget);
    expect(find.textContaining('网络或站点异常（搜索）：搜索失败（HTTP 503）'), findsOneWidget);
    expect(find.textContaining('校验失败（规则）'), findsOneWidget);
    final miss = store.checkResultOf(empty.sourceId)!;
    expect(miss.ok, isFalse);
    expect(miss.failed, isFalse);
    expect(miss.searchHitCount, 0);
    expect(miss.checkedGroups, isEmpty);
    expect(miss.failedGroups, isEmpty);
    final network = store.checkResultOf(offline.sourceId)!;
    expect(network.issue, LegadoCheckIssue.network);
    expect(network.canRetry, isTrue);
    expect(network.failedGroups, isEmpty);
    expect(store.checkResultOf(broken.sourceId)!.failedGroups, {'规则失效'});
    await _tap(tester, find.text('禁用失效源'));
    expect(store.enabledSources.map((s) => s.sourceId), [
      empty.sourceId,
      offline.sourceId,
    ]);
    expect(store.findByUrl(broken.sourceId)!.groups, contains('失效'));
    await tester.pumpWidget(const SizedBox.shrink());
    store.resetForTest();
    await store.init();
    expect(store.enabledSources.map((s) => s.sourceId), [
      empty.sourceId,
      offline.sourceId,
    ]);
    expect(store.findByUrl(offline.sourceId)!.groups, offline.groups);
    expect(store.findByUrl(offline.sourceId)!.respondTime, network.elapsedMs);
    final saved = store.enabledSources.first;
    expect(saved.sourceId, empty.sourceId);
    expect(saved.groups, empty.groups);
    expect(saved.respondTime, miss.elapsedMs);
  });

  test('空搜索不掩盖发现分支的失败，也不清除未复测的分组', () async {
    final source = _source.copyWith(
      exploreUrl: '新书::/new',
      bookSourceGroup: '常用,搜索失效,搜索目录失效,发现失效',
    );
    await store.upsertAll([source]);
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      return switch (request.url.path) {
        '/search' => http.Response('<p>nothing</p>', 200),
        '/new' => http.Response('<a href="/book">Example</a>', 200),
        '/book' => http.Response('<main></main>', 200),
        _ => throw StateError('意外请求 ${request.url}'),
      };
    });
    addTearDown(client.close);
    final result =
        await LegadoSourceProbe(service: LegadoBookService(client: client)).run(
          source,
          const LegadoCheckOptions(
            steps: {
              LegadoCheckStep.search,
              LegadoCheckStep.explore,
              LegadoCheckStep.toc,
            },
          ),
        );
    expect(paths, ['/search', '/new', '/book']);
    expect(result.failed, isTrue);
    expect(result.searchHitCount, isNull);
    expect(result.stage, '发现目录');
    expect(result.message, isNot(contains('未搜到结果')));
    expect(result.checkedGroups, {'发现失效', '发现目录失效'});
    expect(result.failedGroups, {'发现目录失效'});
    await store.recordCheckResult(result, checked: source);
    expect(store.sources.single.groups, ['常用', '搜索失效', '搜索目录失效', '发现目录失效']);
    expect(await store.disableFailedSources(), 1);
  });

  testWidgets('调试到正文时，搜索为空提示更换关键词', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: LegadoSourceDebugPage(source: _source)),
    );
    await http.runWithClient(
      () => _tap(tester, find.text('开始调试')),
      () => MockClient((_) async => http.Response('<p>nothing</p>', 200)),
    );
    expect(find.textContaining('搜索未命中 · '), findsOneWidget);
    expect(find.text('请换个关键词重试。'), findsOneWidget);
    expect(find.textContaining('失败'), findsNothing);
    expect(find.text('开始调试'), findsOneWidget);
  });

  testWidgets('搜索有结果且目录校验失败时，保持后续失败阶段和重试入口', (tester) async {
    await store.upsertAll([_source]);
    const options = LegadoCheckOptions(
      steps: {LegadoCheckStep.search, LegadoCheckStep.toc},
    );
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      final html = request.url.path == '/search'
          ? '<a href="/book">春山</a>'
          : '<main>空目录</main>';
      return http.Response.bytes(utf8.encode(html), 200);
    });
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSourceManagerPage(
          validator: (source) => LegadoSourceProbe(
            service: LegadoBookService(client: client),
          ).run(source, options),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('书源操作'));
    await _tap(tester, find.text('按设置校验'));
    expect(paths, ['/search', '/book']);
    expect(find.text('「海棠书屋」校验失败（搜索目录）'), findsOneWidget);
    expect(find.textContaining('批量校验完成'), findsNothing);
    expect(find.text('重试失败项'), findsOneWidget);
    final check = store.checkResultOf(_source.sourceId)!;
    expect(check.searchHitCount, isNull);
    expect(check.ok, isFalse);
    expect(check.stage, '搜索目录');
  });

  testWidgets('校验期间同址书源已替换时，不向用户报告旧规则通过', (tester) async {
    await store.upsertAll([_source]);
    final result = Completer<LegadoSourceCheckResult>();
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSourceManagerPage(validator: (_) => result.future),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('书源操作'));
    await tester.ensureVisible(find.text('按设置校验'));
    await tester.tap(find.text('按设置校验'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('正在校验'), findsOneWidget);
    await store.upsertAll([_source.copyWith(bookSourceName: '新版海棠')]);
    result.complete(
      LegadoSourceCheckResult(
        sourceUrl: _source.sourceId,
        ok: true,
        elapsedMs: 18,
        stage: '校验通过',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('「海棠书屋」书源已变更，未保存校验结果'), findsOneWidget);
    expect(find.text('新版海棠'), findsOneWidget);
    expect(store.checkResultOf(_source.sourceId), isNull);
  });

  testWidgets('多选期间分组消失或搜索不再匹配，自动退出并保留有效筛选', (tester) async {
    await store.upsertAll([
      _source,
      _others.first.copyWith(bookSourceGroup: '备用'),
    ]);
    await tester.pumpWidget(const MaterialApp(home: LegadoSourceManagerPage()));
    await tester.pumpAndSettle();
    await _tap(tester, find.widgetWithText(ChoiceChip, '常用'));
    await tester.longPress(find.text('海棠书屋'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个'), findsOneWidget);
    await store.setGroup(_source.sourceId, '备用');
    await tester.pumpAndSettle();
    expect(find.text('多选'), findsOneWidget);
    expect(find.text('春江书社'), findsOneWidget);
    await _tap(tester, find.byTooltip('搜索书源'));
    await tester.enterText(find.byType(TextField), '海棠');
    await tester.pumpAndSettle();
    await _tap(tester, find.text('多选'));
    await _tap(tester, find.text('全选'));
    await store.upsertAll([_source.copyWith(bookSourceName: '听风书屋')]);
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消多选'), findsNothing);
    expect(find.text('海棠'), findsOneWidget);
    expect(find.byTooltip('清空搜索'), findsOneWidget);
    expect(store.enabledSources, hasLength(2));
  });

  testWidgets('窄屏大字时整行朗读勾选状态，批量删除确认列出其余数量，取消保留选择', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    await store.upsertAll([
      _source,
      for (var i = 1; i <= 6; i++)
        _source.copyWith(
          bookSourceName: '云海书屋 $i',
          bookSourceUrl: 'https://s$i.test',
        ),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const MediaQuery(
          data: MediaQueryData(
            size: Size(320, 740),
            textScaler: TextScaler.linear(1.5),
          ),
          child: LegadoSourceManagerPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('海棠书屋'));
    await tester.pumpAndSettle();
    final name = find.text('海棠书屋');
    expect(
      tester.getSemantics(name),
      isSemantics(hasCheckedState: true, isChecked: true, hasTapAction: true),
    );
    await _tap(tester, name);
    expect(
      tester.getSemantics(name),
      isSemantics(hasCheckedState: true, isChecked: false),
    );
    expect(find.text('已选 0 个'), findsOneWidget);
    await _tap(tester, find.text('全选'));
    await _tap(tester, find.text('删除'));
    expect(find.text('删除 7 个书源？'), findsOneWidget);
    expect(find.textContaining('另有 2 个书源'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(find.text('已选 7 个'), findsOneWidget);
    expect(store.sources, hasLength(7));
    expect(tester.takeException(), isNull);
  });
}
