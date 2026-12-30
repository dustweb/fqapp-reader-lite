import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/api_client.dart' show EmptyChapterException;
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/book_export_service.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/download_manager.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_cache_batch.dart';
import 'package:fqapp/services/legado_cache_queue.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_reader_catalogue.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_history.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/legado_cache_sheet.dart';
import 'package:fqapp/widgets/shelf/shelf_book_edit_sheet.dart';

import 'support/fakes.dart';

const _source = LegadoBookSource(
  bookSourceName: '离线测试',
  bookSourceUrl: 'https://offline.example.test',
  ruleContent: LegadoContentRule(content: 'body'),
);
const _book = LegadoBookItem(
  sourceUrl: 'https://offline.example.test',
  sourceName: '离线测试',
  bookUrl: 'https://offline.example.test/book',
  name: '夜读',
);
const _toc = [
  LegadoChapterItem(index: 0, title: '上卷', url: '', isVolume: true),
  LegadoChapterItem(index: 1, title: '第一章', url: '/a'),
  LegadoChapterItem(index: 2, title: '下卷', url: '', isVolume: true),
  LegadoChapterItem(index: 3, title: '第二章', url: '/b', nextChapterUrl: '/c'),
  LegadoChapterItem(index: 4, title: '第三章', url: '/c'),
];

class _Service extends LegadoBookService {
  final requests = <int>[];
  bool emptyOnce = false;
  final statuses = <int, int>{};
  final empty = <int>{};
  final pending = <int, Completer<void>>{};

  @override
  Future<List<LegadoChapterItem>?> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => _toc;

  @override
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async {
    requests.add(chapter.index);
    if (pending[chapter.index] case final blocked?) await blocked.future;
    if (statuses[chapter.index] case final status?) {
      LegadoHttpClient.checkStatus(
        LegadoHttpResponse(
          url: chapter.url,
          statusCode: status,
          body: '',
          bodyBytes: Uint8List(0),
          headers: const {},
        ),
        '正文第 1 页',
      );
    }
    final text = emptyOnce || empty.contains(chapter.index)
        ? ''
        : '缓存正文${chapter.index}';
    emptyOnce = false;
    return LegadoChapterContent(
      title: chapter.title,
      paragraphs: [text],
      rawText: text,
    );
  }
}

Future<void> _press(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _openSheet(
  WidgetTester tester,
  _Service service,
  ChapterCache cache, {
  List<LegadoChapterItem> chapters = _toc,
  bool fromReader = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(412, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showLegadoCacheSheet(
              context,
              source: _source,
              book: _book,
              chapters: chapters,
              currentIndex: 3,
              fromReader: fromReader,
              service: service,
              cache: cache,
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await _press(tester, '打开');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sources = LegadoSourceStore.instance;
  final id = _book.scopedBookId;
  final cache = ChapterCacheStore.instance;
  final queue = LegadoCacheQueue.instance;
  late Directory root;
  late _Service service;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'reader_page_mode': 'paged'});
    root = await Directory.systemTemp.createTemp('legado-offline-');
    Hive.init(root.path);
    sources.resetForTest();
    await sources.upsertAll([_source]);
    service = _Service();
  });
  tearDown(() async {
    await WholeBookDownload.cancelAndClearAll();
    await queue.closeForTesting();
    service.close();
    await cache.closeForTesting();
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> restartQueue() async {
    await queue.closeForTesting();
    WholeBookDownload.resetForTest();
    await cache.closeForTesting();
    await queue.restore(service: service);
  }

  Future<void> createInterruptedTask() async {
    await queue.restore(service: service);
    expect(await LegadoReaderBridge.rememberBook(_source, _book), isTrue);
    final saved = LegadoReaderCatalogue(_toc).cachedBook(_book);
    await cache.saveBook(saved);
    final reversed = saved.chapters.reversed.take(2).toList();
    final task = WholeBookDownload.start(
      cache: cache,
      book: saved,
      loader: (_) async => fail('暂停后不应再请求章节'),
      readingOrder: reversed,
      startIndex: 0,
      count: reversed.length,
    );
    queue.track(task, reversed);
    WholeBookDownload.pause(id);
    expect(task.value.paused, isTrue);
    await cache.drainWritesForTesting();
  }

  test('重开 Hive 恢复倒序范围，按实际缓存补前面的缺章，完成后任务不再出现', () async {
    await createInterruptedTask();
    await cache.write(
      bookId: id,
      chapterId: _toc[3].chapterId,
      title: _toc[3].title,
      text: ChapterContent.fromPlainText(
        '已保存的第二章正文',
        illustrationsChecked: true,
      ).toCacheText(),
      pinned: true,
    );
    await restartQueue();
    final task = WholeBookDownload.taskForBook(id)!;
    expect(task.value.paused, isTrue);
    expect(task.value.completed, 1);
    expect(task.value.total, 2);
    expect(service.requests, isEmpty);
    await task.resume();
    expect(service.requests, [4]);
    expect(task.value.isCompleted, isTrue);
    expect(await cache.cachedChapterIds(id), {
      _toc[3].chapterId,
      _toc[4].chapterId,
    });
    await restartQueue();
    expect(WholeBookDownload.taskForBook(id), isNull);
  });

  test('停用书源时恢复不发请求，显式取消后重启不会复活', () async {
    await createInterruptedTask();
    await sources.setEnabled(_source.sourceId, false);
    await restartQueue();
    final task = WholeBookDownload.taskForBook(id)!;
    await task.resume();
    expect(service.requests, isEmpty);
    expect(task.value.failed, isTrue);
    await WholeBookDownload.cancel(id);
    await restartQueue();
    expect(WholeBookDownload.taskForBook(id), isNull);
  });

  testWidgets('从阅读器缓存后续章节，按实际剩余章数截断且不重复缓存当前章', (tester) async {
    await _openSheet(tester, service, MemoryChapterCache(), fromReader: true);
    expect(find.text('后续 1 章'), findsOneWidget);
    await _press(tester, '后续 1 章');
    expect(service.requests, [4]);
    expect(WholeBookDownload.taskForBook(id)!.value.total, 1);
  });

  testWidgets('书架单书菜单只读本地，窄屏大字下可查看进度、暂停并继续同一任务', (tester) async {
    final memory = MemoryChapterCache();
    final item = LegadoReaderBridge.toShelfMediaItem(_source, _book);
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    ShelfQuickAction? action;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                action = await showShelfBookQuickActions(
                  context,
                  item: item,
                  pinned: false,
                  cache: memory,
                  readingText: '第2章 · 共3章',
                );
              },
              child: const Text('操作'),
            ),
          ),
        ),
      ),
    );
    await _press(tester, '操作');
    expect(find.text('第2章 · 共3章'), findsOneWidget);
    expect(find.text('离线测试'), findsOneWidget);
    expect(find.text('尚未缓存'), findsOneWidget);
    expect(find.byTooltip('编辑封面'), findsOneWidget);
    expect(find.text('换源'), findsOneWidget);
    expect(find.text('查更'), findsOneWidget);
    expect(service.requests, isEmpty);
    final pending = service.pending[4] = Completer<void>();
    final task = LegadoCacheBatch.start(
      source: _source,
      book: _book,
      chapters: _toc,
      chapterIds: [_toc[4].chapterId],
      cache: memory,
      service: service,
    );
    await tester.pumpAndSettle();
    const toggle = Key('shelf-cache-toggle');
    await tester.ensureVisible(find.byKey(toggle));
    await tester.tap(find.byKey(toggle));
    await tester.pumpAndSettle();
    expect(task.value.paused, isTrue);
    expect(find.text('已暂停 · 0/1 章'), findsOneWidget);
    await sources.setEnabled(_source.sourceId, false);
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(find.byKey(toggle)).onPressed, isNull);
    await sources.setEnabled(_source.sourceId, true);
    pending.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(toggle));
    await tester.pumpAndSettle();
    expect(task.value.isCompleted, isTrue);
    expect(WholeBookDownload.taskForBook(id), same(task));
    expect(find.text('已缓存 1 章'), findsOneWidget);
    await _press(tester, '缓存');
    expect(action, ShelfQuickAction.cacheChapters);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从书架按历史定位，绕过分卷并缓存后续章节，停用时不联网', (tester) async {
    final memory = MemoryChapterCache();
    await completeReaderIo(tester, () async {
      await LibraryStore.instance.init();
      await LegadoReaderBridge.rememberBook(_source, _book);
      await LibraryStore.instance.addHistory({
        'id': id,
        'bookId': id,
        'kind': 'book',
        'episode': 1,
        'title': _book.name,
        'chapterId': _toc[3].chapterId,
      });
    });
    final item = LegadoReaderBridge.toShelfMediaItem(_source, _book);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showShelfLegadoCacheSheet(
                context,
                item: item,
                service: service,
                cache: memory,
              ),
              child: const Text('书架缓存'),
            ),
          ),
        ),
      ),
    );
    await _press(tester, '书架缓存');
    expect(find.text('当前第 2 章 · 第二章'), findsOneWidget);
    await _press(tester, '后续 1 章');
    expect(service.requests, [4]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await sources.setEnabled(_source.sourceId, false);
    await _press(tester, '书架缓存');
    expect(find.textContaining('原书源已停用'), findsOneWidget);
    expect(service.requests, [4]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('新增缓存保留全目录，按指定 ID 处理非连续章节，不按位置猜测缺失章节', (tester) async {
    final memory = MemoryChapterCache();
    ChapterDownload start(List<String> ids) => LegadoCacheBatch.start(
      source: _source,
      book: _book,
      chapters: _toc,
      chapterIds: ids,
      service: service,
      cache: memory,
    );
    expect(() => start(['missing']), throwsStateError);
    expect(
      () => start([_toc[1].chapterId, _toc[1].chapterId]),
      throwsStateError,
    );
    final task = start([_toc[4].chapterId, _toc[1].chapterId]);
    expect(() => start([_toc[3].chapterId]), throwsStateError);
    await tester.pump();
    expect(task.value.isCompleted, isTrue);
    expect(service.requests, [4, 1]);
    expect(memory.catalogs[id]!.chapters, hasLength(3));
    expect(memory.pinned[id], {_toc[4].chapterId, _toc[1].chapterId});
  });

  test('跨两卷缓存十二章，禁用书源重开 Hive 后同名章节、书签和续读位置仍对应原文', () async {
    final library = LibraryStore.instance;
    final marks = ReaderBookmarkStore.instance;
    await library.init();
    addTearDown(marks.drainWritesForTesting);
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: r'$.body',
        nextContentUrl: r'$.next',
      ),
    );
    await sources.upsertAll([source]);
    expect(await LegadoReaderBridge.rememberBook(source, _book), isTrue);
    final base = source.bookSourceUrl;
    final chapters = <LegadoChapterItem>[];
    for (var n = 1; n <= 12; n++) {
      if (n == 1 || n == 7) {
        chapters.add(
          LegadoChapterItem(
            index: chapters.length,
            title: n == 1 ? '上卷' : '下卷',
            url: '',
            isVolume: true,
          ),
        );
      }
      chapters.add(
        LegadoChapterItem(
          index: chapters.length,
          title: '第${(n - 1) % 6 + 1}章',
          url: '$base/$n',
          nextChapterUrl: n == 12 ? '' : '$base/${n + 1}',
        ),
      );
    }
    final requests = <String>[];
    final api = LegadoBookService(
      client: MockClient((request) async {
        final path = request.url.path;
        requests.add(path);
        final n = int.parse(request.url.pathSegments.first);
        final end = path.endsWith('/end');
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'body': end ? '章尾$n。' : '章首$n。',
              'next': end ? (n == 12 ? '' : '/${n + 1}') : '/$n/end',
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(api.close);
    final readable = chapters.where((ch) => !ch.isVolume).toList();
    final task = LegadoCacheBatch.start(
      source: source,
      book: _book,
      chapters: chapters,
      chapterIds: readable.map((ch) => ch.chapterId),
      service: api,
    );
    final stopped = Completer<void>();
    void check() {
      if (!task.value.running && !stopped.isCompleted) stopped.complete();
    }

    task.addListener(check);
    check();
    await stopped.future;
    task.removeListener(check);
    expect(task.value.isCompleted, isTrue, reason: task.value.toString());
    expect(
      requests,
      unorderedEquals([
        for (var n = 1; n <= 12; n++) ...['/$n', '/$n/end'],
      ]),
    );
    final chapter = readable[6];
    final mark = ReaderBookmark(
      bookId: id,
      chapterId: chapter.chapterId,
      title: chapter.title,
      text: '章尾7。',
      sourceOffset: 5,
      createdAt: 123,
      note: '下卷开篇',
    );
    await marks.add(mark);
    await ReaderHistory(library).save({
      'id': id,
      'bookId': id,
      'kind': 'book',
      'source': source.sourceKey,
      'time': 123,
      'chapterId': chapter.chapterId,
      'positionVersion': 2,
      'textOffset': mark.sourceOffset,
    }, requireWrite: true);

    await sources.setEnabled(source.sourceId, false);
    await queue.closeForTesting();
    WholeBookDownload.resetForTest();
    await cache.closeForTesting();
    await marks.drainWritesForTesting();
    await Hive.close();
    Hive.init(root.path);
    await library.init();
    final offline = await BookExportSourceResolver.loadCatalog(
      item: LegadoReaderBridge.toShelfMediaItem(source, _book),
      refreshDirectory: true,
    );
    expect(offline.offlineFallback, isTrue);
    expect(
      offline.chapters.map((c) => c.itemId),
      readable.map((c) => c.chapterId),
    );
    for (final (i, ch) in offline.chapters.indexed) {
      expect(ch.volumeName, i < 6 ? '上卷' : '下卷');
      final saved = await offline.chapterLoader(ch, BackendRequest());
      final body = ChapterContent.fromCacheText(saved).legacyText;
      expect(body.replaceAll(RegExp(r'\s+'), ''), '章首${i + 1}。章尾${i + 1}。');
    }
    final resume = await ReaderHistory(
      library,
    ).bookResume(id, offline.chapters);
    expect(resume?.index, 6);
    expect(resume?.history['textOffset'], mark.sourceOffset);
    expect((await marks.loadBook(id)).single.toMap(), mark.toMap());
  });

  test('分卷标题保留在目录中，正文请求使用原始章节和分页边界', () async {
    final catalogue = LegadoReaderCatalogue(_toc);
    expect(catalogue.chapters.map((c) => c.volumeName), ['上卷', '下卷', '下卷']);
    expect(catalogue.readerIndex(2), 1);
    final chapter = catalogue.chapters[1];
    expect(catalogue.tocIndex(chapter), 3);
    expect(catalogue.chapterFor(chapter.itemId), same(_toc[3]));
    expect(await catalogue.load(_source, _book, chapter, service), '缓存正文3');
    await sources.setEnabled(_source.bookSourceUrl, false);
    await expectLater(
      catalogue.load(_source, _book, chapter, service),
      throwsStateError,
    );
    await sources.remove(_source.bookSourceUrl);
    await expectLater(
      catalogue.load(_source, _book, chapter, service),
      throwsStateError,
    );
    expect(service.requests, [3]);
  });

  test('换源试读复用正文，清理时拦截迟到写入，禁用后仅导出缓存', () async {
    await LegadoReaderBridge.rememberBook(_source, _book);
    Future<bool> save(String text, ChapterCacheWriteToken token) =>
        LegadoReaderCatalogue.cacheVerifiedChapter(_book, _toc, 3, text, token);
    final stale = cache.writeToken(id);
    await cache.clear(bookId: id);
    expect(await save('过时正文', stale), isFalse);
    expect(await cache.cachedBook(id), isNull);
    await expectLater(
      save('第二章', cache.writeToken(id)),
      throwsA(isA<EmptyChapterException>()),
    );
    expect(await save('缓存正文', cache.writeToken(id)), isTrue);
    await cache.closeForTesting();
    await sources.setEnabled(_source.bookSourceUrl, false);
    final catalog = await BookExportSourceResolver.loadCatalog(
      item: LegadoReaderBridge.toShelfMediaItem(_source, _book),
      refreshDirectory: true,
    );
    expect(catalog.offlineFallback, isTrue);
    expect(catalog.chapters, hasLength(3));
    expect(catalog.cachedChapterIds, {_toc[3].chapterId});
    final saved = await catalog.chapterLoader(
      catalog.chapters[1],
      BackendRequest(),
    );
    expect(ChapterContent.fromCacheText(saved).legacyText, '缓存正文');
    await expectLater(
      catalog.chapterLoader(catalog.chapters.last, BackendRequest()),
      throwsStateError,
    );
  });

  testWidgets('自选范围补下载缺章，从当前和全本缓存复用已保存的正文', (tester) async {
    final memory = MemoryChapterCache();
    final paused = WholeBookDownload.start(
      cache: memory,
      book: CachedBook(
        id: 'shuqi:paused',
        title: '另一本书',
        chapters: LegadoReaderCatalogue(_toc).chapters,
      ),
      loader: (_) async => fail('正在操作其他书的缓存，不应启动已暂停任务'),
      startIndex: 0,
      count: 3,
    );
    WholeBookDownload.pause(paused.book.id);
    service.emptyOnce = true;
    await _openSheet(tester, service, memory);
    expect(find.textContaining('当前第 2 章'), findsOneWidget);
    final end = find.byKey(const ValueKey('legado-cache-end'));
    await tester.enterText(end, '1');
    await tester.pump();
    expect(find.textContaining('结束章不能小于起始章'), findsOneWidget);
    await tester.enterText(end, '2');
    await tester.pump();
    await _press(tester, '缓存所选范围');
    expect(WholeBookDownload.taskForBook(id)!.value.incomplete, isTrue);
    await _press(tester, '补下载缺章');
    expect(memory.pinned[id], {_toc[3].chapterId});
    expect(find.text('已选 1 章 · 可复用 1 章 · 待下载 0 章'), findsOneWidget);
    await _press(tester, '从当前章到末章');
    expect(memory.pinned[id], {_toc[3].chapterId, _toc[4].chapterId});
    expect(find.text('66%'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .semanticsValue,
      '66%',
    );
    await _press(tester, '缓存全本');
    expect(memory.pinned[id], hasLength(3));
    expect(service.requests, [3, 3, 4, 1]);
    expect(WholeBookDownload.taskForBook(id)!.value.isCompleted, isTrue);
    expect(WholeBookDownload.taskForBook(paused.book.id), same(paused));
    expect(paused.value.paused, isTrue);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(320, 640));
    await tester.pumpAndSettle();
    final start = find.byKey(const ValueKey('legado-cache-start'));
    expect(tester.getRect(start).bottom, lessThan(tester.getRect(end).top));
    expect(tester.takeException(), isNull);
    await sources.setEnabled(_source.bookSourceUrl, false);
    await tester.pumpAndSettle();
    expect(find.text('缓存全本'), findsNothing);
    expect(find.textContaining('原书源已禁用或删除'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('单章请求失败不阻断后文，重开面板仍可区分空正文并按章补下载', (tester) async {
    final memory = MemoryChapterCache();
    service.statuses[1] = 503;
    service.empty.add(3);
    await _openSheet(tester, service, memory);
    await _press(tester, '缓存全本');
    expect(memory.pinned[id], {_toc[4].chapterId});
    expect(WholeBookDownload.taskForBook(id)!.value.incomplete, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final task = DownloadManager().tasks.singleWhere(
      (task) => task.targetId == id,
    );
    expect(task.textFetchErrors[_toc[1].chapterId], contains('HTTP 503'));
    expect(task.detailText, contains('1 章请求失败，1 章正文为空'));
    await _press(tester, '打开');
    expect(find.textContaining('1 章请求失败，1 章正文为空'), findsOneWidget);
    expect(find.text('已选 2 章 · 可复用 1 章 · 待下载 1 章'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await _press(tester, '查看缺失章节（2）');
    expect(find.textContaining('HTTP 503'), findsOneWidget);
    expect(find.text('正文为空'), findsOneWidget);
    service.statuses.clear();
    service.requests.clear();
    final retry = find.byKey(
      ValueKey('retry-missing-text-${_toc[1].chapterId}'),
    );
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(service.requests, [1]);
    expect(find.textContaining('1 章正文为空'), findsOneWidget);
    expect(WholeBookDownload.taskForBook(id)!.value.textFetchErrors, isEmpty);
    service.empty.clear();
    await _press(tester, '补下载缺章');
    expect(service.requests, [1, 3]);
    expect(memory.pinned[id], hasLength(3));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _press(tester, '打开');
    expect(find.text('已缓存 3 / 3 章'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    expect(find.textContaining('查看缺失章节'), findsNothing);
  });

  testWidgets('限流立即中断，连续三章请求失败暂停后续请求，恢复时从首个失败章开始', (tester) async {
    final memory = MemoryChapterCache();
    final chapters = List.generate(
      18,
      (i) => LegadoChapterItem(index: i, title: '章$i', url: '/$i'),
    );
    service.statuses[0] = 429;
    await _openSheet(tester, service, memory, chapters: chapters);
    await _press(tester, '缓存全本');
    final task = WholeBookDownload.taskForBook(id)!;
    expect(task.value.failed, isTrue);
    expect(task.value.errorReason, contains('HTTP 429'));
    expect(service.requests.length, lessThanOrEqualTo(3));
    service.requests.clear();
    for (final chapter in chapters) {
      service.statuses[chapter.index] = 503;
    }
    await _press(tester, '重试');
    expect(task.value.failed, isTrue);
    expect(task.value.errorReason, contains('连续 3 章请求失败'));
    expect(service.requests.length, inInclusiveRange(3, 5));
    service.statuses.clear();
    service.requests.clear();
    await _press(tester, '重试');
    expect(service.requests, unorderedEquals(chapters.map((c) => c.index)));
    expect(task.value.isCompleted, isTrue);
    expect(task.value.completed, 18);
    expect(task.value.textFetchErrors, isEmpty);
  });

  testWidgets('暂停后关闭再打开可继续，停止后迟到内容不会覆盖缓存', (tester) async {
    final memory = MemoryChapterCache();
    final blocked = service.pending[3] = Completer<void>();
    await _openSheet(tester, service, memory);
    await _press(tester, '缓存全本');
    expect(memory.pinned[id], {_toc[1].chapterId});
    await _press(tester, '暂停');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _press(tester, '打开');
    expect(find.text('已暂停 1 / 3 章'), findsOneWidget);
    await _press(tester, '继续缓存');
    expect(WholeBookDownload.taskForBook(id)!.value.running, isTrue);
    await _press(tester, '停止缓存');
    blocked.complete();
    await tester.pumpAndSettle();
    expect(WholeBookDownload.taskForBook(id), isNull);
    expect(memory.pinned[id], {_toc[1].chapterId});
    expect(find.text('已缓存 1 / 3 章'), findsOneWidget);
    expect(service.requests.where((i) => i == 1), hasLength(1));
  });

  testWidgets('清除需确认，清除后重开持久缓存只移除当前来源的书', (tester) async {
    const other = 'another-source';
    // Clearing the box and rereading the inventory are two distinct I/O
    // operations. The second starts in the widget zone after the first drain.
    Future<void> waitForCount(int count) async {
      final status = find.text('已缓存 $count / 3 章');
      final timer = Stopwatch()..start();
      while (status.evaluate().isEmpty &&
          timer.elapsed < const Duration(seconds: 10)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(status, findsOneWidget);
    }

    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await completeReaderIo(tester, () async {
        await cache.closeForTesting();
        await Hive.close();
      });
    });
    await completeReaderIo(tester, () async {
      await cache.saveBook(LegadoReaderCatalogue(_toc).cachedBook(_book));
      for (final bookId in [id, other]) {
        await cache.write(
          bookId: bookId,
          chapterId: _toc[3].chapterId,
          title: '第二章',
          text: '正文',
          pinned: true,
        );
      }
    });
    await _openSheet(tester, service, cache);
    await waitForCount(1);
    await _press(tester, '清除本书缓存');
    await _press(tester, '取消');
    expect(find.text('已缓存 1 / 3 章'), findsOneWidget);
    // Even a start followed by immediate cancellation invalidates the old
    // confirmation. Neither the old nor the new task remains in the queue.
    await _press(tester, '清除本书缓存');
    WholeBookDownload.start(
      cache: cache,
      book: LegadoReaderCatalogue(_toc).cachedBook(_book),
      loader: (_) async => fail('取消后不应再请求正文'),
      startIndex: 0,
      count: 3,
    );
    final stopped = WholeBookDownload.cancel(id);
    await completeReaderIo(tester, () => stopped);
    await _press(tester, '确认清除');
    expect(find.text('缓存任务已变化，请重新确认。'), findsOneWidget);
    expect(find.text('已缓存 1 / 3 章'), findsOneWidget);
    await _press(tester, '清除本书缓存');
    await _press(tester, '确认清除');
    await waitForCount(0);
    expect(find.text('已清除本书缓存'), findsOneWidget);
    expect(find.text('清除本书缓存'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await completeReaderIo(tester, () async {
      await cache.closeForTesting();
      expect(await cache.cachedChapterIds(id), isEmpty);
      expect(await cache.cachedChapterIds(other), {_toc[3].chapterId});
    });
    await _press(tester, '打开');
    await waitForCount(0);
    expect(find.text('清除本书缓存'), findsNothing);
  });

  testWidgets('普通阅读正文落盘后，原源禁用仍能从书架续读且不联网', (tester) async {
    await completeReaderIo(tester, () async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      await LegadoReaderBridge.toggleShelf(_source, _book);
    });
    final item = LegadoReaderBridge.toShelfMediaItem(_source, _book);
    var online = true;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () => LegadoReaderBridge.openInMainReader(
                    context,
                    source: _source,
                    book: _book,
                    chapters: _toc,
                    startIndex: 3,
                    service: service,
                  ),
                  child: const Text('阅读'),
                ),
                TextButton(
                  onPressed: () => LegadoReaderBridge.openFromShelfOrHistory(
                    context,
                    item,
                    resume: true,
                    service: service,
                    connectivity: () async => (online: online, metered: false),
                  ),
                  child: const Text('书架续读'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    Future<void> read(String button) async {
      await tester.tap(find.text(button));
      final body = find.textContaining('缓存正文3', findRichText: true);
      final timer = Stopwatch()..start();
      while (body.evaluate().isEmpty &&
          timer.elapsed < const Duration(seconds: 10)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await pumpReaderAndSettle(tester);
      expect(body, findsWidgets);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.startIndex, 1);
      expect(reader.shelfItem?.source, _source.sourceKey);
    }

    await read('阅读');
    Navigator.of(tester.element(find.byType(ReaderPage))).pop();
    await pumpReaderAndSettle(tester);
    await completeReaderIo(tester, () async {
      await cache.closeForTesting();
      await sources.setEnabled(_source.bookSourceUrl, false);
      expect(await LegadoReaderBridge.savedChapterIndex(id, _toc), 3);
    });
    final before = service.requests.toList();
    await read('书架续读');
    expect(service.requests, before);
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage)).canRefreshChapter,
      isFalse,
    );
    Navigator.of(tester.element(find.byType(ReaderPage))).pop();
    await pumpReaderAndSettle(tester);
    await sources.setEnabled(_source.bookSourceUrl, true);
    online = false;
    await read('书架续读');
    expect(service.requests, before);
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage)).canRefreshChapter,
      isFalse,
    );
  });
}
