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
import 'package:fqapp/models/shelf_identity.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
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

// Simulate a lifecycle change or another cache operation while saveBook is
// awaiting disk. Keep this separate from the write-fenced variant so both
// supported cache interfaces exercise delivery recovery.
class _InterruptedUpdateCache extends MemoryChapterCache {
  Future<void> Function(CachedBook)? beforeSave;
  Future<void> Function(CachedBook)? afterSave;

  @override
  Future<void> saveBook(CachedBook book) async {
    await beforeSave?.call(book);
    await super.saveBook(book);
    await afterSave?.call(book);
  }
}

class _FencedUpdateCache extends _InterruptedUpdateCache
    implements ChapterCacheWriteFence {
  int revision = 0;

  void clear() {
    revision++;
    catalogs.clear();
    content.clear();
    pinned.clear();
  }

  @override
  ChapterCacheWriteToken writeToken(String bookId) => ChapterCacheWriteToken(
    bookId: bookId,
    clearRevision: revision,
    bookRevision: 0,
  );

  @override
  Future<bool> saveBookIfCurrent(
    CachedBook book, {
    required ChapterCacheWriteToken token,
  }) async {
    if (token.bookId != book.id || token.clearRevision != revision) {
      return false;
    }
    await saveBook(book);
    return true;
  }

  @override
  Future<bool> writeIfCurrent({
    required ChapterCacheWriteToken token,
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {
    if (token.bookId != bookId || token.clearRevision != revision) return false;
    await write(
      bookId: bookId,
      chapterId: chapterId,
      title: title,
      text: text,
      pinned: pinned,
    );
    return true;
  }
}

http.Response _chapters(String titles) => http.Response(
  jsonEncode({
    'chapters': [
      for (final title in titles.split(''))
        {'name': title, 'url': '/${title.toLowerCase()}'},
    ],
  }),
  200,
);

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

  test('写新目录时离开页面，新的查更实例重试仍报告未交付新增，成功后不重复', () async {
    await store.upsertAll([_source]);
    final item = await _remember(_source, 'interrupted');
    final disk = _InterruptedUpdateCache();
    var visible = true;
    var response = _chapters('AB');
    final engine = _engine((_) async => response);
    final rows = <LegadoUpdateResult>[];
    Future<void> check() => LegadoUpdates(service: engine).check(
      [item],
      cache: disk,
      isCurrent: (_) => visible,
      onUpdated: (_, _) {},
      onResult: rows.add,
    );
    await check();
    response = _chapters('ABC');
    disk.afterSave = (_) async {
      visible = false;
    };
    await check();
    expect(rows, hasLength(1));
    expect(disk.catalogs[item.id]!.chapters.last.title, 'C');
    disk.afterSave = null;
    visible = true;
    // A later response may add more chapters while the old report is pending.
    response = _chapters('ABCD');
    await check();
    expect(rows.last.added, [
      for (final chapter in disk.catalogs[item.id]!.chapters.skip(2))
        chapter.itemId,
    ]);
    await check();
    expect(rows.last.added, isEmpty);
  });

  test('更新书架回调中断报告后，重试仍可收到新增章节', () async {
    await store.upsertAll([_source]);
    final item = await _remember(_source, 'callback-interrupted');
    var response = _chapters('AB');
    var visible = true;
    var interrupt = false;
    final rows = <LegadoUpdateResult>[];
    final updates = LegadoUpdates(service: _engine((_) async => response));
    Future<void> check() => updates.check(
      [item],
      cache: cache,
      isCurrent: (_) => visible,
      onUpdated: (_, _) {
        if (interrupt) visible = false;
      },
      onResult: rows.add,
    );
    await check();
    response = _chapters('ABC');
    interrupt = true;
    await check();
    expect(rows, hasLength(1));
    visible = true;
    interrupt = false;
    await check();
    expect(rows.last.added, [cache.catalogs[item.id]!.chapters.last.itemId]);
  });

  test('中断后再次写盘失败，不丢失上一次尚未交付的新增 ID', () async {
    await store.upsertAll([_source]);
    final item = await _remember(_source, 'failed-retry');
    final disk = _InterruptedUpdateCache();
    var visible = true;
    var response = _chapters('AB');
    final updates = LegadoUpdates(service: _engine((_) async => response));
    final rows = <LegadoUpdateResult>[];
    Future<void> check() => updates.check(
      [item],
      cache: disk,
      isCurrent: (_) => visible,
      onUpdated: (_, _) {},
      onResult: rows.add,
    );
    await check();
    response = _chapters('ABC');
    disk.afterSave = (_) async {
      visible = false;
    };
    await check();
    visible = true;
    disk.afterSave = null;
    response = _chapters('ABCD');
    disk.beforeSave = (_) async => throw StateError('disk unavailable');
    await check();
    expect(rows.last.error, isNotNull);
    expect(disk.catalogs[item.id]!.chapters.last.title, 'C');
    disk.beforeSave = null;
    await check();
    expect(rows.last.added, [
      for (final chapter in disk.catalogs[item.id]!.chapters.skip(2))
        chapter.itemId,
    ]);
  });

  test('中断不回滚并发写入的目录，重试不恢复过期增量', () async {
    await store.upsertAll([_source]);
    final item = await _remember(_source, 'concurrent-catalogue');
    final disk = _InterruptedUpdateCache();
    var visible = true;
    var response = _chapters('AB');
    final rows = <LegadoUpdateResult>[];
    final updates = LegadoUpdates(service: _engine((_) async => response));
    Future<void> check() => updates.check(
      [item],
      cache: disk,
      isCurrent: (_) => visible,
      onUpdated: (_, _) {},
      onResult: rows.add,
    );
    await check();
    response = _chapters('ABC');
    late CachedBook concurrent;
    disk.afterSave = (book) async {
      concurrent = CachedBook(
        id: book.id,
        title: book.title,
        chapters: [
          ...book.chapters,
          Chapter(
            itemId: LegadoChapterItem(
              index: 3,
              title: 'D',
              url: 'https://updates.example.test/d',
            ).chapterId,
            title: 'D',
            volumeName: '',
          ),
        ],
      );
      disk.catalogs[book.id] = concurrent;
      visible = false;
    };
    await check();
    expect(disk.catalogs[item.id], same(concurrent));
    disk.afterSave = null;
    visible = true;
    response = _chapters('ABCD');
    await check();
    expect(rows.last.added, isEmpty);
  });

  test('缓存清理或换源使未交付增量失效，不恢复目录或已失效提示', () async {
    await store.upsertAll([_source]);
    final item = await _remember(_source, 'cleared-pending');
    final disk = _FencedUpdateCache();
    var visible = true;
    var response = _chapters('AB');
    final rows = <LegadoUpdateResult>[];
    final updates = LegadoUpdates(service: _engine((_) async => response));
    Future<void> check() => updates.check(
      [item],
      cache: disk,
      isCurrent: (_) => visible,
      onUpdated: (_, _) {},
      onResult: rows.add,
    );
    await check();
    response = _chapters('ABC');
    disk.afterSave = (_) async {
      disk.clear();
      visible = false;
    };
    await check();
    expect(disk.catalogs, isEmpty);
    disk.afterSave = null;
    visible = true;
    await check();
    expect(rows.last.baselineMissing, isTrue);
    expect(rows.last.added, isEmpty);

    response = _chapters('ABCD');
    disk.afterSave = (_) async {
      visible = false;
    };
    await check();
    disk.afterSave = null;
    // Replacing the source invalidates its pending report even when the book
    // locator and catalogue IDs are unchanged.
    await store.upsertAll([_source.copyWith(bookSourceName: '替换后的书源')]);
    visible = true;
    await check();
    expect(rows.last.added, isEmpty);
  });

  test('仅比较同一书源的可读章节 ID，改名、移动和分卷不算新增', () async {
    await store.upsertAll([_source]);
    final item = await _remember(_source, 'delta');
    final rows = <LegadoUpdateResult>[];
    var response = _directory();
    final service = LegadoUpdates(service: _engine((_) async => response));
    Future<void> refresh() => service.check(
      [item],
      cache: cache,
      isCurrent: (_) => true,
      onUpdated: (_, _) {},
      onResult: rows.add,
    );
    await refresh();
    expect(rows.single.baselineMissing, isTrue);
    expect(rows.single.added, isEmpty);
    expect(rows.single.latest, 'B');
    response = http.Response(
      jsonEncode({
        'chapters': [
          {'name': 'Volume 2', 'volume': true},
          {'name': 'B renamed', 'url': '/b'},
          {'name': 'A', 'url': '/a'},
          {'name': 'C', 'url': '/c'},
          {'name': 'Volume 3', 'volume': true},
        ],
      }),
      200,
    );
    await refresh();
    expect(rows.last.latest, 'C');
    expect(rows.last.added, [cache.catalogs[item.id]!.chapters.last.itemId]);
    await refresh();
    expect(rows.last.added, isEmpty);
    expect(rows.last.baselineMissing, isFalse);
    response = http.Response(
      '{"chapters":[{"name":"Different","url":"/replacement"}]}',
      200,
    );
    await refresh();
    expect(rows.last.added, isEmpty);
    expect(rows.last.baselineMissing, isTrue);
  });

  test('初次查更仅在原最新章名唯一匹配时提供后续增量，禁用后不能下载', () async {
    await store.upsertAll([_source]);
    final book = _book(_source, 'new').copyWith(lastChapter: 'A');
    await LegadoReaderBridge.rememberBook(_source, book);
    final item = LegadoReaderBridge.toShelfMediaItem(_source, book);
    final calls = <String>[];
    final service = LegadoUpdates(
      service: _engine((request) async {
        calls.add(request.url.path);
        return _directory();
      }),
    );
    final rows = <LegadoUpdateResult>[];
    await service.check(
      [item],
      cache: cache,
      isCurrent: (_) => true,
      onUpdated: (_, _) {},
      onResult: rows.add,
    );
    expect(rows.single.added, [cache.catalogs[item.id]!.chapters.last.itemId]);
    final newer = CachedBook(
      id: item.id,
      title: item.title,
      chapters: [
        ...cache.catalogs[item.id]!.chapters,
        Chapter(itemId: 'later', title: 'Later', volumeName: ''),
      ],
    );
    await cache.saveBook(newer);
    await expectLater(
      service.cacheAdded(rows.single, cache: cache, isCurrent: () => true),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('目录已变化'),
        ),
      ),
    );
    expect(cache.catalogs[item.id], same(newer));
    await store.setEnabled(_source.sourceId, false);
    await expectLater(
      service.cacheAdded(rows.single, cache: cache, isCurrent: () => true),
      throwsStateError,
    );
    expect(calls, ['/toc/new']);
    expect(WholeBookDownload.taskForBook(item.id), isNull);
  });

  test('没有旧目录且原最新章名重复时不猜测新增范围', () async {
    await store.upsertAll([_source]);
    final book = _book(_source, 'duplicate').copyWith(lastChapter: 'A');
    await LegadoReaderBridge.rememberBook(_source, book);
    final service = _engine(
      (_) async => http.Response(
        '{"chapters":[{"name":"A","url":"/a"},{"name":"A","url":"/a2"},'
        '{"name":"B","url":"/b"}]}',
        200,
      ),
    );
    final rows = <LegadoUpdateResult>[];
    await LegadoUpdates(service: service).check(
      [LegadoReaderBridge.toShelfMediaItem(_source, book)],
      cache: cache,
      isCurrent: (_) => true,
      onUpdated: (_, _) {},
      onResult: rows.add,
    );
    expect(rows.single.baselineMissing, isTrue);
    expect(rows.single.added, isEmpty);
    expect(rows.single.latest, 'B');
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
    final rows = <LegadoUpdateResult>[];
    await LegadoUpdates(service: service).check(
      items,
      cache: cache,
      isCurrent: (_) => true,
      onUpdated: (item, chapters) => counts[item.id] = chapters.length,
      onResult: rows.add,
    );
    expect(rows, hasLength(items.length));
    expect(rows.where((row) => row.error != null), hasLength(5));
    expect(rows.firstWhere((row) => row.item.id == ok.id).latest, 'B');
    expect(
      rows.firstWhere((row) => row.item.id == items[4].id).error,
      contains('HTTP 502'),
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
      await WholeBookDownload.cancelAndClearAll();
      await Hive.close();
      await dir.delete(recursive: true);
    });

    testWidgets('窄屏下拉显示进度，失败可换源或单独重试，保留成功项并只缓存新增章', (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await store.upsertAll([_source]);
      final book = _book(_source, 'ok').copyWith(lastChapter: 'A');
      await LegadoReaderBridge.rememberBook(_source, book);
      final ok = LegadoReaderBridge.toShelfMediaItem(_source, book);
      final problem = await _remember(_source, 'retry');
      await tester.runAsync(() async {
        await ShelfStore.instance.add(ok);
        await ShelfStore.instance.add(problem);
      });
      final calls = <String>[];
      final firstResponse = Completer<http.Response>();
      final engine = _engine((request) async {
        final path = request.url.path;
        calls.add(path);
        if (path == '/toc/retry' && !firstResponse.isCompleted) {
          return firstResponse.future;
        }
        if (path == '/b') {
          return http.Response('{"body":"New chapter text"}', 200);
        }
        return _directory();
      });
      await pumpReaderWidget(
        tester,
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: true, metered: false),
            legadoUpdates: LegadoUpdates(service: engine),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(calls, isEmpty);
      final completion = tester
          .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
          .show();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.textContaining('书源查更 '), findsOneWidget);
      firstResponse.complete(http.Response('failed', 503));
      await pumpReaderAndSettle(tester);
      await completion;
      expect(find.text('已查 2 本 · 新增 1 章 · 失败 1 本'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('legado-update-report')));
      await pumpReaderAndSettle(tester);
      expect(find.text('换源'), findsOneWidget);
      expect(find.textContaining('HTTP 503'), findsOneWidget);
      await tester.tap(find.text('仅重试失败'));
      await pumpReaderAndSettle(tester);
      expect(calls.where((path) => path == '/toc/retry'), hasLength(2));
      expect(calls.where((path) => path == '/toc/ok'), hasLength(1));
      expect(find.text('仅重试失败'), findsNothing);
      expect(find.text('最新章节 · B'), findsNWidgets(2));
      await tester.ensureVisible(find.text('缓存新增 1 章'));
      await tester.tap(find.text('缓存新增 1 章'));
      await pumpReaderAndSettle(tester);
      expect(calls.where((path) => !path.startsWith('/toc/')), ['/b']);
      expect(cache.pinned[ok.id], {
        cache.catalogs[ok.id]!.chapters.last.itemId,
      });
      expect(WholeBookDownload.taskForBook(ok.id)!.value.isCompleted, isTrue);
      await tester.tap(find.byType(CloseButton));
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const ValueKey('legado-update-report')));
      await pumpReaderAndSettle(tester);
      expect(find.text('新增 1 章已加入下载管理'), findsOneWidget);
      expect(find.text('缓存新增 1 章'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('缓存全部新增按各书自己的章节 ID 建立独立任务', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await store.upsertAll([_source]);
      final books = [
        for (final key in ['first', 'second'])
          _book(_source, key).copyWith(lastChapter: 'A'),
      ];
      for (final book in books) {
        await LegadoReaderBridge.rememberBook(_source, book);
        await tester.runAsync(() async {
          await ShelfStore.instance.add(
            LegadoReaderBridge.toShelfMediaItem(_source, book),
          );
        });
      }
      final content = <String>[];
      final engine = _engine((request) async {
        final path = request.url.path;
        if (path.startsWith('/toc/')) {
          final id = request.url.pathSegments.last;
          return http.Response(
            '{"chapters":[{"name":"A","url":"/$id/a"},{"name":"B","url":"/$id/b"}]}',
            200,
          );
        }
        content.add(path);
        return http.Response('{"body":"New chapter $path"}', 200);
      });
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: true, metered: false),
            legadoUpdates: LegadoUpdates(service: engine),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      final completion = tester
          .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
          .show();
      await pumpReaderAndSettle(tester);
      await completion;
      await tester.tap(find.byKey(const ValueKey('legado-update-report')));
      await pumpReaderAndSettle(tester);
      expect(content, isEmpty);
      await tester.tap(find.text('缓存全部新增'));
      await pumpReaderAndSettle(tester);
      expect(content, unorderedEquals(['/first/b', '/second/b']));
      for (final book in books) {
        final id = book.scopedBookId;
        expect(cache.pinned[id], {cache.catalogs[id]!.chapters.last.itemId});
        expect(WholeBookDownload.taskForBook(id)!.value.isCompleted, isTrue);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('单书快捷操作只查所选图书，关闭结果不会再次请求', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await store.upsertAll([_source]);
      final item = await _remember(_source, 'one');
      final other = await _remember(_source, 'other');
      await tester.runAsync(() async {
        await ShelfStore.instance.add(other);
        await ShelfStore.instance.add(item);
      });
      final requests = <String>[];
      final engine = _engine((request) async {
        requests.add(request.url.path);
        return _directory();
      });
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: true, metered: false),
            legadoUpdates: LegadoUpdates(service: engine),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      final key = Key('shelf-item-actions-${ShelfIdentity.contentKeyOf(item)}');
      await tester.tap(find.byKey(key));
      await pumpReaderAndSettle(tester);
      expect(requests, isEmpty);
      await tester.tap(find.text('查更'));
      await pumpReaderAndSettle(tester);
      expect(find.text('最新章节 · B'), findsOneWidget);
      expect(find.textContaining('已记录当前目录'), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(const ValueKey('legado-update-report')),
        findsOneWidget,
      );
      await tester.runAsync(() => ShelfStore.instance.toggle(item));
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const ValueKey('legado-update-report')), findsNothing);
      expect(requests, ['/toc/one']);
      expect(tester.takeException(), isNull);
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
