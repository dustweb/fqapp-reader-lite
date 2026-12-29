import 'package:fqapp/services/reader_chapter_order.dart';
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/book_updates.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/widgets/shelf/book_collection_tiles.dart';

import 'support/fakes.dart';

final _chapters = [
  Chapter(itemId: '1', title: '第一章', volumeName: ''),
  Chapter(itemId: '2', title: '第二章', volumeName: ''),
  Chapter(itemId: '3', title: '第三章', volumeName: ''),
];
final _book = MediaItem(
  id: 'updated-book',
  title: '连载测试',
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: 'book',
);

void main() {
  setUp(() => setSingleChapterPrefs({'reader_page_mode': 'scroll'}));

  testWidgets('更新目录按章节 ID 保留当前章节和滚动位置，并保存新目录', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final cache = MemoryChapterCache();
    final history = MemoryReaderStore();
    var chapters = _chapters.take(2).toList();
    late StateSetter update;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return ReaderPage(
              bookId: _book.id,
              title: _book.title,
              chapters: chapters,
              startIndex: 1,
              readerStore: history,
              chapterCache: cache,
              chapterLoader: (chapter) async =>
                  List.filled(100, '${chapter.title}的测试正文。').join('\n\n'),
            );
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    controller.jumpTo(300);
    await tester.pump();
    update(
      () => chapters = [
        Chapter(itemId: 'preface', title: '序言', volumeName: ''),
        ..._chapters,
      ],
    );
    await pumpReaderAndSettle(tester);
    expect(find.textContaining('第二章的测试正文。'), findsWidgets);
    expect(controller.offset, 300);
    expect(
      (await cache.savedCatalogue(_book.id))!.chapters.map((c) => c.itemId),
      ['preface', '1', '2', '3'],
    );
    await pumpReaderWidget(tester, const SizedBox.shrink());
    await tester.pump();
    expect(history.entry?['chapterId'], '2');
    expect(history.entry?['episode'], 2);
    expect(history.entry?['chapterCount'], 4);
  });

  group('书架更新提示', () {
    late Directory directory;
    setUp(() async {
      // 行级断言用纯列表，避免立体书架把行推到首屏之外。
      setSingleChapterPrefs({
        'reader_page_mode': 'scroll',
        'shelfLayout': 'list',
      });
      ShelfViewStore.instance.resetForTest();
      directory = await Directory.systemTemp.createTemp('fqapp-updates-');
      Hive.init(directory.path);
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
    });
    tearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    for (final mode in ['list', 'shelf', 'shelfGrid', 'grid']) {
      testWidgets('版式 $mode 显示新增章节，阅读新目录后清除更新提示', (tester) async {
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        setSingleChapterPrefs({
          'reader_page_mode': 'scroll',
          'shelfLayout': mode,
        });
        ShelfViewStore.instance.resetForTest();
        await tester.runAsync(() async {
          await ShelfStore.instance.add(_book);
          await LibraryStore.instance.addHistory({
            'id': _book.id,
            'kind': 'book',
            'title': _book.title,
            'chapterId': '2',
            'episode': 1,
            'chapterCount': 2,
            'progress': 1.0,
          });
        });
        final cache = MemoryChapterCache();
        await cache.saveBook(
          CachedBook(id: _book.id, title: _book.title, chapters: _chapters),
        );
        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: LibraryPage(
              cacheStore: cache,
              connectivity: () async => (online: false, metered: false),
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        expect(find.textContaining('更新'), findsWidgets);
        expect(find.text('共2章·已读完'), findsNothing);
        await tester.runAsync(
          () => LibraryStore.instance.addHistory({
            'id': _book.id,
            'kind': 'book',
            'title': _book.title,
            'chapterId': '2',
            'episode': 1,
            'chapterCount': 3,
            'progress': 0.5,
          }),
        );
        await pumpReaderAndSettle(tester);
        expect(find.textContaining('更新'), findsNothing);
        await pumpReaderWidget(tester, const SizedBox.shrink());
      });
    }

    testWidgets('EPUB 未读角标按原书目录统计且不改写文件锚点', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      setSingleChapterPrefs({
        'shelfLayout': 'grid',
        'shelfShowUnreadCount': true,
      });
      final book = MediaItem(
        id: 'local_1234567890123456_1234abcd',
        title: '目录测试',
        cover: '',
        author: '',
        badge: '本地',
        ep: '61',
        kind: 'book',
      );
      await tester.runAsync(() async {
        await ShelfStore.instance.add(book);
        await LibraryStore.instance.addHistory({
          'id': book.id,
          'kind': 'book',
          'title': book.title,
          'episode': 5,
          'chapterCount': 8,
          'chapterId': '${book.id}:chapter:5',
          'textOffset': 11424,
          'epubEpisode': 9,
          'epubChapterCount': 61,
          'progress': 9 / 61,
        });
      });
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: false, metered: false),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('51'), findsOneWidget);
      final saved = await tester.runAsync(
        () => LibraryStore.instance.historyEntry(book.id),
      );
      expect(saved?['episode'], 5);
      expect(saved?['textOffset'], 11424);
    });

    testWidgets('未读角标按新目录计算，读到最新章后消失', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      setSingleChapterPrefs({
        'shelfLayout': 'grid',
        'shelfShowUnreadCount': true,
      });
      await _seedShelf(tester);
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async => 83,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('81'), findsOneWidget);
      expect(find.text('更新'), findsNothing);
      await tester.runAsync(
        () => LibraryStore.instance.addHistory({
          'id': _book.id,
          'kind': 'book',
          'title': _book.title,
          'episode': 82,
          'chapterCount': 83,
        }),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('81'), findsNothing);
      expect(find.text('0'), findsNothing);
    });

    testWidgets('倒序读至末章后仅更新章数不误报未读', (tester) async {
      final wasReversed = ReaderChapterOrder.instance.isReversed(_book.id);
      addTearDown(
        () => ReaderChapterOrder.instance.setReversed(_book.id, wasReversed),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      setSingleChapterPrefs({
        'shelfLayout': 'grid',
        'shelfShowUnreadCount': true,
      });
      await tester.runAsync(() async {
        await ReaderChapterOrder.instance.setReversed(_book.id, true);
        await ShelfStore.instance.add(_book);
        await LibraryStore.instance.addHistory({
          'id': _book.id,
          'kind': 'book',
          'title': _book.title,
          'chapterId': '1',
          'episode': 2,
          'chapterCount': 3,
          'progress': 1.0,
        });
      });
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(id: _book.id, title: _book.title, chapters: _chapters),
      );
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async => 4,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(ReaderChapterOrder.instance.isReversed(_book.id), isTrue);
      expect(
        find.text('1'),
        findsNothing,
        reason: 'A still last in DCBA order',
      );
    });

    testWidgets('未读角标用缓存目录的章节 ID 校正前插章节', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      setSingleChapterPrefs({
        'shelfLayout': 'grid',
        'shelfShowUnreadCount': true,
      });
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: _book.id,
          title: _book.title,
          chapters: [
            Chapter(itemId: 'preface', title: '序言', volumeName: ''),
            ..._chapters,
          ],
        ),
      );
      await pumpReaderWidget(
        tester,
        MaterialApp(home: LibraryPage(cacheStore: cache)),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsNothing);
    });

    testWidgets('未读角标按本地长目录中的章节 ID 计算，忽略已下载数量', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      setSingleChapterPrefs({
        'shelfLayout': 'grid',
        'shelfShowUnreadCount': true,
      });
      await _seedShelf(tester);
      final cache = ChapterCacheStore();
      await tester.runAsync(() async {
        await cache.saveBook(
          CachedBook(
            id: _book.id,
            title: _book.title,
            chapters: [
              for (var i = 0; i < 70; i++)
                Chapter(itemId: 'preface-$i', title: '序言', volumeName: ''),
              ..._chapters,
            ],
          ),
        );
        await cache.write(
          bookId: _book.id,
          chapterId: '2',
          title: '第二章',
          text: '正文',
        );
      });
      // The Hive queue runs outside the widget clock. Wait for the local
      // scan to reach the connectivity check before inspecting the badge.
      final checked = Completer<void>();
      var networkCalls = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async {
              if (!checked.isCompleted) checked.complete();
              return (online: false, metered: false);
            },
            chapterCountLoader: (_) async => ++networkCalls,
          ),
        ),
      );
      await completeReaderIo(tester, () => checked.future);
      await pumpReaderAndSettle(tester);
      expect(networkCalls, 0);
      expect(
        find.text('1'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' / '),
      );
      expect(find.text('71'), findsNothing);
    });

    testWidgets('未读角标区分空导入、未解析的阅读锚点与旧版章节下标', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      setSingleChapterPrefs({
        'shelfLayout': 'grid',
        'shelfShowUnreadCount': true,
      });
      await tester.runAsync(() async {
        for (final id in ['111', '222', '333']) {
          await ShelfStore.instance.add(_book.copyWith(id: id, ep: '共120章'));
        }
        await LibraryStore.instance.mergeFanqie([
          for (final id in ['111', '222'])
            {
              'id': id,
              'kind': 'book',
              'time': 0,
              'fanqieImported': true,
              if (id == '222') 'chapterId': 'unknown',
            },
        ]);
        await LibraryStore.instance.addHistory({
          'id': '333',
          'kind': 'book',
          'chapterIndex': 4,
          'chapterCount': 20,
        });
      });
      await pumpReaderWidget(
        tester,
        MaterialApp(home: LibraryPage(cacheStore: MemoryChapterCache())),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('120'), findsOneWidget);
      expect(find.text('15'), findsOneWidget);
    });

    for (final source in ['shuqi', 'com.example.reader', 'fanqie']) {
      testWidgets('未读角标按来源选择较新的明确章数（$source）', (tester) async {
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        setSingleChapterPrefs({
          'shelfLayout': 'grid',
          'shelfShowUnreadCount': true,
        });
        final item = _book.copyWith(source: source, ep: '共120章');
        final historyId = historyStorageKeyFor(item.id, 'book', source: source);
        Future<void> saveHistory({
          required int time,
          required int episode,
        }) => LibraryStore.instance.addHistory({
          'id': historyId,
          if (source != 'fanqie') ...{'source': source, 'contentId': item.id},
          'kind': 'book',
          'title': item.title,
          'episode': episode,
          'chapterCount': 100,
          'time': time,
        });
        await tester.runAsync(() async {
          await saveHistory(time: 1000, episode: 99);
          await ShelfStore.instance.add(item);
        });
        await pumpReaderWidget(
          tester,
          MaterialApp(home: LibraryPage(cacheStore: MemoryChapterCache())),
        );
        await pumpReaderAndSettle(tester);
        expect(
          find.text('20'),
          source == 'fanqie' ? findsNothing : findsOneWidget,
        );

        // A newer reading history is more authoritative than the shelf copy.
        final record = ShelfStore.instance.records().single;
        final historyTime = record.addedAt.millisecondsSinceEpoch + 1;
        await tester.runAsync(() => saveHistory(time: historyTime, episode: 9));
        await pumpReaderAndSettle(tester);
        expect(find.text('90'), findsOneWidget);
        expect(find.text('110'), findsNothing);

        // A shortened catalogue cannot resolve the original chapter index.
        await tester.runAsync(
          () => ShelfStore.instance.updateRecord(
            record.copyWith(
              item: item.copyWith(ep: '共80章'),
              addedAt: DateTime.fromMillisecondsSinceEpoch(historyTime + 1),
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        expect(
          find.text('90'),
          source == 'fanqie' ? findsOneWidget : findsNothing,
        );
        expect(find.text('70'), findsNothing);
      });
    }

    testWidgets('本地缓存发现的新目录先刷新，不等网络探测结束', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(id: _book.id, title: _book.title, chapters: _chapters),
      );
      final probe = Completer<({bool online, bool metered})>();
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            // 网络探测挂起：本地扫描已经发现三章，不该陪它一起等。
            connectivity: () => probe.future,
            chapterCountLoader: (_) async => _chapters.length,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      expect(find.text('共2章·已读完'), findsNothing);

      probe.complete((online: false, metered: false));
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
    });

    testWidgets('联网检测新增章节，不等待打开详情页，并在返回前台时重查', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      var count = 2;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async => count,
            // 回到前台是否重查由间隔决定；这里验证到期后确实会重查。
            updateCheckInterval: Duration.zero,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('共2章·已读完'), findsOneWidget);
      expect(find.textContaining('更新'), findsNothing);
      count = 3;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      expect(find.text('共2章·已读完'), findsNothing);
    });

    testWidgets('返回前台在最短间隔内不重复检查，下拉刷新强制检查', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      var attempts = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async => ++attempts,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(attempts, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(attempts, 1);

      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      final refreshed = refresh.show();
      await pumpReaderAndSettle(tester);
      await refreshed;
      expect(attempts, 2);
    });

    testWidgets('书架点击封面会把后台新目录交给阅读器', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: _book.id,
          title: _book.title,
          chapters: _chapters.take(2).toList(),
        ),
      );
      for (final chapter in _chapters) {
        await cache.write(
          bookId: _book.id,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: '${chapter.title}的缓存正文。' * 100,
        );
      }
      final pending = Completer<List<Chapter>>();
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            readerStore: MemoryReaderStore(
              entry: {
                'id': _book.id,
                'kind': 'book',
                'chapterId': '2',
                'episode': 1,
              },
            ),
            connectivity: () async => (online: true, metered: false),
            directoryLoader: (_) => pending.future,
            chapterCountLoader: (_) async => 3,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-book:updated-book')),
      );
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderPage>(find.byType(ReaderPage)).chapters,
        hasLength(2),
      );
      pending.complete(_chapters);
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderPage>(find.byType(ReaderPage)).chapters,
        hasLength(3),
      );
      expect(find.textContaining('第二章的缓存正文'), findsWidgets);
    });

    testWidgets('离线或目录未增加时不误报更新，旧缓存不降低已知总章数', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: _book.id,
          title: _book.title,
          chapters: [_chapters.first],
        ),
      );
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: false, metered: false),
            chapterCountLoader: (_) async => 3,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('更新'), findsNothing);
      expect(find.text('共2章·已读完'), findsOneWidget);
    });

    testWidgets('缺少旧总章数的历史不把已有章节误报为新增', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      await tester.runAsync(
        () => LibraryStore.instance.addHistory({
          'id': _book.id,
          'kind': 'book',
          'title': _book.title,
          'chapterId': '2',
          'episode': 1,
          'progress': 0.5,
        }),
      );
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async => 3,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('更新'), findsNothing);
      expect(find.textContaining('共3章'), findsOneWidget);
    });

    testWidgets('再次检测失败时保留已经发现的更新，不被旧缓存覆盖', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: _book.id,
          title: _book.title,
          chapters: _chapters.take(2).toList(),
        ),
      );
      var attempt = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async {
              if (++attempt > 1) throw StateError('offline');
              return 3;
            },
            updateCheckInterval: Duration.zero,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
    });

    testWidgets('单本检测失败不妨碍其他书籍更新，也不丢失阅读进度', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      await tester.runAsync(() async {
        await ShelfStore.instance.add(
          MediaItem(
            id: 'failing',
            title: '检测失败的书',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: 'book',
          ),
        );
      });
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (id) async {
              if (id == 'failing') throw StateError('network unavailable');
              return 3;
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shelf-book-book:failing')),
        findsOneWidget,
      );
      expect(LibraryStore.instance.historySnapshot().single['chapterId'], '2');
      expect(tester.takeException(), isNull);
    });

    testWidgets('下拉可重新检查更新，请求返回时已移除的书不会重新加入', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      final pending = Completer<int>();
      var attempt = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) =>
                ++attempt == 1 ? Future.value(2) : pending.future,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      final completion = refresh.show();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(
        () => ShelfStore.instance.removeKeys([ShelfStore.keyOf(_book)]),
      );
      pending.complete(3);
      await pumpReaderAndSettle(tester);
      await completion;
      expect(find.text(_book.title), findsNothing);
      expect(ShelfStore.instance.records(), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('批量详情只返回完结变化时也刷新书架行，无须增加章节或逐本请求', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final book = _book.copyWith(author: '作者', creationStatus: 1);
      await tester.runAsync(() => ShelfStore.instance.add(book));
      final response = Completer<Map<String, BookUpdateSnapshot>>();
      var calls = 0;
      final singleIds = <String>[];
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (ids) {
              calls++;
              return response.future;
            },
            updateSnapshotLoader: (id) async {
              singleIds.add(id);
              return const BookUpdateSnapshot();
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      final row = find.byKey(ValueKey('shelf-book-book:${book.id}'));
      int status() => tester.widget<ShelfNovelRow>(row).item.creationStatus;
      expect(status(), 1);
      response.complete({
        book.id: BookUpdateSnapshot.fromDetail(
          BookDetail.fromPayload({'book_id': book.id, 'creation_status': '0'}),
        ),
      });
      await _pumpUntil(tester, () => status() == 0);
      expect(calls, 1);
      expect(singleIds, isEmpty, reason: '命中批量结果时不应逐本查询');
      expect(status(), 0);
      expect(ShelfStore.instance.recordOf(book)!.item.creationStatus, 0);
    });

    for (final waitForNetwork in [false, true]) {
      final scenario = waitForNetwork ? '关闭后立即重试未发起的请求' : '保留已返回的批量结果';
      testWidgets('档案书架打开作品筛选时$scenario', (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        final shelf = ShelfStore.instance;
        await tester.runAsync(() => shelf.add(_book));
        final resume = Completer<void>();
        var networkChecks = 0;
        var batchCalls = 0;
        await pumpReaderWidget(
          tester,
          MaterialApp(
            theme: AppTheme.createTheme(
              Brightness.light,
              style: AppThemeStyle.archive,
            ),
            home: LibraryPage(
              cacheStore: MemoryChapterCache(),
              connectivity: () async {
                networkChecks++;
                if (waitForNetwork) await resume.future;
                return (online: true, metered: false);
              },
              updateBatchLoader: (_) async {
                batchCalls++;
                if (!waitForNetwork) await resume.future;
                return {_book.id: const BookUpdateSnapshot(creationStatus: 0)};
              },
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        expect(networkChecks, 1);
        expect(batchCalls, waitForNetwork ? 0 : 1);
        await tester.tap(find.byKey(const Key('shelf-filter')));
        await tester.pumpAndSettle();
        final option = find.byKey(const Key('shelf-filter-creation-completed'));
        await tester.ensureVisible(option);
        await tester.pumpAndSettle();
        await tester.tap(option);
        await tester.pumpAndSettle();
        expect(
          ShelfViewStore.instance.state.creation,
          ShelfCreationFilter.completed,
        );
        resume.complete();
        await pumpReaderAndSettle(tester);
        if (waitForNetwork) {
          expect(batchCalls, 0);
        } else {
          await _pumpUntil(
            tester,
            () => shelf.recordOf(_book)!.item.creationStatus == 0,
          );
        }
        await tester.binding.handlePopRoute();
        await pumpReaderAndSettle(tester);
        final row = find.byKey(ValueKey('shelf-book-book:${_book.id}'));
        await _pumpUntil(tester, () => row.evaluate().isNotEmpty);
        expect(tester.widget<ShelfNovelRow>(row).item.creationStatus, 0);
        expect(batchCalls, 1);
      });
    }

    testWidgets('逐本回退晚于详情返回时保留详情的作品状态，仍可补齐作者', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final shelf = ShelfStore.instance;
      await tester.runAsync(() => shelf.add(_book));
      final response = Completer<BookUpdateSnapshot>();
      final requested = <String>[];
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (_) async => const {},
            updateSnapshotLoader: (id) {
              requested.add(id);
              return response.future;
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(requested, [_book.id]);
      await tester.runAsync(
        () => shelf.backfillMetadata(_book, creationStatus: 0),
      );
      response.complete(
        const BookUpdateSnapshot(creationStatus: 1, author: '回填作者'),
      );
      await _pumpUntil(
        tester,
        () => shelf.recordOf(_book)!.item.author == '回填作者',
      );
      expect(shelf.recordOf(_book)!.item.creationStatus, 0);
    });

    testWidgets('编辑备注期间作品完结，保存时保留新状态和回填的作者', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final shelf = ShelfStore.instance;
      final book = _book.copyWith(creationStatus: 1);
      await tester.runAsync(() => shelf.add(book));
      final response = Completer<BookUpdateSnapshot>();
      var calls = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (_) async => const {},
            updateSnapshotLoader: (_) {
              calls++;
              return response.future;
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(calls, 1);
      await tester.longPress(
        find.byKey(ValueKey('shelf-grid-book:${book.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shelf-edit-info-action')));
      await tester.pumpAndSettle();
      final note = find.byKey(const Key('book-edit-note-input'));
      await tester.ensureVisible(note);
      await tester.enterText(note, '我的备注');
      await tester.pumpAndSettle();
      response.complete(
        const BookUpdateSnapshot(creationStatus: 0, author: '回填作者'),
      );
      await _pumpUntil(
        tester,
        () => shelf.recordOf(book)!.item.creationStatus == 0,
      );
      final save = find.byKey(const Key('book-edit-save'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await _pumpUntil(tester, () => shelf.recordOf(book)!.note == '我的备注');
      final saved = shelf.recordOf(book)!;
      expect(saved.item.creationStatus, 0);
      expect(saved.item.author, '回填作者');
      expect(saved.editedFields, {'note'});
    });

    test('书籍已移除或重新加入时，旧编辑不能恢复或覆盖记录', () async {
      final shelf = ShelfStore.instance;
      await shelf.add(_book);
      final original = shelf.recordOf(_book)!;
      Future<void> save() => shelf.updateRecord(
        original.copyWith(note: '过期编辑', editedFields: const {'note'}),
        original: original,
      );
      await shelf.removeKeys([ShelfStore.keyOf(_book)]);
      await expectLater(save(), throwsFormatException);
      expect(shelf.recordOf(_book), isNull);
      await shelf.restoreAll([
        original.copyWith(
          addedAt: original.addedAt.add(const Duration(seconds: 1)),
        ),
      ]);
      await expectLater(save(), throwsFormatException);
      expect(shelf.recordOf(_book)!.note, isEmpty);
    });

    test('一次批量补全旧书的作品状态，重开书架保留编辑和排序，未知值不覆盖', () async {
      final shelf = ShelfStore.instance;
      final original = ShelfRecord(
        item: _book.copyWith(cover: '本地封面'),
        addedAt: DateTime.fromMillisecondsSinceEpoch(123),
        pinnedAt: 456,
        note: '备注',
        editedFields: const {'title', 'cover'},
      );
      await shelf.updateRecord(original);
      final other = _book.copyWith(id: 'other', creationStatus: 1);
      await shelf.add(other);
      final before = shelf.listenable.value;
      final updates = [
        _book.copyWith(creationStatus: 0, title: '远端标题', cover: '远端封面'),
        other.copyWith(creationStatus: 4),
        _book.copyWith(id: 'removed', creationStatus: 0),
      ];
      expect(await shelf.backfillMetadataBatch(updates), isTrue);
      expect(shelf.listenable.value, before + 1);
      expect(await shelf.backfillMetadataBatch(updates), isFalse);
      for (final status in [-1, 99]) {
        expect(
          await shelf.backfillMetadata(_book, creationStatus: status),
          isFalse,
        );
      }
      expect(shelf.listenable.value, before + 1);
      await Hive.box<dynamic>(ShelfStore.boxName).close();
      await shelf.init();
      expect(shelf.records(), hasLength(2));
      final saved = shelf.recordOf(_book)!;
      expect(saved.item.creationStatus, 0);
      expect(saved.item.title, original.item.title);
      expect(saved.item.cover, original.item.cover);
      expect(saved.editedFields, original.editedFields);
      expect(saved.note, original.note);
      expect(saved.addedAt, original.addedAt);
      expect(saved.pinnedAt, original.pinnedAt);
      expect(shelf.recordOf(other)!.item.creationStatus, 4);
    });

    testWidgets('批量更新探测失败时记日志并自动回退逐本探测，刷新过期封面且保护手动封面', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      });
      AppLog.instance.clear();
      final expiredSecs =
          DateTime.now()
              .toUtc()
              .subtract(const Duration(days: 10))
              .millisecondsSinceEpoch ~/
          1000;
      final freshSecs =
          DateTime.now()
              .toUtc()
              .add(const Duration(days: 60))
              .millisecondsSinceEpoch ~/
          1000;
      final expiredCover =
          'https://p3-reading-sign.fqnovelpic.com/book/updated.heic?x-expires=$expiredSecs&x-signature=old';
      final freshCover =
          'https://p3-reading-sign.fqnovelpic.com/book/updated.heic?x-expires=$freshSecs&x-signature=new';
      const customCover = 'https://user.example/manual-cover.png';

      final refreshedBook = MediaItem(
        id: 'updated-book',
        title: '连载测试',
        cover: expiredCover,
        author: '作者A',
        badge: '',
        ep: '',
        kind: 'book',
      );
      final editedBook = MediaItem(
        id: 'edited-book',
        title: '手动封面书',
        cover: expiredCover,
        author: '作者B',
        badge: '',
        ep: '',
        kind: 'book',
      );
      await tester.runAsync(() async {
        await ShelfStore.instance.add(refreshedBook);
        await ShelfStore.instance.add(editedBook);
        final editedRecord = ShelfStore.instance.recordOf(editedBook)!;
        await ShelfStore.instance.updateRecord(
          editedRecord.copyWith(
            item: MediaItem(
              id: editedBook.id,
              title: editedBook.title,
              cover: customCover,
              author: editedBook.author,
              badge: editedBook.badge,
              ep: editedBook.ep,
              kind: editedBook.kind,
            ),
            editedFields: const {'cover'},
          ),
        );
        await LibraryStore.instance.addHistory({
          'id': refreshedBook.id,
          'kind': 'book',
          'title': refreshedBook.title,
          'chapterId': '2',
          'episode': 1,
          'chapterCount': 2,
          'progress': 1.0,
        });
      });

      var batchCalls = 0;
      final singleIds = <String>[];
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (ids) async {
              batchCalls++;
              throw StateError('parse upstream json: EOF');
            },
            updateSnapshotLoader: (bookId) async {
              singleIds.add(bookId);
              if (bookId == refreshedBook.id) {
                return BookUpdateSnapshot(
                  chapterCount: 5,
                  creationStatus: 0,
                  title: refreshedBook.title,
                  cover: freshCover,
                  author: refreshedBook.author,
                );
              }
              return BookUpdateSnapshot(
                chapterCount: 1,
                title: editedBook.title,
                cover:
                    'https://p3-reading-sign.fqnovelpic.com/book/edited-new.heic?x-expires=$freshSecs',
                author: editedBook.author,
              );
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      // The fallback awaits real Hive metadata writes before rebuilding the
      // shelf. A settled frame plus a fixed delay does not prove that the
      // update sweep has finished, especially with concurrent CI shards.
      final updating = Stopwatch()..start();
      do {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 25));
      } while (updating.elapsed < const Duration(seconds: 15) &&
          (find.text('更新').evaluate().isEmpty ||
              ShelfStore.instance.recordOf(refreshedBook)?.item.cover !=
                  freshCover));

      expect(batchCalls, 1);
      expect(singleIds, containsAll([refreshedBook.id, editedBook.id]));
      expect(find.text('更新'), findsOneWidget);
      expect(
        ShelfStore.instance.recordOf(refreshedBook)!.item.cover,
        freshCover,
      );
      expect(ShelfStore.instance.recordOf(editedBook)!.item.cover, customCover);
      expect(
        ShelfStore.instance.recordOf(refreshedBook)!.item.creationStatus,
        0,
      );
      expect(
        AppLog.instance.entries.any(
          (e) =>
              e.level == LogLevel.warn &&
              e.tag == 'shelf' &&
              e.message.contains('回退逐本探测'),
        ),
        isTrue,
      );
    });

    testWidgets('批量更新探测返回空映射时记日志并自动回退逐本探测', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      AppLog.instance.clear();
      await _seedShelf(tester);
      var singleCalls = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (_) async => const {},
            updateSnapshotLoader: (id) async {
              singleCalls++;
              return const BookUpdateSnapshot(chapterCount: 4);
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);

      expect(singleCalls, 1);
      expect(find.text('更新'), findsOneWidget);
      expect(
        AppLog.instance.entries.any(
          (e) =>
              e.level == LogLevel.warn &&
              e.tag == 'shelf' &&
              e.message.contains('返回空结果'),
        ),
        isTrue,
      );
    });

    testWidgets('逐本回退单本失败时记日志且不阻塞同批其余书籍更新，多批时短路不再重复调批量接口', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      });
      AppLog.instance.clear();
      await tester.runAsync(() async {
        // Seed 101 books first so total > 100 spans 2 batch chunks and `_book`
        // (added last) appears at the top of the shelf viewport.
        for (var i = 0; i < 101; i++) {
          await ShelfStore.instance.add(
            MediaItem(
              id: 'bulk-$i',
              title: '批量书 $i',
              cover: 'https://example.com/bulk-$i.jpg',
              author: '作者',
              badge: '',
              ep: '',
              kind: 'book',
            ),
          );
        }
      });
      await _seedShelf(tester);

      var batchCalls = 0;
      var singleCalls = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (_) async {
              batchCalls++;
              throw StateError('500 upstream EOF');
            },
            updateSnapshotLoader: (id) async {
              singleCalls++;
              if (id == 'bulk-0') throw StateError('single timeout');
              if (id == _book.id) {
                return const BookUpdateSnapshot(chapterCount: 6);
              }
              return const BookUpdateSnapshot(chapterCount: 1);
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      // Advance past the per-64-book local scan yield timer (`Future.delayed(Duration.zero)`).
      for (var i = 0; i < 4; i++) {
        await tester.pump(Duration.zero);
        await pumpReaderAndSettle(tester);
      }

      // Only the first chunk tries batch; the second chunk short-circuits directly.
      expect(batchCalls, 1);
      expect(singleCalls, 102);
      expect(find.text('更新'), findsOneWidget);
      expect(
        AppLog.instance.entries.any(
          (e) =>
              e.level == LogLevel.warn &&
              e.tag == 'shelf' &&
              e.message.contains('单本更新探测失败: bulk-0'),
        ),
        isTrue,
      );
    });
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() ready) async {
  final timer = Stopwatch()..start();
  while (!ready() && timer.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 25));
  }
  expect(ready(), isTrue);
}

Future<void> _seedShelf(WidgetTester tester) => tester.runAsync(() async {
  await ShelfStore.instance.add(_book);
  await LibraryStore.instance.addHistory({
    'id': _book.id,
    'kind': 'book',
    'title': _book.title,
    'chapterId': '2',
    'episode': 1,
    'chapterCount': 2,
    'progress': 1.0,
  });
});
