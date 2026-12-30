import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_candidates.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/legado_switch_sheet.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';

import 'support/fakes.dart' show completeReaderIo;

LegadoBookSource _source(String host, String label) => LegadoBookSource(
  bookSourceName: label,
  bookSourceUrl: 'https://$host.test',
  searchUrl: '/search?q={{key}}',
  ruleSearch: const LegadoSearchRule(bookList: '.book'),
  ruleToc: const LegadoTocRule(chapterList: 'li'),
  ruleContent: const LegadoContentRule(content: 'body'),
);

final _original = _source('a', '原书库');
final _b = _source('b', '同名书库');
final _c = _source('c', '同名书库');
final _d = _source('d', '第四书库');
LegadoBookItem _book(LegadoBookSource source) => LegadoBookItem(
  sourceName: source.bookSourceName,
  sourceUrl: source.sourceId,
  bookUrl: '${source.sourceId}/book',
  name: '山河',
  author: '林一',
);

class _Books extends LegadoBookService {
  final requests = <String>[];
  Completer<void>? pending;
  bool failFirst = false;

  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => book;

  @override
  Future<List<LegadoChapterItem>?> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => null;

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    requests.add(source.sourceId);
    if (source.sourceId == _b.sourceId && failFirst) {
      failFirst = false;
      throw StateError('目录暂时不可用');
    }
    if (source.sourceId == _c.sourceId) await pending?.future;
    return [
      LegadoChapterItem(
        index: 0,
        title: '第一章 ${Uri.parse(source.sourceId).host}',
        url: '/1',
      ),
    ];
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
  ) async => LegadoChapterContent(
    title: chapter.title,
    paragraphs: const ['江上起了大雾。'],
    rawText: '江上起了大雾。',
  );
}

Future<void> _prepareSwitchStorage(WidgetTester tester) async {
  // The sheet reads the inventory immediately. Keep the shared Hive catalogue
  // and every callback on its queue within this widget test's lifetime.
  final cache = ChapterCacheStore.instance;
  late Directory root;
  await completeReaderIo(tester, () async {
    root = await Directory.systemTemp.createTemp('legado-interactions-');
    Hive.init(root.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await cache.cachedChapterCounts([_book(_original).scopedBookId]);
  });
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await completeReaderIo(tester, () async {
      await cache.closeForTesting();
      await Hive.close();
      await root.delete(recursive: true);
    });
  });
}

Future<void> _verifyNoChapterWrite(WidgetTester tester) async {
  late final CachedBook? saved;
  await completeReaderIo(tester, () async {
    final cache = ChapterCacheStore.instance;
    saved = await cache.savedCatalogue(_book(_b).scopedBookId);
  });
  expect(saved, isNull);
  await tester.pumpAndSettle();
  expect(find.text('已缓存 0 章'), findsWidgets);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
    await store.upsertAll([_original, _b, _c, _d]);
  });
  tearDown(store.resetForTest);

  testWidgets('作者部分命中优先于无关多源结果，源站无封面仍显示书架自选封面', (tester) async {
    await _prepareSwitchStorage(tester);
    final match = _book(_original).copyWith(name: '海风');
    final item = LegadoReaderBridge.toShelfMediaItem(_original, match);
    final cover = File('assets/branding/app_icon_source.png').absolute.path;
    await completeReaderIo(
      tester,
      () => ShelfStore.instance.updateRecord(
        ShelfRecord(
          item: item.copyWith(cover: cover),
          addedAt: DateTime.now(),
          editedFields: const {'cover'},
        ),
      ),
    );
    final engine = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [],
      shuqiSearchLoader: (_) async => {'data': []},
      legadoCatalogLoader: () async => [_b, _c, _original],
      legadoSearchLoader: (source, _) async => [
        source == _original
            ? match
            : _book(source).copyWith(name: '星河', author: '远山'),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: '林', searchService: engine),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('2 个书源'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('海风')).dy,
      lessThan(tester.getTopLeft(find.text('星河')).dy),
    );
    final image = tester.widget<ShelfCoverImage>(find.byType(ShelfCoverImage));
    expect(image.item.id, item.id);
    expect(ShelfStore.instance.editedCoverOf(image.item), cover);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同名失败来源按域名单独重试，取消保留原记录，重试其余来源不重复查询', (tester) async {
    final calls = <String>[];
    final delayed = Completer<List<LegadoBookItem>>();
    final engine = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [],
      shuqiSearchLoader: (_) async {
        calls.add('书旗');
        return {'data': []};
      },
      legadoCatalogLoader: () async => [_original, _b, _c],
      legadoSearchLoader: (source, query) async {
        calls.add(source.sourceId);
        final count = calls.where((id) => id == source.sourceId).length;
        if (source != _original && count == 1) throw StateError('暂时不可用');
        if (source == _b && count == 2) return delayed.future;
        return [_book(source)];
      },
    );
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.45;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: LegadoSearchPage(initialQuery: '山河', searchService: engine),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('4/4 个来源  ·  失败 2'), findsOneWidget);
    Future<void> retryB() async {
      await tester.tap(find.text('查看失败来源'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('重试同名书库（c.test）'), findsOneWidget);
      await tester.tap(find.byTooltip('重试同名书库（b.test）'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await retryB();
    expect(find.textContaining('重试 0/1 个来源'), findsOneWidget);
    final indicator = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(indicator.semanticsLabel, '重试进度，已完成 0 个，共 1 个来源');
    expect(indicator.value, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('4/4 个来源  ·  失败 2'), findsOneWidget);
    await retryB();
    delayed.complete([_book(_b).copyWith(name: '迟到的结果')]);
    await tester.pumpAndSettle();
    expect(find.text('迟到的结果'), findsNothing);
    expect(find.textContaining('2 个书源'), findsOneWidget);
    expect(find.textContaining('4/4 个来源  ·  失败 1'), findsOneWidget);
    await tester.tap(find.text('仅重试失败项'));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 个书源'), findsOneWidget);
    expect(find.text('查看失败来源'), findsNothing);
    expect(calls.skip(4), [_b.sourceId, _b.sourceId, _c.sourceId]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('换源失败可分别重试目录和搜索，保留已完成的目录结果与缓存候选', (tester) async {
    await _prepareSwitchStorage(tester);
    final service = _Books()..failFirst = true;
    addTearDown(service.close);
    final calls = <String>[];
    final engine = AggregatedNovelSearchService(
      legadoCatalogLoader: () async => [_b, _c, _d],
      legadoSearchLoader: (source, query) async {
        calls.add(source.sourceId);
        if (source == _d && calls.length <= 3) throw StateError('来源暂时不可用');
        return [_book(source)];
      },
    );
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final closed = showLegadoSwitchSheet(
      tester.element(find.byType(Scaffold)),
      source: _original,
      book: _book(_original),
      service: service,
      search: engine,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('目录检测失败：目录暂时不可用'), findsOneWidget);
    expect(find.text('最新：第一章 c.test'), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(640, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.binding.setSurfaceSize(null);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('重试目录'));
    await tester.tap(find.text('重试目录'));
    await tester.pumpAndSettle();
    expect(find.text('重试目录'), findsNothing);
    expect(find.text('最新：第一章 b.test'), findsOneWidget);
    expect(calls, hasLength(3));
    expect(
      service.requests,
      unorderedEquals([_b.sourceId, _c.sourceId, _b.sourceId]),
    );
    await tester.tap(find.textContaining('1 个来源未响应'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('重试第四书库（d.test）'));
    await tester.pumpAndSettle();
    expect(find.textContaining('来源未响应'), findsNothing);
    expect(find.text('3 个候选来源'), findsOneWidget);
    expect(calls.skip(3), [_d.sourceId]);
    expect(service.requests.skip(3), [_d.sourceId]);
    final saved = await LegadoCandidates.load(_book(_original));
    expect(
      saved.map((book) => book.sourceUrl),
      unorderedEquals([
        _original.sourceId,
        _b.sourceId,
        _c.sourceId,
        _d.sourceId,
      ]),
    );
    await _verifyNoChapterWrite(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await closed;
  });

  group('试读返回', () {
    testWidgets('非阅读器入口可按同名来源的域名选试读，取消不写章节和进度', (tester) async {
      await _prepareSwitchStorage(tester);
      final service = _Books();
      addTearDown(service.close);
      await tester.pumpWidget(
        MaterialApp(theme: ThemeData.dark(), home: const Scaffold()),
      );
      final closed = showLegadoSwitchSheet(
        tester.element(find.byType(Scaffold)),
        source: _original,
        book: _book(_original),
        service: service,
        search: AggregatedNovelSearchService(
          legadoCatalogLoader: () async => [_b, _c],
          legadoSearchLoader: (source, _) async => [_book(source)],
        ),
      );
      await tester.pumpAndSettle();
      for (final host in ['b.test', 'c.test']) {
        expect(find.textContaining('$host · 林一'), findsOneWidget);
      }
      await tester.binding.setSurfaceSize(const Size(320, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      final id = _book(_b).scopedBookId;
      final preview = find.byKey(ValueKey('switch-preview-$id'));
      await tester.ensureVisible(preview);
      await tester.pumpAndSettle();
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(find.textContaining('同名书库 · b.test'), findsOneWidget);
      expect(find.text('江上起了大雾。'), findsOneWidget);
      expect(find.text('确认换源').hitTestable(), findsOneWidget);
      await tester.binding.setSurfaceSize(const Size(568, 280));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('返回选源'));
      await tester.pumpAndSettle();
      expect(find.text('返回选源').hitTestable(), findsOneWidget);
      await tester.binding.setSurfaceSize(const Size(320, 700));
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      await tester.pumpAndSettle();
      await tester.tap(find.text('返回选源'));
      await tester.pumpAndSettle();
      expect(preview, findsOneWidget);
      expect(await LibraryStore.instance.historyEntry(id), isNull);
      await _verifyNoChapterWrite(tester);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await closed;
    });

    for (final duringSearch in [true, false]) {
      testWidgets(duringSearch ? '试读时继续接收迟到候选' : '仅恢复未完成的目录检测', (tester) async {
        await _prepareSwitchStorage(tester);
        final service = _Books();
        addTearDown(service.close);
        if (!duringSearch) service.pending = Completer<void>();
        final delayed = Completer<List<LegadoBookItem>>();
        final engine = AggregatedNovelSearchService(
          legadoCatalogLoader: () async => [_b, _c],
          legadoSearchLoader: (source, query) async {
            if (duringSearch && source == _c) return delayed.future;
            return [_book(source)];
          },
        );
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        final closed = showLegadoSwitchSheet(
          tester.element(find.byType(Scaffold)),
          source: _original,
          book: _book(_original),
          fromReader: true,
          service: service,
          search: engine,
        );
        await tester.pumpAndSettle();
        if (!duringSearch) expect(find.text('目录检测 1/2'), findsOneWidget);
        await tester.tap(
          find.byKey(ValueKey('switch-${_book(_b).scopedBookId}')),
        );
        await tester.pumpAndSettle();
        expect(find.text('江上起了大雾。'), findsOneWidget);
        if (duringSearch) delayed.complete([_book(_c)]);
        service.pending?.complete();
        await tester.pumpAndSettle();
        await tester.tap(find.text('返回选源'));
        await tester.pumpAndSettle();
        expect(find.text('2 个候选来源'), findsOneWidget);
        expect(find.text('最新：第一章 c.test'), findsOneWidget);
        expect(
          service.requests.where((url) => url == _b.sourceId),
          hasLength(2),
        );
        expect(
          service.requests.where((url) => url == _c.sourceId),
          hasLength(duringSearch ? 1 : 2),
        );
        expect(
          await LibraryStore.instance.historyEntry(_book(_b).scopedBookId),
          isNull,
        );
        await _verifyNoChapterWrite(tester);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await closed;
      });
    }
  });
}
