import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_candidates.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_switch.dart';
import 'package:fqapp/services/legado_webview_client.dart';
import 'package:fqapp/widgets/legado_switch_sheet.dart';

LegadoBookSource _source(String id) => LegadoBookSource(
  bookSourceName: '书源$id',
  bookSourceUrl: 'https://$id.example.test',
  searchUrl: '/search?q={{key}}',
  ruleSearch: const LegadoSearchRule(bookList: '.book'),
  ruleToc: const LegadoTocRule(chapterList: 'li'),
  ruleContent: const LegadoContentRule(content: 'body'),
);
final _sources = [
  for (final id in ['a', 'b', 'c', 'd']) _source(id),
];

LegadoBookItem _book(int index) => _edition(_sources[index]);

LegadoBookItem _edition(LegadoBookSource source, {String author = '作者：林一'}) {
  return LegadoBookItem(
    sourceName: source.bookSourceName,
    sourceUrl: source.sourceId,
    bookUrl: '${source.bookSourceUrl}/book',
    name: '星海Ａ：归途',
    author: author,
    lastChapter: '原记录',
  );
}

class _PreviewService extends LegadoBookService {
  int details = 0;
  int active = 0;
  int peak = 0;
  int tocRequests = 0;
  int stopped = 0;
  bool cached = false;
  final first = Completer<void>();
  Completer<void>? hold;
  String? holdSource;

  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    details++;
    active++;
    if (active > peak) peak = active;
    if (!first.isCompleted) first.complete();
    final probe = LegadoBackgroundProbe.current;
    if (probe != null) {
      unawaited(probe.abortTrigger.then((_) => stopped++));
    }
    if (holdSource == null || holdSource == source.sourceId) {
      await hold?.future;
    }
    active--;
    return book;
  }

  @override
  Future<List<LegadoChapterItem>?> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => cached ? _toc(2) : null;

  List<LegadoChapterItem> _toc(int count) => [
    for (var i = 1; i <= count; i++)
      LegadoChapterItem(index: i - 1, title: '第$i章 风', url: '/$i'),
    LegadoChapterItem(index: count, title: '下卷', url: '', isVolume: true),
  ];

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    tocRequests++;
    if (source.bookSourceName == '书源d') throw StateError('无法获取目录');
    return _toc(source.bookSourceName == '书源b' ? 2 : 3);
  }

  @override
  Future<List<LegadoChapterItem>> refreshToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) => toc(source, book);

  @override
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async => fail('只预览目录时不应试读正文');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  late _PreviewService service;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
    await store.upsertAll(_sources);
    service = _PreviewService();
  });
  tearDown(() {
    service.close();
    store.resetForTest();
  });

  test('同源重复条目补全元数据，跨源保留独立网址和来源，不合并无作者或不同作者', () async {
    final engine = AggregatedNovelSearchService(
      legadoCatalogLoader: () async => _sources,
      legadoSearchLoader: (source, _) async {
        final index = _sources.indexOf(source);
        final book = _book(index);
        return switch (index) {
          0 => [
            book,
            book.copyWith(name: '后来的标题', intro: '首版简介', tocUrl: '/toc'),
          ],
          1 => [
            book.copyWith(
              name: '《星海A归途》',
              author: '林一',
              coverUrl: 'https://b.example.test/cover',
            ),
          ],
          2 => [book.copyWith(author: '另一人')],
          _ => [
            for (final url in ['1', '2'])
              LegadoBookItem(
                sourceName: book.sourceName,
                sourceUrl: book.sourceUrl,
                bookUrl: url,
                name: book.name,
              ),
          ],
        };
      },
    );
    final streamed = <AggregatedNovelSearchEntry>[];
    final response = await engine.search(
      '星海',
      legadoOnly: true,
      onProgress: (_, _, entries, _) => streamed.addAll(entries),
    );
    expect(response.entries, hasLength(5));
    expect(streamed, hasLength(5));
    final groups = groupNovelSearchCandidates(response.entries);
    expect(groups, hasLength(4));
    final matched = groups.singleWhere((g) => g.candidates.length == 2);
    expect(matched.title, _book(0).name);
    expect(matched.candidates.first.legadoBook!.tocUrl, '/toc');
    expect(matched.candidates.last.legadoBook!.tocUrl, isEmpty);
    expect(matched.candidates.map((e) => e.candidateId), [
      _book(0).bookUrl,
      _book(1).bookUrl,
    ]);
    expect(matched.intro, '首版简介');
    expect(matched.coverUrl, 'https://b.example.test/cover');
    expect(
      groupNovelSearchCandidates(matched.candidates.reversed).single.key,
      matched.key,
    );
  });

  test('历史候选可按旧书名键恢复，评分按书和来源保留，能恢复默认', () async {
    final prefs = await SharedPreferences.getInstance();
    final original = _book(0);
    final other = _book(1);
    await prefs.setString(
      'legado.switch.candidates.v1',
      jsonEncode({
        jsonEncode(['星海ａ：归途', '林一']): [
          for (final book in [original, other])
            {
              'source': book.sourceUrl,
              'url': book.bookUrl,
              'name': book.name,
              'author': book.author,
            },
        ],
      }),
    );
    expect(await LegadoCandidates.load(original), hasLength(2));
    await LegadoCandidates.rate(original, other.sourceUrl, 1);
    expect(await LegadoCandidates.scores(other), {other.sourceUrl: 1});
    expect(
      await LegadoCandidates.scores(other.copyWith(author: '另一人')),
      isEmpty,
    );
    await LegadoCandidates.rate(original, other.sourceUrl, 0);
    expect(await LegadoCandidates.scores(original), isEmpty);
  });

  test('测速排序区分未测和实测，作者不明的候选始终单列在后', () {
    final a = _book(0);
    final b = _book(1);
    final c = _book(2);
    final d = _book(3).copyWith(author: '未核实');
    List<LegadoBookItem> ranked(LegadoSwitchSort order) =>
        LegadoCandidates.ranked(
          a,
          [a, b, c, d],
          order: order,
          scores: {a.sourceUrl: 1, d.sourceUrl: 1},
          stats: {
            a.scopedBookId: const LegadoCandidateStats(
              chapters: 7,
              latest: '甲',
            ),
            b.scopedBookId: const LegadoCandidateStats(
              chapters: 12,
              latest: '乙',
              elapsedMs: 200,
            ),
            c.scopedBookId: const LegadoCandidateStats(
              chapters: 8,
              latest: '丙',
              elapsedMs: 20,
            ),
            d.scopedBookId: const LegadoCandidateStats(
              chapters: 99,
              latest: '丁',
              elapsedMs: 1,
            ),
          },
        );
    expect(ranked(LegadoSwitchSort.score), [a, b, c, d]);
    expect(ranked(LegadoSwitchSort.chapters), [b, c, a, d]);
    expect(ranked(LegadoSwitchSort.speed), [c, b, a, d]);
  });

  test('缓存命中不记为瞬时响应，过期探测不得继续请求目录', () async {
    final coordinator = LegadoSwitch(service: service);
    service.cached = true;
    final cached = await coordinator.inspect(_book(1), isCurrent: () => true);
    expect(cached.chapters, 2);
    expect(cached.latest, '第2章 风');
    expect(cached.elapsedMs, isNull);
    expect(service.details, 0);
    service.cached = false;
    service.hold = Completer<void>();
    var current = true;
    final probe = coordinator.inspect(_book(1), isCurrent: () => current);
    await service.first.future;
    current = false;
    service.hold!.complete();
    await expectLater(probe, throwsStateError);
    expect(service.tocRequests, 0);
  });

  for (final cancel in [true, false]) {
    testWidgets('满额缓存下${cancel ? "关闭换源" : "部分失败"}仍保留本轮已核实候选', (tester) async {
      final original = _book(0);
      final oldSources = List.generate(79, (i) => _source('old$i'));
      await store.upsertAll(oldSources);
      await LegadoCandidates.save(original, oldSources.map(_edition));
      expect(await LegadoCandidates.load(original), hasLength(80));

      final slow = Completer<List<LegadoBookItem>>();
      final engine = AggregatedNovelSearchService(
        legadoCatalogLoader: () async => [
          oldSources.last,
          _sources[2],
          _sources[3],
        ],
        legadoSearchLoader: (source, _) async {
          if (source == _sources[3]) {
            if (cancel) return slow.future;
            throw StateError('来源未响应');
          }
          return [_edition(source).copyWith(lastChapter: '本轮更新')];
        },
      );
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final closed = showLegadoSwitchSheet(
        tester.element(find.byType(Scaffold)),
        source: _sources.first,
        book: original,
        service: service,
        search: engine,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('刷新书源列表'));
      await tester.pumpAndSettle();
      if (cancel) {
        expect(find.text('正在搜索 2/3 · 本次匹配 2 个'), findsOneWidget);
      } else {
        expect(find.textContaining('1 个来源未响应'), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      if (cancel) slow.complete([_book(3)]);
      await tester.pumpAndSettle();
      await closed;

      final saved = await LegadoCandidates.load(original);
      expect(saved, hasLength(80));
      expect(saved.first.scopedBookId, original.scopedBookId);
      final byId = {for (final book in saved) book.scopedBookId: book};
      expect(byId, hasLength(80));
      expect(byId[_book(2).scopedBookId]?.lastChapter, '本轮更新');
      expect(byId[_edition(oldSources.last).scopedBookId]?.lastChapter, '本轮更新');
      expect(byId, isNot(contains(_book(3).scopedBookId)));
    });
  }

  testWidgets('刷新中关闭时合并已核实候选，保留旧记录并忽略迟到响应', (tester) async {
    final original = _book(0);
    await LegadoCandidates.save(original, [_book(1)]);
    final slow = Completer<List<LegadoBookItem>>();
    final engine = AggregatedNovelSearchService(
      legadoCatalogLoader: () async => _sources.skip(1).toList(),
      legadoSearchLoader: (source, _) async {
        if (source == _sources[3]) return slow.future;
        return source == _sources[2] ? [_book(2)] : [];
      },
    );
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final closed = showLegadoSwitchSheet(
      tester.element(find.byType(Scaffold)),
      source: _sources.first,
      book: original,
      service: service,
      search: engine,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('刷新书源列表'));
    await tester.pumpAndSettle();
    expect(find.text('正在搜索 2/3 · 本次匹配 1 个'), findsOneWidget);
    expect(find.text('书源b'), findsOneWidget);
    expect(find.text('书源c'), findsOneWidget);
    expect(await LegadoCandidates.load(original), hasLength(2));
    // A result opened before aggregate search completes can still receive
    // additional metadata while this sheet is open.
    await LegadoCandidates.save(original, [
      _book(1).copyWith(lastChapter: '后台更新的章节'),
    ]);
    await tester.binding.handlePopRoute();
    slow.complete([_book(3)]);
    await tester.pumpAndSettle();
    await closed;
    final saved = await LegadoCandidates.load(original);
    expect(saved.map((e) => e.sourceName), ['书源a', '书源b', '书源c']);
    expect(saved[1].lastChapter, '后台更新的章节');
    expect(tester.takeException(), isNull);
  });

  testWidgets('只有作者未核实或部分来源失败时保留原候选，完整刷新才替换', (tester) async {
    final original = _book(0);
    await LegadoCandidates.save(original, [_book(1)]);
    var round = 0;
    final engine = AggregatedNovelSearchService(
      legadoCatalogLoader: () async => [_sources[2], _sources[3]],
      legadoSearchLoader: (source, _) async {
        if (source == _sources[3]) {
          if (round == 1) return [_edition(source, author: '')];
          if (round == 2) throw StateError('来源未响应');
          return [];
        }
        return [round == 1 ? _book(2).copyWith(author: '其他作者') : _book(2)];
      },
    );
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final closed = showLegadoSwitchSheet(
      context,
      source: _sources.first,
      book: original,
      service: service,
      search: engine,
    );
    await tester.pumpAndSettle();
    Future<List<String>> refresh() async {
      round++;
      await tester.tap(find.byTooltip('刷新书源列表'));
      await tester.pumpAndSettle();
      return (await LegadoCandidates.load(
        original,
      )).map((item) => item.sourceName).toList();
    }

    expect(await refresh(), ['书源a', '书源b']);
    expect(find.text('作者未核实，请确认章节'), findsOneWidget);
    expect(find.text('作者不一致，无法换源'), findsOneWidget);
    ListTile candidate(int index) => tester.widget<ListTile>(
      find.byKey(ValueKey('switch-${_book(index).scopedBookId}')),
    );
    expect(candidate(2).onTap, isNull);
    expect(candidate(3).onTap, isNotNull);
    expect(find.text('书源b'), findsOneWidget);
    expect(await refresh(), ['书源a', '书源b', '书源c']);
    expect(find.textContaining('1 个来源未响应'), findsOneWidget);
    expect(find.text('书源b'), findsOneWidget);
    expect(await refresh(), ['书源a', '书源c']);
    expect(find.text('书源b'), findsNothing);
    expect(find.text('书源c'), findsOneWidget);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets('换源面板尺寸变化后关闭，挂起的目录检测会被取消并清除超时计时器', (tester) async {
    service.hold = Completer<void>();
    await LegadoCandidates.save(_book(0), [_book(1)]);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final closed = showLegadoSwitchSheet(
      context,
      source: _sources.first,
      book: _book(0),
      service: service,
    );
    await tester.pumpAndSettle();
    expect(service.active, 1);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpAndSettle();
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await closed;
    expect(service.stopped, 1);
    expect(service.tocRequests, 0);
  });

  testWidgets('换源面板展示可读章数、最新章节、耗时和失败状态，能评分及切换排序', (tester) async {
    final original = _book(0);
    final b = _book(1);
    final c = _book(2);
    service.hold = Completer<void>();
    service.holdSource = c.sourceUrl;
    await LegadoCandidates.save(original, [b, c, _book(3)]);
    await tester.binding.setSurfaceSize(const Size(412, 960));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showLegadoSwitchSheet(
                context,
                source: _sources.first,
                book: original,
                service: service,
              ),
              child: const Text('打开换源'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开换源'));
    await tester.pumpAndSettle();
    expect(find.text('目录检测 2/3'), findsOneWidget);
    expect(find.textContaining('检测中…'), findsOneWidget);
    service.hold!.complete();
    await tester.pumpAndSettle();
    expect(find.text('目录响应耗时'), findsOneWidget);
    expect(find.textContaining('2 章 · '), findsOneWidget);
    expect(find.textContaining(' ms'), findsNWidgets(2));
    expect(find.text('最新：第3章 风'), findsOneWidget);
    expect(find.textContaining('目录检测失败'), findsOneWidget);
    expect(service.peak, lessThanOrEqualTo(3));
    double top(LegadoBookItem book) => tester
        .getTopLeft(find.byKey(ValueKey('switch-${book.scopedBookId}')))
        .dy;
    expect(top(c), lessThan(top(b)));
    await tester.tap(find.byKey(ValueKey('switch-score-${b.scopedBookId}')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<int>, '优先推荐'));
    await tester.pumpAndSettle();
    expect(top(b), lessThan(top(c)));
    expect((await LegadoCandidates.scores(original))[b.sourceUrl], 1);
    await tester.tap(find.byKey(const ValueKey('legado-switch-sort')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<LegadoSwitchSort>, '章节最多'),
    );
    await tester.pumpAndSettle();
    expect(top(c), lessThan(top(b)));
    await tester.binding.setSurfaceSize(const Size(320, 640));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
