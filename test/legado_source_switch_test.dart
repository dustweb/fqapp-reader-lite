import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/plugin_novel_pages.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_candidates.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_switch.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_characters.dart';
import 'package:fqapp/services/reader_source_anchor.dart';
import 'package:fqapp/services/shelf_cover_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/legado_switch_sheet.dart';

import 'support/fakes.dart';

class _LocalIO extends HttpOverrides {}

LegadoBookSource source(String name, String url) => LegadoBookSource(
  bookSourceName: name,
  bookSourceUrl: url,
  searchUrl: '$url/search?q={{key}}',
  ruleSearch: const LegadoSearchRule(
    bookList: r'$.results[*]',
    name: r'$.name',
    author: r'$.author',
    bookUrl: r'$.url',
  ),
  ruleBookInfo: const LegadoBookInfoRule(name: 'h1@text', tocUrl: '.toc@href'),
  ruleToc: const LegadoTocRule(
    chapterList: '.chapter a',
    chapterName: 'text',
    chapterUrl: 'href',
  ),
  ruleContent: const LegadoContentRule(content: '#content@text'),
);
LegadoBookItem book(LegadoBookSource s) => LegadoBookItem(
  sourceUrl: s.bookSourceUrl,
  sourceName: s.bookSourceName,
  bookUrl: '${s.bookSourceUrl}/book',
  name: '山河录',
  author: '林一',
);
final first = source('甲书库', 'https://first.test');
final second = source('乙书库', 'https://second.test');

Future<void> _pumpSwitchReader(WidgetTester tester, Widget widget) async {
  await pumpReaderWidget(tester, widget);
  // Every ReaderPage loads the bookmark ribbon, even on a failed chapter.
  // Finish the shared queue before this test's clock and Hive box go away.
  addTearDown(
    () => completeReaderIo(
      tester,
      ReaderBookmarkStore.instance.drainWritesForTesting,
    ),
  );
}

// A route can be idle while history or chapter data is being saved to Hive.
Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final timer = Stopwatch()..start();
  while (finder.evaluate().isEmpty &&
      timer.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  if (finder.evaluate().isEmpty) {
    final visible = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data);
    fail('等待 $finder 超时，当前页面文本：${visible.join("、")}');
  }
  await pumpReaderAndSettle(tester);
  expect(finder, findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  final shelf = ShelfStore.instance;
  final library = LibraryStore.instance;
  final groups = ShelfGroupStore.instance;
  final cache = ChapterCacheStore.instance;
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('legado-switch-');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
    await store.upsertAll([first, second]);
    await library.init();
    await shelf.init();
    await groups.init();
  });
  tearDown(() async {
    await cache.closeForTesting();
    await Hive.close();
    await root.delete(recursive: true);
  });
  test('原文跨段匹配，跳过重复标题并按新版段落分隔符定位', () {
    const title = '第二章 风';
    const visible = '他伸手接过信笺，转身向山上走去。';
    const anchor = (before: '旧版的开头', after: visible, removeSameTitle: true);
    final preview = ReaderSourcePreview(
      title,
      '$title\n新版的开头\n他伸手接过信笺，\n转身向山上走去。',
      anchor: anchor,
    );
    expect(preview.matchedParagraph, 1);
    expect(preview.textOffset, '$title\n新版的开头\n'.length);
    expect(
      preview.sourceTextLength,
      '$title\n新版的开头\n他伸手接过信笺，\n转身向山上走去。'.length,
    );
    final repeated = ReaderSourcePreview(
      title,
      '$visible\n$visible',
      anchor: anchor,
    );
    expect(repeated.matchedParagraph, isNull);
    expect(repeated.textOffset, 0);
    final absent = ReaderSourcePreview(title, '完全不同的版本。', anchor: anchor);
    expect(absent.matchedParagraph, isNull);
    expect(absent.textOffset, 0);
  });

  test('同名章节用邻章确认，分卷和不可靠位置不自动选中', () {
    final chapters = [
      for (final (i, t) in ['序', '第２章 风', '第三章 雨', '第二章 风', '又一章'].indexed)
        LegadoChapterItem(index: i, title: t, url: '/$i'),
    ];
    expect(matchingLegadoChapter(chapters, '第二章 风'), isNull);
    expect(matchingLegadoChapter(chapters, '第二章 风', previous: '第3章 雨'), 3);
    expect(matchingLegadoChapter(chapters, '第五章 另一本'), isNull);
  });

  test('换源优先选择前后章均一致的唯一候选，跳过卷名且同分时仍需确认', () {
    final chapters = [
      for (final (i, title) in [
        '第一章 起',
        '第二章 风',
        '尾声',
        '第1章 起',
        '卷二',
        '第２章 风',
        '第三章 雨',
      ].indexed)
        LegadoChapterItem(
          index: i,
          title: title,
          url: '/$i',
          isVolume: title == '卷二',
        ),
    ];
    int? match() => matchingLegadoChapter(
      chapters,
      '第二章 风',
      previous: '第1章 起',
      next: '第3章 雨',
    );
    expect(match(), 5);
    chapters[2] = const LegadoChapterItem(index: 2, title: '第3章 雨', url: '/2');
    expect(match(), isNull);
  });

  test('换源不使用同链接旧标题的邻章，目录对齐后试读和进度使用同一章', () async {
    final current = book(first);
    final candidate = book(second);
    final chapter = Chapter(itemId: 'same-id', title: '第二章 风', volumeName: '');
    Future<void> saveDirectory(String title) => cache.saveBook(
      CachedBook(
        id: current.scopedBookId,
        title: current.name,
        chapters: [
          Chapter(itemId: 'before', title: '第一章 起', volumeName: ''),
          Chapter(itemId: chapter.itemId, title: title, volumeName: ''),
          Chapter(itemId: 'after', title: '第三章 雨', volumeName: ''),
        ],
      ),
    );
    await store.upsertAll([
      second.copyWith(
        ruleToc: const LegadoTocRule(
          chapterList: '.chapter a',
          chapterName: 'text',
          chapterUrl: 'href',
          isVolume: 'data-volume',
        ),
      ),
    ]);
    final calls = <String>[];
    final service = LegadoBookService(
      tocCacheDirectoryProvider: () async => null,
      client: MockClient((request) async {
        calls.add(request.url.path);
        final html = switch (request.url.path) {
          '/book' => '<h1>山河录</h1><a class="toc" href="/toc">目录</a>',
          '/toc' =>
            '<div class="chapter">'
                '<a href="/1">第一章 起</a><a href="/2">第二章 风</a><a href="/3">尾声</a>'
                '<a href="/4">第一章 起</a><a data-volume="1">第二卷</a>'
                '<a href="/5">第２章 风</a><a href="/6">第三章 雨</a></div>',
          '/5' => '<div id="content">目标章正文，他伸手接过信笺，转身向山上走去。</div>',
          _ => fail('不可试读错误的同名章'),
        };
        return http.Response(
          html,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(service.close);
    final switcher = LegadoSwitch(service: service);
    var confirmations = 0;
    Future<LegadoSwitchTarget?> prepare() => switcher.prepare(
      current: current,
      candidate: candidate,
      currentChapter: chapter,
      anchor: (
        before: '目标章正文，',
        after: '他伸手接过信笺，转身向山上走去。',
        removeSameTitle: true,
      ),
      choose: (_, _, _) async {
        confirmations++;
        return null;
      },
    );
    await saveDirectory('不同的旧标题');
    expect(await prepare(), isNull);
    expect(calls, isNot(contains('/5')));
    await saveDirectory(chapter.title);
    final target = (await prepare())!;
    expect(confirmations, 1);
    expect(target.index, 5);
    expect(calls.where((p) => p == '/5'), hasLength(1));
    await switcher.commit(first, current, target);
    final progress = (await library.historyEntry(candidate.scopedBookId))!;
    final selected = target.chapters[target.index].chapterId;
    expect(progress['chapterId'], selected);
    expect(progress['episode'], 4);
    expect(progress['textOffset'], '第２章 风\n目标章正文，'.length);
    expect(
      progress['sourceTextLength'],
      '第２章 风\n目标章正文，他伸手接过信笺，转身向山上走去。'.length,
    );
    expect(progress['progress'], greaterThan(4 / 6));
    expect(await cache.cachedChapterIds(candidate.scopedBookId), {selected});
  });

  test('同址规则导入重载后换源，试读缓存整章分页且不会串入下一章', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final url = 'http://127.0.0.1:${server.port}';
      final requests = <String>[];
      server.listen((r) async {
        requests.add(r.uri.path);
        r.response.headers.contentType = ContentType.html;
        r.response.write(switch (r.uri.path) {
          '/search' => jsonEncode({
            'results': [
              {'url': '/book', 'name': '山河录', 'author': '林一'},
            ],
          }),
          '/book' => '<h1>山河录</h1><a class="toc" href="/toc">目录</a>',
          '/toc' =>
            '<div class="chapter"><a href="/one">第一章 起</a>'
                '<a href="/two">第二章 风</a></div>',
          '/one' => '<p>清晨出发。</p><a class="next" href="/part">下一页</a>',
          '/part' => '<p>夜宿山中。</p><a class="next" href="/two">下一章</a>',
          '/two' => '<p>风过松林。</p>',
          _ => throw StateError('意外请求 ${r.uri.path}'),
        });
        await r.response.close();
      });
      final original = source('新书库', url);
      final updated = original.copyWith(
        ruleContent: const LegadoContentRule(
          content: 'p@text',
          nextContentUrl: '.next@href',
        ),
      );
      final preview = await LegadoSourceIo.preview(
        jsonEncode([original.toJson(), updated.toJson()]),
      );
      await store.importSelected(
        store.prepareImport(preview.requireSources()),
        const LegadoImportOptions(),
      );
      store.resetForTest();
      await store.init();
      final loaded = store.findByUrl(url)!;
      final svc = LegadoBookService(
        tocCacheDirectoryProvider: () async => null,
      );
      addTearDown(svc.close);
      final candidate = (await svc.search(loaded, '山河录')).single;
      final current = book(first);
      final switcher = LegadoSwitch(service: svc);
      final target = (await switcher.prepare(
        current: current,
        candidate: candidate,
        currentChapter: Chapter(itemId: 'old', title: '第一章 起', volumeName: ''),
        choose: (_, _, _) async => fail('章节应精确匹配'),
      ))!;
      await switcher.commit(first, current, target);
      final saved = await cache.read(
        bookId: target.book.scopedBookId,
        chapterId: target.chapters.first.chapterId,
      );
      expect(saved, contains('清晨出发。'));
      expect(saved, contains('夜宿山中。'));
      expect(saved, isNot(contains('风过松林。')));
      expect(requests, ['/search', '/book', '/toc', '/one', '/part']);
      final next = await svc.content(loaded, target.book, target.chapters[1]);
      expect(next.paragraphs, ['风过松林。']);
      expect(requests.last, '/two');
    }, _LocalIO());
  });

  test('真实 HTTP 目录和试读，失败保留原书，成功迁移进度、分组、置顶与编辑内容', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final other = source('丙书库', 'http://127.0.0.1:${server.port}');
      await store.upsertAll([other]);
      final requests = <String>[];
      var valid = false;
      server.listen((r) async {
        requests.add(r.uri.path);
        r.response.headers.contentType = ContentType.html;
        r.response.write(switch (r.uri.path) {
          '/search' => jsonEncode({
            'results': [
              {'url': '/book', 'name': '山河录', 'author': '林一'},
            ],
          }),
          '/book' => '<h1>山河录</h1><a class="toc" href="/toc">目录</a>',
          '/toc' =>
            '<div class="chapter"><a href="/0">前言</a><a href="/1">第一章 起</a><a href="/2">第2章 风</a></div>',
          '/2' => valid ? '<div id="content">山下的风向北吹。</div>' : '',
          _ => '',
        });
        await r.response.close();
      });
      final svc = LegadoBookService(
        tocCacheDirectoryProvider: () async => null,
      );
      try {
        final oldBook = book(first);
        final old = LegadoReaderBridge.toShelfMediaItem(first, oldBook);
        final added = DateTime.fromMillisecondsSinceEpoch(1000);
        await shelf.updateRecord(
          ShelfRecord(
            item: old.copyWith(title: '手改书名', cover: '${root.path}/custom.png'),
            addedAt: added,
            pinnedAt: 2000,
            note: '我的笔记',
            editedFields: {'title', 'cover'},
          ),
        );
        final group = await groups.addGroup('待读');
        await groups.assignMany([old], group);
        await library.addHistory({
          'id': old.id,
          'bookId': old.id,
          'kind': 'book',
          'title': old.title,
          'source': old.source,
          'contentId': old.id,
          'chapterId': 'old-id',
          'episode': 1,
          'chapterCount': 2,
          'time': 1,
          'progress': 0.6,
        });
        final candidate = (await svc.search(
          other,
          '山河录',
        )).single.copyWith(coverUrl: '${other.bookSourceUrl}/original.jpg');
        final next = LegadoReaderBridge.toShelfMediaItem(other, candidate);
        final coordinator = LegadoSwitch(service: svc);
        Future<LegadoSwitchTarget?> prepare() => coordinator.prepare(
          current: oldBook,
          candidate: candidate,
          currentChapter: Chapter(
            itemId: 'old-id',
            title: '第二章 风',
            volumeName: '',
          ),
          choose: (_, _, _) async => fail('唯一匹配时应直接定位'),
        );
        await expectLater(prepare(), throwsStateError);
        expect(shelf.containsItem(old), isTrue);
        expect(shelf.containsItem(next), isFalse);
        expect(await library.historyEntry(next.id), isNull);
        valid = true;
        final target = (await prepare())!;
        expect(target.index, 2);
        expect(requests.where((p) => p == '/2'), hasLength(2));
        expect(requests, isNot(contains('/1')));
        expect(await cache.savedCatalogue(next.id), isNull);
        await expectLater(
          coordinator.commit(
            first,
            oldBook,
            target,
            expectedProgress: {'episode': 1},
          ),
          throwsStateError,
        );
        expect(await cache.savedCatalogue(next.id), isNull);
        await coordinator.commit(first, oldBook, target);
        expect(requests.where((p) => p == '/2'), hasLength(2));
        expect(shelf.containsItem(old), isFalse);
        final record = shelf.recordOf(next)!;
        expect(record.item.title, '手改书名');
        expect(shelf.editedCoverOf(next), '${root.path}/custom.png');
        expect(
          library.historySnapshot().single['cover'],
          '${root.path}/custom.png',
        );
        expect((await library.historyEntry(next.id))!['cover'], next.cover);
        expect(
          (await library.backupSnapshot()).history.single['cover'],
          next.cover,
        );
        expect(record.addedAt, added);
        expect(record.pinnedAt, 2000);
        expect(record.note, '我的笔记');
        expect(groups.groupOf(next), group);
        expect(
          (await library.historyEntry(next.id))!['chapterId'],
          target.chapters[2].chapterId,
        );
        expect((await library.historyEntry(old.id))!['chapterId'], 'old-id');
        expect(
          await cache.read(
            bookId: next.id,
            chapterId: target.chapters[2].chapterId,
          ),
          isNotNull,
        );
        expect(
          (await LegadoReaderBridge.loadRememberedBook(next.id))!.name,
          '山河录',
        );
        await expectLater(
          coordinator.commit(first, oldBook, target),
          throwsStateError,
        );
        expect(shelf.recordOf(next)!.note, '我的笔记');
        await LegadoReaderBridge.saveShelfCover(
          next,
          const ShelfCoverDraft.link(''),
          original: record,
        );
        expect(shelf.editedCoverOf(next), isNull);
        expect(library.historySnapshot().single['cover'], next.cover);
        expect((await library.historyEntry(next.id))!['cover'], next.cover);
      } finally {
        svc.close();
        await server.close(force: true);
      }
    }, _LocalIO());
  });

  testWidgets('手动换源按章名和章序查找，重名章节显示分卷，试读原目录并保存可读序号', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final original = book(first);
    final target = book(second);
    await completeReaderIo(tester, () async {
      await store.upsertAll([
        second.copyWith(
          ruleToc: const LegadoTocRule(
            chapterList: '.chapter a',
            chapterName: 'text',
            chapterUrl: 'href',
            isVolume: 'data-volume',
          ),
        ),
      ]);
      await LegadoCandidates.save(original, [target]);
    });
    final reads = <String>[];
    final service = LegadoBookService(
      tocCacheDirectoryProvider: () async => null,
      client: MockClient((request) async {
        final path = request.url.path;
        if (path != '/book' && path != '/toc') reads.add(path);
        final html = switch (path) {
          '/book' => '<h1>山河录</h1><a class="toc" href="/toc">目录</a>',
          '/toc' =>
            '<div class="chapter"><a data-volume="1">第一卷</a>'
                '<a href="/1">相逢</a><a href="/2">别离</a>'
                '<a data-volume="1">第二卷</a><a href="/3">相逢</a></div>',
          '/3' => '<div id="content">第二卷的正文。</div>',
          _ => fail('误读了 $path'),
        };
        return http.Response(
          html,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(service.close);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final closed = showLegadoSwitchSheet(
      tester.element(find.byType(Scaffold)),
      source: first,
      book: original,
      currentChapter: Chapter(itemId: 'old', title: '相逢', volumeName: ''),
      service: service,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('switch-${target.scopedBookId}')));
    // The first sheet keeps animating until the chapter is confirmed.
    final search = find.byType(TextField);
    final timer = Stopwatch()..start();
    while (search.evaluate().isEmpty &&
        timer.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('原章节 · 相逢'), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.enterText(search, '不存在');
    await tester.pump();
    expect(find.text('没有匹配的章节'), findsOneWidget);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pump();
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '第一卷')).enabled,
      isFalse,
    );
    await tester.enterText(search, '3');
    await tester.pump();
    expect(find.text('相逢'), findsOneWidget);
    expect(find.text('章序 3 · 第二卷'), findsOneWidget);
    await tester.enterText(search, '相逢');
    await tester.pump();
    expect(find.text('章序 1 · 第一卷'), findsOneWidget);
    expect(reads, isEmpty);
    await tester.tap(find.text('章序 3 · 第二卷'));
    tester.view.resetViewInsets();
    final sheet = find.text('换源 · 山河录');
    timer.reset();
    while (sheet.evaluate().isNotEmpty &&
        timer.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(sheet, findsNothing);
    await tester.pumpAndSettle();
    await closed;
    final entry = await library.historyEntry(target.scopedBookId);
    // Both the chapter and history boxes were written from the widget clock.
    // Keep that clock running while Hive flushes the real file handles.
    await completeReaderIo(tester, () async {
      await ReaderBookmarkStore.instance.drainWritesForTesting();
      await cache.closeForTesting();
      await Hive.close();
    });
    expect(entry!['episode'], 2);
    expect(reads, ['/3']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('换源时取消覆盖已有进度，保留目标版本的离线目录和下载正文', (tester) async {
    final original = book(first);
    final target = book(second);
    final id = target.scopedBookId;
    final chapterId = const LegadoChapterItem(
      index: 0,
      title: '第一章',
      url: 'https://second.test/1',
    ).chapterId;
    final cached = CachedBook(
      id: id,
      title: target.name,
      chapters: [
        Chapter(itemId: chapterId, title: '旧章节名', volumeName: ''),
        Chapter(itemId: 'old-only', title: '旧版后记', volumeName: ''),
      ],
    );
    await completeReaderIo(tester, () async {
      await LegadoCandidates.save(original, [target]);
      await cache.saveBook(cached);
      await cache.write(
        bookId: id,
        chapterId: chapterId,
        title: '旧章节名',
        text: '已下载的旧正文',
        pinned: true,
      );
      await library.addHistory({
        'id': id,
        'bookId': id,
        'kind': 'book',
        'title': target.name,
        'source': second.sourceKey,
        'contentId': id,
        'chapterId': 'old-only',
        'episode': 1,
        'chapterCount': 2,
        'time': 1,
        'progress': 0.6,
      });
    });
    final service = LegadoBookService(
      tocCacheDirectoryProvider: () async => null,
      client: MockClient((request) async {
        final html = switch (request.url.path) {
          '/book' => '<h1>山河录</h1><a class="toc" href="/toc">目录</a>',
          '/toc' => '<div class="chapter"><a href="/1">第一章</a></div>',
          '/1' => '<div id="content">重新获取的试读正文</div>',
          _ => fail('意外请求 ${request.url}'),
        };
        return http.Response(
          html,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(service.close);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final closed = showLegadoSwitchSheet(
      context,
      source: first,
      book: original,
      service: service,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('switch-$id')));
    // The progress indicator under the dialog keeps animating.
    final dialog = find.text('目标书源已有阅读记录');
    final timer = Stopwatch()..start();
    while (dialog.evaluate().isEmpty &&
        timer.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(dialog, findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('换源 · 山河录'), findsOneWidget);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await closed;
    late final CachedBook? catalogue;
    late final String? chapter;
    late final Map<String, dynamic>? progress;
    await completeReaderIo(tester, () async {
      catalogue = await cache.savedCatalogue(id);
      chapter = await cache.read(bookId: id, chapterId: chapterId);
      progress = await library.historyEntry(id);
    });
    expect(catalogue!.toMap(), cached.toMap());
    expect(chapter, '已下载的旧正文');
    expect(progress!['chapterId'], 'old-only');
  });

  test('候选持久化后重新过滤停用、删除及不同作者版本', () async {
    await LegadoCandidates.save(book(first), [
      book(second),
      book(source('丙', 'https://third.test')).copyWith(author: '其他'),
    ]);
    store.resetForTest();
    expect(await LegadoCandidates.load(book(first)), hasLength(2));
    await store.setEnabled(second.bookSourceUrl, false);
    expect((await LegadoCandidates.load(book(first))).single.sourceName, '甲书库');
    await store.remove(first.bookSourceUrl);
    expect(await LegadoCandidates.load(book(first)), isEmpty);
  });

  testWidgets('桌面阅读器显示书源与磁盘缓存状态，按钮传递当前章节', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.binding.setSurfaceSize(const Size(1280, 840));
    setSingleChapterPrefs({
      'reader_page_mode': 'paged',
      'reader_desktop_sidebar_open': true,
    });
    final original = book(first);
    final actions = <String>[];
    await _pumpSwitchReader(
      tester,
      MaterialApp(
        home: ReaderPage(
          bookId: original.scopedBookId,
          title: original.name,
          shelfItem: LegadoReaderBridge.toShelfMediaItem(first, original),
          chapters: [Chapter(itemId: 'current', title: '第一章', volumeName: '')],
          startIndex: 0,
          localOnly: true,
          readerStore: MemoryReaderStore(),
          chapterCache: MemoryChapterCache(),
          chapterLoader: (_) async => '山中起了大雾。',
          onCacheBook: (_, chapter) async =>
              actions.add('cache-${chapter.itemId}'),
          onSwitchBookSource: (_, chapter, anchor) async =>
              actions.add('switch-${chapter.itemId}'),
        ),
      ),
    );
    final surface = find.byKey(const Key('reader-page-surface'));
    await _waitFor(tester, surface);
    // The first click dismisses the unpinned desktop directory.
    final directory = find.byKey(const Key('reader-desktop-chapter-sidebar'));
    expect(directory, findsOneWidget);
    await tester.tap(surface, kind: PointerDeviceKind.mouse);
    await pumpReaderAndSettle(tester);
    expect(directory, findsNothing);
    await tester.tap(surface, kind: PointerDeviceKind.mouse);
    await _waitFor(tester, find.text('本章已缓存'));
    await tester.tap(find.byKey(const Key('reader-source-cache')));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const Key('reader-source-name')));
    await pumpReaderAndSettle(tester);
    expect(actions, ['cache-current', 'switch-current']);
  });

  testWidgets('正文 503 可直接换源，取消试读不写目标缓存或进度', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.45;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final original = book(first);
    final target = book(second);
    final service = LegadoBookService(
      tocCacheDirectoryProvider: () async => null,
      client: MockClient((request) async {
        if (request.url.host == 'first.test') {
          return http.Response('private', 503);
        }
        final body = switch (request.url.path) {
          '/book' => '<h1>山河录</h1><a class="toc" href="/toc">目录</a>',
          '/toc' => '<div class="chapter"><a href="/1">第一章</a></div>',
          '/1' => '<div id="content">新书源的试读正文。</div>',
          _ => fail('意外请求 ${request.url}'),
        };
        return http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(service.close);
    await completeReaderIo(
      tester,
      () => LegadoCandidates.save(original, [target]),
    );
    await _pumpSwitchReader(
      tester,
      MaterialApp(theme: ThemeData.dark(), home: const Scaffold()),
    );
    unawaited(
      LegadoReaderBridge.openInMainReader(
        tester.element(find.byType(Scaffold)),
        source: first,
        book: original,
        chapters: const [
          LegadoChapterItem(
            index: 0,
            title: '第一章',
            url: 'https://first.test/1',
          ),
        ],
        service: service,
      ),
    );
    final action = find.byKey(const ValueKey('reader-error-switch-source'));
    await _waitFor(tester, action);
    expect(find.textContaining('HTTP 503'), findsOneWidget);
    expect(find.textContaining('Bad state'), findsNothing);
    expect(find.textContaining('当前书源 · 甲书库'), findsOneWidget);
    await tester.tap(action);
    final candidate = find.byKey(ValueKey('switch-${target.scopedBookId}'));
    await _waitFor(tester, candidate);
    await tester.ensureVisible(candidate);
    await tester.tap(candidate);
    await _waitFor(tester, find.text('新书源的试读正文。'));
    await tester.tap(find.text('返回选源'));
    await pumpReaderAndSettle(tester);
    expect(candidate, findsOneWidget);
    late final CachedBook? saved;
    late final Map<String, dynamic>? progress;
    await completeReaderIo(tester, () async {
      saved = await cache.savedCatalogue(target.scopedBookId);
      progress = await library.historyEntry(target.scopedBookId);
    });
    expect(saved, isNull);
    expect(progress, isNull);
    expect(tester.takeException(), isNull);
  });

  for (final fromReader in [false, true]) {
    testWidgets(
      fromReader
          ? '阅读器换源替换当前路由，返回时直接显示新来源的详情'
          : '详情使用已保存候选换源后关闭面板，按新目录继续阅读匹配章节',
      (tester) async {
        final preferences = await SharedPreferences.getInstance();
        await preferences.setString('reader_page_mode', 'paged');
        await tester.binding.setSurfaceSize(const Size(400, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        Future<void> waitFor(Finder finder) => _waitFor(tester, finder);

        final original = book(first);
        final target = book(second);
        const firstPrefix = '天还没有亮，夜色渐渐褪去。';
        const otherPrefix = '乙书库的风吹过山河。';
        const sharedText = '他独自走过曲折的山路，在溪流边停了下来。';
        var targetReads = 0;
        final service = LegadoBookService(
          tocCacheDirectoryProvider: () async => null,
          client: MockClient((request) async {
            final isTarget = request.url.host == 'second.test';
            if (isTarget && request.url.path == '/2') targetReads++;
            final html = switch (request.url.path) {
              '/book' => '<h1>山河录</h1><a class="toc" href="/toc">目录</a>',
              '/toc' =>
                '<div class="chapter">'
                    '${isTarget ? '<a href="/0">序言</a>' : ''}'
                    '<a href="/1">第一章 起</a><a href="/2">第二章 风</a></div>',
              '/2' =>
                '<div id="content">${isTarget ? otherPrefix : firstPrefix}$sharedText</div>',
              _ => '<div id="content">其他章节。</div>',
            };
            return http.Response(
              html,
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }),
        );
        addTearDown(service.close);
        await completeReaderIo(tester, () async {
          await LegadoCandidates.save(original, [target]);
          await library.addHistory({
            'id': original.scopedBookId,
            'bookId': original.scopedBookId,
            'kind': 'book',
            'title': original.name,
            'source': first.sourceKey,
            'contentId': original.scopedBookId,
            'chapterId': const LegadoChapterItem(
              index: 1,
              title: '第二章 风',
              url: 'https://first.test/2',
            ).chapterId,
            'episode': 1,
            'chapterCount': 2,
            if (fromReader) ...{
              'positionVersion': 2,
              'textOffset': '第二章 风\n$firstPrefix'.length,
            },
            'time': 1,
            'progress': 0.6,
          });
        });
        await _pumpSwitchReader(
          tester,
          MaterialApp(
            home: LegadoBookDetailPage(
              source: first,
              book: original,
              service: service,
            ),
          ),
        );
        await waitFor(find.text('继续阅读 · 第2章'));
        expect(find.textContaining('书源：甲书库'), findsOneWidget);
        if (fromReader) {
          await tester.tap(find.text('继续阅读 · 第2章'));
          final surface = find.byKey(const ValueKey('reader-page-surface'));
          await waitFor(surface);
          expect(
            tester.widget<ReaderPage>(find.byType(ReaderPage)).bookId,
            original.scopedBookId,
          );
          await tester.tapAt(tester.getRect(surface).center);
          await pumpReaderAndSettle(tester);
          await waitFor(find.text('本章已缓存'));
          expect(
            find.byKey(const ValueKey('reader-source-name')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const ValueKey('reader-header-more')));
          await pumpReaderAndSettle(tester);
          await tester.tap(find.byKey(const ValueKey('reader-switch-source')));
        } else {
          await tester.tap(find.byKey(const Key('legado-detail-switch')));
        }
        await waitFor(find.text('1 个候选来源'));
        await tester.tap(find.byKey(ValueKey('switch-${target.scopedBookId}')));
        if (fromReader) {
          await waitFor(find.byKey(const ValueKey('legado-chapter-preview')));
          expect(find.text('$otherPrefix$sharedText'), findsOneWidget);
          expect(find.textContaining('已定位到原文段落'), findsOneWidget);
          expect(targetReads, 1);
          await tester.tap(find.byKey(const ValueKey('legado-confirm-switch')));
        } else {
          await waitFor(find.text('继续阅读 · 第3章'));
          expect(find.text('换源 · 山河录'), findsNothing);
          expect(find.textContaining('书源：乙书库'), findsOneWidget);
          await tester.tap(find.text('继续阅读 · 第3章'));
        }
        await waitFor(find.textContaining('乙书库的风吹过山河。', findRichText: true));
        expect(find.text('换源 · 山河录'), findsNothing);
        expect(targetReads, 1);
        final migrated = (await library.historyEntry(target.scopedBookId))!;
        expect(migrated['episode'], 2);
        expect(library.historySnapshot().map((entry) => entry['id']), [
          target.scopedBookId,
        ]);
        if (fromReader) {
          expect(migrated['textOffset'], '第二章 风\n$otherPrefix'.length);
        }
        final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
        expect(reader.bookId, target.scopedBookId);
        expect(reader.startIndex, 2);
        expect(reader.chapters[2].title, '第二章 风');
        expect(find.byType(ReaderPage, skipOffstage: false), findsOneWidget);
        // Both editions share a character profile. Disposing the previous
        // reader must leave the replacement's profile active.
        expect(
          ReaderCharacterStore.instance.activeWork,
          ReaderCharacterProfile.keyFor(target.name, target.author),
        );
        Navigator.of(tester.element(find.byType(ReaderPage))).pop();
        await pumpReaderAndSettle(tester);
        expect(ReaderCharacterStore.instance.activeWork, isNull);
        expect(find.textContaining('书源：乙书库'), findsOneWidget);
        expect(find.text('继续阅读 · 第3章'), findsOneWidget);
      },
    );
  }

  testWidgets('阅读器连续换源两次，翻章返回后详情按最终阅读位置续读', (tester) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('reader_page_mode', 'paged');
    final third = source('丙书库', 'https://third.test');
    final original = book(first);
    final service = LegadoBookService(
      tocCacheDirectoryProvider: () async => null,
      client: MockClient((request) async {
        final html = switch (request.url.path) {
          '/book' => '<h1>山河录</h1><a class="toc" href="/toc">目录</a>',
          '/toc' =>
            '<div class="chapter"><a href="/1">第一章 起</a>'
                '<a href="/2">第二章 风</a></div>',
          '/1' => '<div id="content">${request.url.host} 山路起点。</div>',
          '/2' => '<div id="content">山风吹过松林。</div>',
          _ => throw StateError('意外请求 ${request.url}'),
        };
        return http.Response(
          html,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(service.close);
    await completeReaderIo(tester, () async {
      await store.upsertAll([third]);
      await LegadoCandidates.save(original, [book(second), book(third)]);
    });
    await _pumpSwitchReader(
      tester,
      MaterialApp(
        home: LegadoBookDetailPage(
          source: first,
          book: original,
          service: service,
        ),
      ),
    );
    Future<void> waitFor(Finder finder) => _waitFor(tester, finder);
    Future<void> showControls() async {
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('reader-page-surface'))),
      );
      await pumpReaderAndSettle(tester);
    }

    await waitFor(find.text('开始阅读'));
    await tester.tap(find.text('开始阅读'));
    await waitFor(find.textContaining('first.test 山路起点', findRichText: true));
    for (final edition in [second, third]) {
      final targetId = book(edition).scopedBookId;
      await showControls();
      await tester.tap(find.byKey(const ValueKey('reader-header-more')));
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const ValueKey('reader-switch-source')));
      final candidate = find.byKey(ValueKey('switch-$targetId'));
      await waitFor(candidate);
      await tester.ensureVisible(candidate);
      await tester.tap(candidate);
      final confirm = find.byKey(const ValueKey('legado-confirm-switch'));
      await waitFor(confirm);
      await tester.tap(confirm);
      await pumpReaderAndSettle(tester);
      // The preview already contains the target chapter. Wait until the
      // replacement reader owns the text before interacting with its controls.
      await waitFor(
        find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is ReaderPage && widget.bookId == targetId,
          ),
          matching: find.textContaining('山路起点', findRichText: true),
        ),
      );
    }
    await showControls();
    await tester.tap(find.byKey(const ValueKey('reader-next-chapter')));
    await waitFor(find.textContaining('山风吹过松林', findRichText: true));
    Navigator.of(tester.element(find.byType(ReaderPage))).pop();
    await waitFor(find.text('继续阅读 · 第2章'));
    expect(find.textContaining('书源：丙书库'), findsOneWidget);
    expect(
      (await library.historyEntry(book(third).scopedBookId))!['episode'],
      1,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('慢源未完成时可见首条，完成后同书合并并可展开', (tester) async {
    final slow = Completer<List<LegadoBookItem>>();
    final engine = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [],
      legadoCatalogLoader: () async => [first, second],
      shuqiSearchLoader: (_) async => {'data': []},
      legadoSearchLoader: (s, _) =>
          s == first ? Future.value([book(s)]) : slow.future,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: '山河', searchService: engine),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('山河录'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.textContaining('2/3 个来源'), findsOneWidget);
    slow.complete([book(second).copyWith(name: '《山河录》', author: '作者：林一')]);
    await tester.pumpAndSettle();
    expect(find.textContaining('共 1 本'), findsOneWidget);
    await tester.tap(find.textContaining('2 个书源'));
    await tester.pumpAndSettle();
    expect(find.text('乙书库'), findsOneWidget);
  });

  testWidgets('插件搜索切换到 Legado 后替换页面', (t) async {
    const plugin = InstalledPlugin(
      id: 'test.plugin',
      name: '测试插件',
      version: '1.0.0',
      author: 'test',
      description: '',
      zipPath: 'sample.zip',
      capabilities: ['search', 'detail', 'chapters', 'content'],
      httpHosts: [],
      signedRequestHosts: [],
      trustLevel: 'third_party',
      enabled: true,
    );
    await PluginManager.instance.setActiveSource(null);
    await t.pumpWidget(
      const MaterialApp(home: PluginNovelSearchPage(plugin: plugin)),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('测试插件'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('乙书库'));
    await t.tap(find.text('乙书库'));
    await t.pumpAndSettle();
    expect(
      t.widget<LegadoSearchPage>(find.byType(LegadoSearchPage)).initialSource,
      second,
    );
    expect(find.byType(PluginNovelSearchPage), findsNothing);
  });
}
