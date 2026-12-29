import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_updates.dart';
import 'package:fqapp/services/legado_webview_client.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';

import 'support/fakes.dart';

const _source = LegadoBookSource(
  bookSourceUrl: 'https://updates.example.test',
  bookSourceName: '测试文本源',
  ruleToc: LegadoTocRule(
    chapterList: r'$.chapters',
    chapterName: r'$.name',
    chapterUrl: r'$.url',
    isVolume: r'$.volume',
  ),
  ruleContent: LegadoContentRule(content: r'$.body'),
);

LegadoBookItem _book(LegadoBookSource source, String key, {String? toc}) =>
    LegadoBookItem(
      sourceUrl: source.bookSourceUrl,
      sourceName: source.bookSourceName,
      bookUrl: '${source.bookSourceUrl}/book/$key',
      tocUrl: toc ?? '${source.bookSourceUrl}/toc/$key',
      name: '社区小说$key',
    );

Future<MediaItem> _remember(
  LegadoBookSource source,
  String key, {
  String? toc,
}) async {
  final book = _book(source, key, toc: toc);
  expect(await LegadoReaderBridge.rememberBook(source, book), isTrue);
  return LegadoReaderBridge.toShelfMediaItem(source, book);
}

http.Response _directory() => http.Response(
  jsonEncode({
    'chapters': [
      {'name': 'Volume', 'volume': true},
      {'name': 'A', 'url': '/a'},
      {'name': 'B', 'url': '/b'},
    ],
  }),
  200,
);

LegadoBookService _engine(MockClientHandler handler) {
  final engine = LegadoBookService(
    client: MockClient(handler),
    tocCacheDirectoryProvider: () async => null,
  );
  addTearDown(engine.close);
  return engine;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  late MemoryChapterCache cache;
  setUp(() {
    setSingleChapterPrefs({'shelfLayout': 'list'});
    store.resetForTest();
    cache = MemoryChapterCache();
  });
  tearDown(() {
    store.resetForTest();
    LegadoWebViewClient.debugHandler = null;
  });

  test('只查有映射、启用且可读的文本源，单本请求失败不影响同源其他书', () async {
    final disabled = _source.copyWith(
      bookSourceUrl: 'https://off.test',
      enabled: false,
    );
    final audio = _source.copyWith(
      bookSourceUrl: 'https://audio.test',
      bookSourceType: 1,
    );
    final removed = _source.copyWith(bookSourceUrl: 'https://deleted.test');
    await store.upsertAll([_source, disabled, audio]);
    final ok = await _remember(_source, 'ok');
    final items = [
      await _remember(disabled, 'off'),
      await _remember(audio, 'audio'),
      await _remember(removed, 'deleted'),
      LegadoReaderBridge.toShelfMediaItem(_source, _book(_source, 'missing')),
      await _remember(_source, 'fail'),
      ok,
    ];
    final requests = <String>[];
    final service = _engine((request) async {
      requests.add(request.url.path);
      if (request.url.path == '/toc/fail') return http.Response('error', 502);
      return _directory();
    });
    final counts = <String, int>{};
    await LegadoUpdates(service: service).check(
      items,
      cache: cache,
      isCurrent: (_) => true,
      onUpdated: (item, chapters) => counts[item.id] = chapters.length,
    );
    expect(requests, ['/toc/fail', '/toc/ok']);
    expect(counts, {ok.id: 2});
    expect(cache.catalogs.keys, [ok.id]);
    final chapters = cache.catalogs[ok.id]!.chapters;
    expect(chapters.map((c) => c.title), ['A', 'B']);
    expect(chapters.first.volumeName, 'Volume');
    expect(
      await service.cachedToc(_source, _book(_source, 'ok')),
      hasLength(3),
    );
  });

  test('并发只跨书源，同源串行且最多同时探测两个源', () async {
    final sources = [
      for (var i = 0; i < 4; i++)
        _source.copyWith(bookSourceUrl: 'https://source$i.test'),
    ];
    await store.upsertAll(sources);
    final books = [
      for (final source in sources)
        for (final key in ['first', 'second']) await _remember(source, key),
    ];
    var peak = 0;
    final active = <String>{};
    var sameSourceOverlap = false;
    final service = _engine((request) async {
      if (!active.add(request.url.host)) sameSourceOverlap = true;
      if (active.length > peak) peak = active.length;
      await Future<void>.delayed(Duration.zero);
      active.remove(request.url.host);
      return _directory();
    });
    await LegadoUpdates(
      service: service,
    ).check(books, cache: cache, isCurrent: (_) => true, onUpdated: (_, _) {});
    expect(peak, 2);
    expect(sameSourceOverlap, isFalse);
    expect(cache.catalogs, hasLength(8));
  });

  test('书架查更跳过 WebView，不干扰同时打开的前台页面', () async {
    await store.upsertAll([_source]);
    const web = 'https://updates.example.test/dynamic,{"webView":true}';
    final item = await _remember(_source, 'verify', toc: web);
    final calls = <String>[];
    LegadoWebViewClient.debugHandler =
        ({
          required source,
          url,
          html,
          method,
          body,
          js,
          sourceRegex,
          title,
          headers = const {},
          initialCookie = '',
          interactive = false,
        }) async {
          calls.add(url!);
          return LegadoWebViewResult(url: url, html: _directory().body);
        };
    final service = _engine((_) async => throw StateError('unexpected HTTP'));
    final background = LegadoUpdates(service: service).check(
      [item],
      cache: cache,
      isCurrent: (_) => true,
      onUpdated: (_, _) => fail('不应保存需要验证的目录'),
    );
    await LegadoWebViewClient.fetch(
      source: _source,
      url: 'https://foreground.test/',
    );
    await background;
    expect(calls, ['https://foreground.test/']);
    expect(cache.catalogs, isEmpty);
  });

  test('书源在请求中被删除，迟到响应不能覆盖目录或写入更新提示', () async {
    await store.upsertAll([_source]);
    final item = await _remember(_source, 'stale');
    final engine = _engine((request) async {
      await store.remove(_source.bookSourceUrl);
      return _directory();
    });
    var applied = false;
    await LegadoUpdates(service: engine).check(
      [item],
      cache: cache,
      isCurrent: (_) => true,
      onUpdated: (_, _) => applied = true,
    );
    expect(applied, isFalse);
    expect(cache.catalogs, isEmpty);
    expect(await engine.cachedToc(_source, _book(_source, 'stale')), isNull);
  });

  test('同源下载持有初始化状态时查更等待，结束后依次获取详情和目录', () async {
    final source = _source.copyWith(
      ruleBookInfo: const LegadoBookInfoRule(init: '@js:result'),
    );
    await store.upsertAll([source]);
    final item = await _remember(source, 'b');
    final release = Completer<void>();
    final started = Completer<void>();
    final download = LegadoBookService.withSession(source, () {
      started.complete();
      return release.future;
    });
    await started.future;
    final calls = <String>[];
    final engine = _engine((request) async {
      calls.add(request.url.path);
      return _directory();
    });
    final queued = Completer<void>();
    final update = LegadoUpdates(service: engine).check(
      [item],
      cache: cache,
      isCurrent: (_) {
        if (!queued.isCompleted) queued.complete();
        return true;
      },
      onUpdated: (_, _) {},
    );
    await queued.future;
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);
    release.complete();
    await Future.wait([download, update]);
    expect(calls, ['/book/b', '/toc/b']);
    expect(cache.catalogs.keys, [item.id]);
  });

  test('单本超时后继续查下一本，超时结果不写回任何目录', () async {
    await store.upsertAll([_source]);
    final slow = await _remember(_source, 'slow');
    final ok = await _remember(_source, 'ok');
    final delayed = Completer<http.Response>();
    final engine = _engine((request) async {
      if (request.url.path == '/toc/slow') return delayed.future;
      return _directory();
    });
    await LegadoUpdates(
      service: engine,
      timeout: const Duration(milliseconds: 150),
    ).check(
      [slow, ok],
      cache: cache,
      isCurrent: (_) => true,
      onUpdated: (_, _) {},
    );
    delayed.complete(_directory());
    await Future<void>.delayed(Duration.zero);
    expect(cache.catalogs.keys, [ok.id]);
    expect(await engine.cachedToc(_source, _book(_source, 'slow')), isNull);
  });

  group('社区小说书架角标', () {
    late Directory dir;
    setUp(() async {
      ShelfViewStore.instance.resetForTest();
      dir = await Directory.systemTemp.createTemp('legado-shelf-updates-');
      Hive.init(dir.path);
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
    });
    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    testWidgets('首次显示不请求，手动刷新显示更新且只计可读章节，不传给番茄接口', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await store.upsertAll([_source]);
      final item = await _remember(_source, 'book');
      await tester.runAsync(() async {
        await ShelfStore.instance.add(item);
        await LibraryStore.instance.addHistory({
          'id': item.id,
          'contentId': item.id,
          'source': item.source,
          'kind': 'book',
          'title': item.title,
          'episode': 0,
          'chapterCount': 1,
          'progress': 1.0,
        });
      });
      final official = <String>[];
      final community = <String>[];
      final engine = _engine((request) async {
        community.add(request.url.path);
        return _directory();
      });
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (id) async {
              official.add(id);
              return 10;
            },
            legadoUpdates: LegadoUpdates(service: engine),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(community, isEmpty);
      expect(find.textContaining('更新'), findsNothing);
      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      final completion = refresh.show();
      await pumpReaderAndSettle(tester);
      await completion;
      expect(official, isEmpty);
      expect(community, ['/toc/book']);
      expect(find.text('更新'), findsOneWidget);
      expect(cache.catalogs[item.id]!.chapters, hasLength(2));
      expect(LibraryStore.instance.historySnapshot().single['chapterCount'], 1);
      expect(tester.takeException(), isNull);
    });
  });
}
