import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_reader_catalogue.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/shelf_cover_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/detail/legado_book_directory.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';

import 'support/fakes.dart'
    show
        MemoryChapterCache,
        completeReaderIo,
        disposeReaderPortTestConfiguration,
        prepareReaderPortTestConfiguration,
        pumpReaderAndSettle;

const _source = LegadoBookSource(
  bookSourceUrl: 'https://directory.example.test',
  bookSourceName: '目录测试',
  ruleToc: LegadoTocRule(chapterList: 'li'),
  ruleContent: LegadoContentRule(content: 'body'),
);
const _book = LegadoBookItem(
  sourceUrl: 'https://directory.example.test',
  sourceName: '目录测试',
  bookUrl: 'https://directory.example.test/book',
  name: '夜行',
  author: '林一',
  intro: '第一行\n第二行\n第三行\n第四行\n完整简介的最后一行。',
);

final _chapters = [
  for (int number = 1; number <= 256; number++) ...[
    if (number == 1 || number == 129)
      LegadoChapterItem(
        index: number == 1 ? 0 : 129,
        title: number == 1 ? '上卷' : '下卷',
        url: '',
        isVolume: true,
      ),
    LegadoChapterItem(
      index: number < 129 ? number : number + 1,
      title: number == 1 || number == 129 ? '初见' : '第$number章',
      url: '/chapter/$number',
    ),
  ],
];

class _Service extends LegadoBookService {
  int loads = 0;
  int refreshes = 0;
  Completer<void>? directoryReady;

  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => book;

  @override
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async => LegadoChapterContent(
    title: chapter.title,
    paragraphs: const ['试读正文。'],
    rawText: '试读正文。',
  );

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    loads++;
    await directoryReady?.future;
    return _chapters;
  }

  @override
  Future<List<LegadoChapterItem>> refreshToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    refreshes++;
    if (refreshes == 1) throw StateError('目录请求失败');
    if (refreshes == 2) return [_chapters.first];
    return [_chapters[129], _chapters[201]];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);
  final cache = ChapterCacheStore.instance;
  final id = _book.scopedBookId;
  late Directory root;
  late _Service service;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('legado-directory-');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
    await LegadoSourceStore.instance.upsertAll([_source]);
    await ShelfStore.instance.init();
    await LibraryStore.instance.init();
    await LibraryStore.instance.addHistory({
      'id': id,
      'bookId': id,
      'contentId': id,
      'title': _book.name,
      'kind': 'book',
      'source': _source.sourceKey,
      'chapterId': _chapters[201].chapterId,
      'episode': 199,
      'chapterCount': 256,
      'progress': 0.75,
      'time': DateTime.now().millisecondsSinceEpoch,
    });
    await cache.saveBook(LegadoReaderCatalogue(_chapters).cachedBook(_book));
    await cache.write(
      bookId: id,
      chapterId: _chapters[201].chapterId,
      title: _chapters[201].title,
      text: '已缓存的正文。',
    );
    service = _Service();
  });

  tearDown(() async {
    service.close();
    await root.delete(recursive: true);
  });

  void closeStoreAfterTest(WidgetTester tester) {
    // The directory can start a lazy Hive read in the widget zone. Drain
    // streams and close their boxes while that zone is still pumping.
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await completeReaderIo(tester, () async {
        await cache.closeForTesting();
        await Hive.close();
      });
    });
  }

  Future<void> openDetail(WidgetTester tester) async {
    closeStoreAfterTest(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoBookDetailPage(
          source: _source,
          book: _book,
          service: service,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('继续阅读 · 第200章'), findsOneWidget);
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> waitForWidget(WidgetTester tester, Finder target) async {
    // A quiet frame can precede the lazy Hive catalogue read. Keep both
    // the real I/O queue and the widget clock advancing until it completes.
    final timer = Stopwatch()..start();
    while (target.evaluate().isEmpty &&
        timer.elapsed < const Duration(seconds: 10)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(target, findsOneWidget);
  }

  Future<void> waitForCache(WidgetTester tester, String label) async {
    await waitForWidget(tester, find.text(label));
    await tester.pumpAndSettle();
    expect(find.text(label), findsOneWidget);
  }

  final cover = find.byKey(const Key('legado-detail-cover'));
  final saveCover = find.byKey(const Key('book-edit-save'));
  final input = find.byKey(const Key('book-edit-cover-input'));
  final resetCover = find.byKey(const Key('book-edit-clear-cover'));
  final shelf = ShelfStore.instance;
  final item = LegadoReaderBridge.toShelfMediaItem(_source, _book);
  final pixel = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );

  testWidgets('详情预览、取消及恢复封面，加入书架后保留用户封面和原始书源信息', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.45;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final path = File('${root.path}/draft.png')..writeAsBytesSync(pixel);
    await openDetail(tester);
    Future<void> select() async {
      await tap(tester, cover);
      expect(find.byKey(const Key('book-edit-title-input')), findsNothing);
      await tester.enterText(input, path.path);
      await tap(tester, saveCover);
      expect(shelf.recordOf(item), isNull);
      expect(find.text('加入书架后保存封面'), findsOneWidget);
      final image = tester.widget<ShelfCoverImage>(
        find.byType(ShelfCoverImage),
      );
      expect(image.item.cover, path.path);
    }

    await select();
    await tap(tester, cover);
    await tap(tester, resetCover);
    await tap(tester, find.text('取消'));
    expect(find.text('加入书架后保存封面'), findsOneWidget);
    await tap(tester, cover);
    await tap(tester, resetCover);
    await tap(tester, saveCover);
    expect(find.text('加入书架后保存封面'), findsNothing);
    await select();
    await tap(tester, find.text('加入书架'));
    await waitForCache(tester, '已加入书架，可缓存章节供离线阅读');
    expect(shelf.editedCoverOf(item), path.path);
    expect(find.text('加入书架后保存封面'), findsNothing);
    expect(
      (await LegadoReaderBridge.loadRememberedBook(id))!.coverUrl,
      _book.coverUrl,
    );
    await tap(tester, cover);
    await tap(tester, resetCover);
    await tap(tester, saveCover);
    expect(shelf.editedCoverOf(item), isNull);
    expect(shelf.recordOf(item)!.item.cover, _book.coverUrl);
    expect(tester.takeException(), isNull);
  });

  testWidgets('换书后回来的封面操作不会覆盖新版本', (tester) async {
    await openDetail(tester);
    await tap(tester, cover);
    await tester.enterText(input, '${root.path}/draft.png');
    const other = LegadoBookItem(
      sourceUrl: 'https://directory.example.test',
      sourceName: '目录测试',
      name: '夜行',
      bookUrl: 'https://directory.example.test/other',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoBookDetailPage(
          source: _source,
          book: other,
          service: service,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, saveCover);
    expect(find.text('加入书架后保存封面'), findsNothing);
    final current = tester.widget<ShelfCoverImage>(
      find.byType(ShelfCoverImage),
    );
    expect(current.item.id, other.scopedBookId);
    expect(current.item.cover, isEmpty);
    expect(shelf.recordOf(item), isNull);
  });

  Future<void> prepareReader(WidgetTester tester) async {
    await prepareReaderPortTestConfiguration(tester);
    addTearDown(
      () => completeReaderIo(
        tester,
        ReaderBookmarkStore.instance.drainWritesForTesting,
      ),
    );
  }

  Future<void> addFromReader(WidgetTester tester) async {
    final surface = find.byKey(const ValueKey('reader-page-surface'));
    await waitForWidget(tester, surface);
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(shelf.recordOf(item), isNull);
    final more = find.byKey(const ValueKey('reader-header-more'));
    if (more.hitTestable().evaluate().isEmpty) {
      await tester.tapAt(tester.getCenter(surface));
      await pumpReaderAndSettle(tester);
    }
    await tester.tap(more);
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const ValueKey('reader-shelf-button')));
    await waitForWidget(tester, find.text('已加入书架'));
    await pumpReaderAndSettle(tester);
  }

  testWidgets('从详情试读后在阅读器上架，一并保存草稿封面并保留原图信息', (tester) async {
    final path = File('${root.path}/reader-cover.png')..writeAsBytesSync(pixel);
    await openDetail(tester);
    await prepareReader(tester);
    await tap(tester, cover);
    await tester.enterText(input, path.path);
    await tap(tester, saveCover);
    await tester.tap(find.text('继续阅读 · 第200章'));
    await addFromReader(tester);
    expect(shelf.editedCoverOf(item), path.path);
    expect(
      (await LegadoReaderBridge.loadRememberedBook(id))!.coverUrl,
      _book.coverUrl,
    );
    Navigator.of(tester.element(find.byType(ReaderPage))).pop();
    await pumpReaderAndSettle(tester);
    expect(find.text('加入书架后保存封面'), findsNothing);
    expect(find.text('已在书架'), findsOneWidget);
    expect(shelf.editedCoverOf(item), path.path);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录加载中保存草稿，自动续读替换详情后仍能上架且仅应用一次', (tester) async {
    final path = File('${root.path}/resume.png')..writeAsBytesSync(pixel);
    closeStoreAfterTest(tester);
    await prepareReader(tester);
    final ready = service.directoryReady = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoBookDetailPage(
          source: _source,
          book: _book,
          service: service,
          autoOpenReader: true,
        ),
      ),
    );
    // The directory progress bar remains indeterminate during these taps.
    await tester.tap(cover);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(input, path.path);
    await tester.tap(saveCover);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('加入书架后保存封面'), findsOneWidget);
    ready.complete();
    await addFromReader(tester);
    expect(
      find.byType(LegadoBookDetailPage, skipOffstage: false),
      findsNothing,
    );
    expect(shelf.editedCoverOf(item), path.path);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.startIndex, 199);
    await completeReaderIo(tester, () async {
      expect(await reader.onToggleShelf!(), isFalse);
      expect(await reader.onToggleShelf!(), isTrue);
    });
    expect(shelf.editedCoverOf(item), isNull);
    expect(shelf.recordOf(item)!.item.cover, _book.coverUrl);
    expect(tester.takeException(), isNull);
  });

  test('本地封面重载后仍生效，延迟写入失败时保留已有封面和其他编辑', () async {
    addTearDown(() async {
      await cache.closeForTesting();
      await Hive.close();
    });
    final images = ShelfCoverStore(supportDirectory: () async => root);
    final choice = ShelfCoverDraft.image(pixel, 'png');
    await LegadoReaderBridge.saveShelfCover(
      item,
      choice,
      original: null,
      coverStore: images,
    );
    final path = shelf.editedCoverOf(item)!;
    expect(await File(path).readAsBytes(), orderedEquals(pixel));
    await cache.closeForTesting();
    await Hive.close();
    await shelf.init();
    await LibraryStore.instance.init();
    final original = shelf.recordOf(item)!;
    expect(original.item.cover, path);
    expect(original.editedFields, contains('cover'));
    await expectLater(
      LegadoReaderBridge.toggleShelf(_source, _book, draft: choice),
      throwsFormatException,
    );
    expect(shelf.editedCoverOf(item), path);
    await expectLater(
      LegadoReaderBridge.saveShelfCover(
        item,
        choice,
        original: original,
        coverStore: images,
        stillCurrent: () => false,
      ),
      throwsFormatException,
    );
    expect(await File(path).exists(), isTrue);
    expect(shelf.editedCoverOf(item), path);
    final target = item.copyWith(id: '$id-other', source: 'legado_other');
    await shelf.replaceBookSource(original, target, beforeRemove: () async {});
    await LegadoReaderBridge.saveShelfCover(
      item,
      choice,
      original: null,
      coverStore: images,
    );
    expect(shelf.editedCoverOf(target), path);
    expect(shelf.editedCoverOf(item), isNot(path));
    expect(await File(path).exists(), isTrue);
    final replacement = shelf.editedCoverOf(item)!;
    await LegadoReaderBridge.saveShelfCover(
      item,
      ShelfCoverDraft.link(path),
      original: shelf.recordOf(item),
      coverStore: images,
    );
    expect(await File(replacement).exists(), isFalse);
    final switched = shelf.recordOf(target)!;
    await shelf.updateRecord(switched.copyWith(note: '保留备注'));
    await LegadoReaderBridge.saveShelfCover(
      target.copyWith(cover: 'https://directory.example.test/source.png'),
      const ShelfCoverDraft.link(''),
      original: switched,
      coverStore: images,
    );
    expect(await File(path).exists(), isTrue);
    await LegadoReaderBridge.saveShelfCover(
      item,
      const ShelfCoverDraft.link(''),
      original: shelf.recordOf(item),
      coverStore: images,
    );
    expect(await File(path).exists(), isFalse);
    expect(shelf.recordOf(target)!.note, '保留备注');
    expect(shelf.editedCoverOf(target), isNull);
    expect(
      shelf.recordOf(target)!.item.cover,
      'https://directory.example.test/source.png',
    );
  });

  test('旧换源历史引用的本地封面在恢复默认与重启后仍可读取', () async {
    addTearDown(() async {
      await cache.closeForTesting();
      await Hive.close();
    });
    final library = LibraryStore.instance;
    final images = ShelfCoverStore(supportDirectory: () async => root);
    await LegadoReaderBridge.saveShelfCover(
      item,
      ShelfCoverDraft.image(pixel, 'png'),
      original: null,
      coverStore: images,
    );
    final path = shelf.editedCoverOf(item)!;
    final history = (await library.historyEntry(id))!;
    await library.addHistory({...history, 'cover': path});
    await LegadoReaderBridge.saveShelfCover(
      item,
      const ShelfCoverDraft.link(''),
      original: shelf.recordOf(item),
      coverStore: images,
    );
    await cache.closeForTesting();
    await Hive.close();
    await library.init();
    await shelf.init();
    expect(shelf.editedCoverOf(item), isNull);
    final saved = (await library.historyEntry(id))!;
    expect(saved['chapterId'], history['chapterId']);
    expect(
      await File(saved['cover'] as String).readAsBytes(),
      orderedEquals(pixel),
    );
    await library.addHistory({...saved, 'legadoSwitchedTo': 'legado:other'});
    expect(library.historySnapshot(), isEmpty);
    await images.releaseUnused(path);
    expect(await File(path).exists(), isTrue);
    await library.addHistory(history);
    await images.releaseUnused(path);
    expect(await File(path).exists(), isFalse);
  });

  testWidgets('详情实时同步外部书架操作，仅显示本版本的缓存进度和暂停状态', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(WholeBookDownload.resetForTest);
    await openDetail(tester);
    expect(find.byTooltip('缓存章节'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
    final item = LegadoReaderBridge.toShelfMediaItem(_source, _book);
    await completeReaderIo(tester, () async {
      await ShelfStore.instance.toggle(item);
    });
    await tester.pumpAndSettle();
    expect(find.text('已在书架'), findsOneWidget);

    final memory = MemoryChapterCache();
    final pending = Completer<String>();
    const other = LegadoBookItem(
      sourceUrl: 'https://directory.example.test',
      sourceName: '目录测试',
      name: '夜行',
      bookUrl: 'https://directory.example.test/other',
    );
    void start(LegadoBookItem book) {
      WholeBookDownload.start(
        cache: memory,
        book: LegadoReaderCatalogue(_chapters).cachedBook(book),
        loader: (_) => pending.future,
        startIndex: 0,
        count: 2,
      );
    }

    start(other);
    await tester.pump();
    expect(find.byTooltip('缓存章节'), findsOneWidget);
    start(_book);
    await tester.pump();
    expect(find.byTooltip('缓存中 · 0/2 章'), findsOneWidget);
    expect(find.text('缓存中 · 0/2 章'), findsOneWidget);
    WholeBookDownload.pause(id);
    await tester.pump();
    expect(find.byTooltip('缓存已暂停 · 0/2 章'), findsOneWidget);
    expect(find.text('缓存已暂停 · 0/2 章'), findsOneWidget);
    final stopped = WholeBookDownload.cancel(id);
    pending.complete('其他版本正文');
    await stopped;
    await tester.pump();
    expect(find.byTooltip('缓存章节'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(service.loads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('缓存失败显示原因，可从详情的进度卡片打开面板重试', (tester) async {
    addTearDown(WholeBookDownload.resetForTest);
    await openDetail(tester);
    var attempts = 0;
    final download = WholeBookDownload.start(
      cache: MemoryChapterCache(),
      book: LegadoReaderCatalogue(_chapters).cachedBook(_book),
      loader: (_) async {
        if (++attempts == 1) throw StateError('站点请求失败');
        return '重试后的正文';
      },
      startIndex: 0,
      count: 1,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('站点请求失败'), findsOneWidget);
    await tap(tester, find.text('查看详情并重试'));
    await waitForCache(tester, '重试');
    await tap(tester, find.text('重试'));
    expect(attempts, 2);
    expect(download.value.isCompleted, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('legado-detail-cache-status')), findsNothing);
  });

  testWidgets('详情显示完整简介，目录自动定位、倒序再定位并同步缓存', (tester) async {
    await openDetail(tester);
    expect(find.byType(ShelfCoverImage), findsOneWidget);
    expect(tester.widget<Text>(find.text(_book.intro)).maxLines, isNull);
    await tap(tester, find.text('目录 · 共 256 章'));
    await waitForCache(tester, '共 256 章 · 已缓存 1');
    final current = find.byKey(const ValueKey('legado-toc-row-201'));
    expect(current.hitTestable(), findsOneWidget);
    expect(tester.widget<ListTile>(current).selected, isTrue);
    expect(find.byIcon(Icons.offline_pin_outlined), findsOneWidget);
    await tap(tester, find.byTooltip('切换为倒序'));
    expect(
      tester.getTopLeft(find.text('下卷')).dy,
      lessThan(tester.getTopLeft(find.text('第256章')).dy),
    );
    expect(current, findsNothing);
    await tap(tester, find.byTooltip('定位当前章节'));
    expect(current.hitTestable(), findsOneWidget);
    await completeReaderIo(tester, () => cache.clear(bookId: id));
    await waitForCache(tester, '共 256 章');
    expect(find.byIcon(Icons.offline_pin_outlined), findsNothing);
  });

  testWidgets('窄屏大字下按章名与章序搜索，跨卷同名章节返回原始目录位置', (tester) async {
    closeStoreAfterTest(tester);
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.7),
            viewInsets: EdgeInsets.only(bottom: 230),
          ),
          child: Scaffold(
            body: LegadoBookDirectory(
              bookId: id,
              chapters: _chapters,
              currentIndex: 201,
              onSelected: (index) => selected = index,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await waitForCache(tester, '共 256 章 · 已缓存 1');
    await tap(tester, find.byTooltip('切换为倒序'));
    await tap(tester, find.byTooltip('搜索章节'));
    final search = find.byKey(const Key('legado-toc-query'));
    await tester.enterText(search, '初见');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('legado-toc-list')),
        matching: find.text('初见'),
      ),
      findsNWidgets(2),
    );
    expect(
      tester.getTopLeft(find.text('下卷')).dy,
      lessThan(tester.getTopLeft(find.text('上卷')).dy),
    );
    await tester.enterText(search, '129');
    await tester.pumpAndSettle();
    expect(find.text('上卷'), findsNothing);
    expect(find.text('下卷'), findsOneWidget);
    await tap(tester, find.text('初见'));
    expect(selected, 130);
    await tester.enterText(search, '不存在');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的章节'), findsOneWidget);
    await tap(tester, find.byTooltip('退出章节搜索'));
    expect(
      find.byKey(const ValueKey('legado-toc-row-201')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('强制刷新遇到请求错误和空卷保留目录，重试成功后按章节 ID 恢复进度', (tester) async {
    await openDetail(tester);
    await tap(tester, find.text('目录'));
    await waitForCache(tester, '共 256 章 · 已缓存 1');
    await tap(tester, find.byTooltip('刷新目录'));
    for (final failure in ['目录请求失败', '未找到可读章节']) {
      expect(find.textContaining(failure), findsOneWidget);
      expect(find.textContaining('已保留原目录'), findsOneWidget);
      expect(find.text('共 256 章 · 已缓存 1'), findsOneWidget);
      expect(find.textContaining('Bad state:'), findsNothing);
      if (failure == '目录请求失败') {
        await tap(tester, find.text('重试'));
      } else {
        // Refreshing via the toolbar must clear the existing error as well.
        await tap(tester, find.byTooltip('刷新目录'));
      }
    }
    await waitForCache(tester, '共 1 章 · 已缓存 1');
    expect(find.textContaining('已保留原目录'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(service.loads, 1);
    expect(service.refreshes, 3);
    expect(find.byIcon(Icons.offline_pin_outlined), findsOneWidget);
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('legado-toc-row-1')))
          .selected,
      isTrue,
    );
    await tap(tester, find.text('简介'));
    expect(find.text('继续阅读 · 第1章'), findsOneWidget);
  });
}
