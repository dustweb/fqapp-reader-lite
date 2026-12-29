import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_catalogue.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/detail/legado_book_directory.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';

import 'support/fakes.dart' show completeReaderIo;

const _source = LegadoBookSource(
  bookSourceUrl: 'https://directory.example.test',
  bookSourceName: '目录测试',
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

  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => book;

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    loads++;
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

  Future<void> waitForCache(WidgetTester tester, String label) async {
    // A quiet frame can precede the lazy Hive catalogue read. Keep both
    // the real I/O queue and the widget clock advancing until it completes.
    final count = find.text(label);
    final timer = Stopwatch()..start();
    while (count.evaluate().isEmpty &&
        timer.elapsed < const Duration(seconds: 10)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(count, findsOneWidget);
  }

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
