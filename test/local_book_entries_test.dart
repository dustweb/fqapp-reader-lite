import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/widgets/mine/mine_top_books.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/last_read_launcher.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/widgets/home/home_reading_row.dart';
import 'package:fqapp/widgets/shelf/shelf_book_edit_sheet.dart';

import 'support/fakes.dart';
import 'support/mine_navigation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(disposeReaderPortTestConfiguration);

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'reader_scroll_chapter_mode': 'replace',
      'shelfLayout': 'list',
    });
    BookOpenPreferences.instance.resetForTest();
    ShelfViewStore.instance.resetForTest();
  });

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Future<ImportedBook> prepareLocalBook(
    WidgetTester tester,
    String marker,
  ) async {
    await prepareReaderPortTestConfiguration(tester, localBookUpdates: true);
    final book = await tester.runAsync(() async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      return ImportedBookStore.instance.importBytes(
        fileName: '$marker-本地测试书.txt',
        bytes: utf8.encode('第一章 开始\n$marker 本地正文内容。\n\n第二章 继续\n更多$marker 正文。'),
      );
    });
    return book!;
  }

  Future<void> addLocalHistory(WidgetTester tester, ImportedBook book) async {
    await tester.runAsync(
      () => LibraryStore.instance.addHistory({
        'id': book.id,
        'contentId': book.id,
        'bookId': book.id,
        'kind': 'book',
        'source': 'fanqie',
        'title': book.title,
        'author': book.author,
        'ep': book.chapters.length.toString(),
        'chapterId': book.chapters.first.itemId,
        'episode': 0,
        'progress': 0.25,
        'time': DateTime.now().millisecondsSinceEpoch,
      }),
    );
  }

  MediaItem localItem(ImportedBook book) => book.toMediaItem();

  testWidgets('上次阅读的章节已删除时从头打开，仅无章节 ID 的旧记录按序号恢复', (tester) async {
    final book = await prepareLocalBook(tester, 'deleted');
    for (final missing in [true, false]) {
      final history = MemoryReaderStore(
        entry: {
          'kind': 'book',
          'episode': 1,
          if (missing) 'chapterId': 'removed',
        },
      );
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openLocalBook(
                  context,
                  book.toMediaItem(),
                  readerStore: history,
                ),
                child: const Text('读书'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('读书'));
      final text = find.textContaining(
        missing ? 'deleted 本地正文内容' : '更多deleted 正文',
      );
      await waitFor(tester, text);
      await pumpReaderAndSettle(tester);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.startIndex, missing ? 0 : 1);
      expect(text, findsOneWidget);
      Navigator.of(tester.element(find.byType(ReaderPage))).pop();
      await pumpReaderAndSettle(tester);
    }
  });

  testWidgets('窄屏大字下冲突对话框的两个选择可点，返回默认保留副本', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: const Scaffold(),
        ),
      );
      final actions = LocalBookUpdateActions(
        tester.element(find.byType(Scaffold)),
      );
      final result = actions.confirmEditConflicts(3);
      await tester.pumpAndSettle();
      expect(find.text('保留当前副本').hitTestable(), findsOneWidget);
      expect(find.text('使用原文件').hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await result, isFalse);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('原文件读取期间打开新页面，迟到的开书请求不会覆盖新页面或提示文件不可用', (tester) async {
    await prepareReaderPortTestConfiguration(tester, localBookUpdates: true);
    const picker = MethodChannel('fqapp/local_books');
    final messenger = tester.binding.defaultBinaryMessenger;
    final started = Completer<void>();
    final response = Completer<void>();
    final finished = Completer<void>();
    final file = {
      'name': '慢速.txt',
      'bytes': utf8.encode('第一章 开始\n正文。\n\n第二章 继续\n更多正文。'),
      'sourceToken': 'source',
    };
    messenger.setMockMethodCallHandler(picker, (call) async {
      if (call.method == 'readBookSource') {
        started.complete();
        await response.future;
        return file;
      }
      return switch (call.method) {
        'pickBookFile' => file,
        'retainPickedBook' => true,
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    late ImportedBook book;
    await completeReaderIo(tester, () async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      book = (await ImportedBookStore.instance.pickAndImport())!;
    });
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                await openBookDetail(context, book.toMediaItem());
                finished.complete();
              },
              child: const Text('读书'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('读书'));
    await completeReaderIo(tester, () => started.future);
    final navigator = Navigator.of(tester.element(find.text('读书')));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('其他页面')),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.text('其他页面'), findsOneWidget);
    response.complete();
    await completeReaderIo(tester, () => finished.future);
    await pumpReaderAndSettle(tester);
    expect(find.text('其他页面'), findsOneWidget);
    expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
    expect(find.text('本地书籍文件不可用', skipOffstage: false), findsNothing);
    navigator.pop();
    await pumpReaderAndSettle(tester);
    expect(find.text('读书'), findsOneWidget);
    expect(find.text('本地书籍文件不可用'), findsNothing);
  });

  testWidgets('开书遇到同段修改可保留本机副本，再次打开可明确改用原文件', (tester) async {
    await prepareReaderPortTestConfiguration(tester, localBookUpdates: true);
    const picker = MethodChannel('fqapp/local_books');
    final messenger = tester.binding.defaultBinaryMessenger;
    const original = '第一章 开始\n旧版正文。\n\n第二章 继续\n更多正文。';
    const revised = '第一章 开始\n文件修改的正文。\n\n第二章 继续\n更多正文。';
    messenger.setMockMethodCallHandler(picker, (call) async {
      return switch (call.method) {
        'pickBookFile' => {
          'name': '冲突.txt',
          'bytes': utf8.encode(original),
          'sourceToken': 'source',
        },
        'retainPickedBook' => true,
        'readBookSource' => {'name': '冲突.txt', 'bytes': utf8.encode(revised)},
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    final store = ImportedBookStore.instance;
    final styles = ReaderStyleStore.instance;
    late ImportedBook book;
    late String chapterId;
    final edit = ChapterContent.fromPlainText('本机修改的正文。').toCacheText();
    await completeReaderIo(tester, () async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      book = (await store.pickAndImport())!;
      chapterId = book.chapters.first.itemId;
      await styles.updateBook(book.id, {
        'chapterContentEdits': {chapterId: edit},
      });
    });
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => openLocalBook(context, book.toMediaItem()),
              child: const Text('读书'),
            ),
          ),
        ),
      ),
    );
    for (final useSource in [false, true]) {
      await tester.tap(find.text('读书'));
      await waitFor(tester, find.text('正文修改冲突'));
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('涉及 1 章'), findsOneWidget);
      await tester.tap(find.text(useSource ? '使用原文件' : '保留当前副本'));
      final text = find.textContaining(useSource ? '文件修改的正文' : '本机修改的正文');
      await waitFor(tester, text);
      await pumpReaderAndSettle(tester);
      expect(text, findsOneWidget);
      expect(
        styles.chapterContentEdit(book.id, chapterId),
        useSource ? isNull : edit,
      );
      Navigator.of(tester.element(find.byType(ReaderPage))).pop();
      await pumpReaderAndSettle(tester);
    }
  });

  testWidgets('仅同书成功更新时结束后台朗读，迁移时使用朗读的最终进度', (tester) async {
    await prepareReaderPortTestConfiguration(tester, localBookUpdates: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    AudioPreferences.instance.resetForTest();
    final listening = ListeningSession.instance..clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    const picker = MethodChannel('fqapp/local_books');
    const tts = MethodChannel('fqapp/system_tts');
    const events = MethodChannel('fqapp/system_tts_events');
    const player = MethodChannel('fqapp/native_player');
    for (final channel in [picker, tts, events, player]) {
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(player, (_) async => null);
    messenger.setMockMethodCallHandler(
      tts,
      (call) async => call.method == 'initialize' ? 4000 : null,
    );
    const original = '第一章 开始\n第一段。\n\n第二章 继续\n正在朗读的章节。';
    var change = false;
    var unreadable = false;
    var picked = 0;
    messenger.setMockMethodCallHandler(picker, (call) async {
      if (call.method == 'readBookSource') {
        if (unreadable) throw PlatformException(code: 'offline');
        if (!change) return null;
        return {
          'name': '朗读.txt',
          'bytes': utf8.encode('第零章 前言\n新增一章。\n\n$original'),
        };
      }
      return switch (call.method) {
        'pickBookFile' => {
          'name': '朗读.txt',
          'bytes': utf8.encode(original),
          'sourceToken': 'source_${++picked}',
        },
        'retainPickedBook' => true,
        _ => null,
      };
    });
    final store = ImportedBookStore.instance;
    late ImportedBook book;
    late ImportedBook other;
    await completeReaderIo(tester, () async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      book = (await store.pickAndImport())!;
      other = (await store.pickAndImport())!;
    });
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (_, child) =>
            AudioPlaybackScope(navigatorKey: navigator, child: child!),
        home: const Scaffold(),
      ),
    );
    final context = navigator.currentContext!;
    final actions = LocalBookUpdateActions(context);
    await AudioPlaybackScope.startSystemTts(
      context,
      SystemTtsBook(
        bookId: book.id,
        title: book.title,
        chapters: book.chapters,
        startIndex: 1,
        localOnly: true,
        initialContent: ChapterContent.fromPlainText('正在朗读的章节。'),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(listening.playing, isTrue);
    await completeReaderIo(tester, () async {
      await actions.bookForReading(store, book.id);
      expect(listening.playing, isTrue);
      unreadable = true;
      await actions.bookForReading(store, book.id);
      expect(listening.playing, isTrue);
      unreadable = false;
      change = true;
      final updatedOther = await actions.bookForReading(store, other.id);
      expect(updatedOther!.chapters, hasLength(3));
      expect(listening.bookId, book.id);
      expect(listening.playing, isTrue);
      final updated = await actions.bookForReading(store, book.id);
      expect(updated!.chapters, hasLength(3));
      expect(listening.bookId, isNull);
      final history = await LibraryStore.instance.historyEntry(book.id);
      expect(history?['chapterId'], book.chapters.last.itemId);
      expect(history?['episode'], 2);
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'reopening a linked book restores its chapter after an insertion',
    (tester) async {
      final book = await prepareLocalBook(tester, 'linked');
      final item = book.toMediaItem();
      final shelf = ShelfStore.instance;
      final saved = PlatformChannels.invoke;
      addTearDown(
        () => completeReaderIo(
          tester,
          () => shelf.removeKeys([ShelfStore.keyOf(item)]),
        ),
      );
      addTearDown(() => PlatformChannels.invoke = saved);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      PlatformChannels.invoke = (channel, method, arguments) async {
        if (channel != 'fqapp/local_books') {
          return saved?.call(channel, method, arguments);
        }
        const original = '第一章 开始\n正文。\n\n第二章 继续\n正文。';
        return switch (method) {
          'pickBookFile' => {
            'name': '原件.txt',
            'bytes': utf8.encode(original),
            'sourceToken': 'source',
          },
          'retainPickedBook' => true,
          'readBookSource' => {
            'name': '原件.txt',
            'bytes': utf8.encode('第零章 前言\n插入的内容。\n\n$original'),
          },
          _ => null,
        };
      };
      await tester.runAsync(() async {
        await shelf.add(item);
        await shelf.updateRecord(
          shelf.recordOf(item)!.copyWith(note: '我的备注', pinnedAt: 42),
        );
        await ImportedBookStore.instance.linkOriginalFile(
          book.id,
          confirm: (_) async => true,
        );
      });
      await addLocalHistory(tester, book);
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    openBookDetail(context, item, entry: BookOpenEntry.shelf),
                child: const Text('读书'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('读书'));
      await waitFor(tester, find.byType(ReaderPage));
      await pumpReaderAndSettle(tester);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.bookId, book.id);
      expect(reader.chapters, hasLength(3));
      expect(reader.startIndex, 1);
      expect(
        reader.chapters[reader.startIndex].itemId,
        book.chapters.first.itemId,
      );
      final updated = shelf.recordOf(item)!;
      expect(updated.item.ep, '3');
      expect(updated.note, '我的备注');
      expect(updated.pinnedAt, 42);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    },
  );

  testWidgets(
    'original file action is reachable on narrow screens with large text',
    (tester) async {
      final book = await prepareLocalBook(tester, 'menu');
      await tester.binding.setSurfaceSize(const Size(320, 480));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final brightness in Brightness.values) {
        ShelfQuickAction? action;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.6)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    action = await showShelfBookQuickActions(
                      context,
                      item: book.toMediaItem(),
                      pinned: false,
                    );
                  },
                  child: const Text('更多'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('更多'));
        await tester.pumpAndSettle();
        final link = find.byKey(const Key('shelf-quick-link-original'));
        await tester.ensureVisible(link);
        await tester.pumpAndSettle();
        await tester.tap(link);
        await tester.pumpAndSettle();
        expect(action, ShelfQuickAction.linkOriginalFile);
        expect(tester.takeException(), isNull);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('openBookDetail enters the local reader without a detail page', (
    tester,
  ) async {
    final book = await prepareLocalBook(tester, 'direct');
    final item = localItem(book);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                ElevatedButton(
                  key: const ValueKey('open-discover'),
                  onPressed: () => openBookDetail(context, item),
                  child: const Text('发现入口'),
                ),
                ElevatedButton(
                  key: const ValueKey('open-shelf'),
                  onPressed: () =>
                      openBookDetail(context, item, entry: BookOpenEntry.shelf),
                  child: const Text('书架入口'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    for (final key in ['open-discover', 'open-shelf']) {
      await tester.tap(find.byKey(ValueKey(key)));
      // Local book and history reads can still be pending after frames settle.
      final readerPage = find.byType(ReaderPage);
      await waitFor(tester, readerPage);
      await pumpReaderAndSettle(tester);
      expect(
        readerPage,
        findsOneWidget,
        reason: 'Reader did not open via $key',
      );
      final reader = tester.widget<ReaderPage>(readerPage);
      expect(reader.bookId, book.id);
      expect(reader.localOnly, isTrue);
      expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
      Navigator.of(tester.element(readerPage)).pop();
      await pumpReaderAndSettle(tester);
    }
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('mine reading record opens the local book in the reader', (
    tester,
  ) async {
    final book = await prepareLocalBook(tester, 'mine');
    await addLocalHistory(tester, book);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpReaderWidget(tester, const MaterialApp(home: MinePage()));
    await pumpReaderAndSettle(tester);
    await openMineStatistics(tester);
    final row = find.descendant(
      of: find.byType(MineRankRow),
      matching: find.text(book.title),
    );
    await tester.scrollUntilVisible(row, 200, scrollable: statisticsScrollable);
    await tester.ensureVisible(row);
    await pumpReaderAndSettle(tester);
    await tester.tap(row);
    await waitFor(tester, find.byType(ReaderPage));
    await pumpReaderAndSettle(tester);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, book.id);
    expect(reader.localOnly, isTrue);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('home continue reading opens the local book in the reader', (
    tester,
  ) async {
    final book = await prepareLocalBook(tester, 'home');
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await addLocalHistory(tester, book);
    await pumpReaderWidget(
      tester,
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              homepageLoader:
                  ({
                    int tabType = 2,
                    int offset = 0,
                    String? sessionId,
                  }) async => HomepagePage(
                    items: [
                      MediaItem(
                        id: 'recommendation',
                        title: '推荐书',
                        cover: '',
                        author: '',
                        badge: '',
                        ep: '',
                        kind: 'book',
                      ),
                    ],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => [],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await pumpReaderAndSettle(tester);
    final row = find.byType(HomeContinueRow);
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await pumpReaderAndSettle(tester);
    await tester.tap(row);
    await waitFor(tester, find.byType(ReaderPage));
    await pumpReaderAndSettle(tester);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, book.id);
    expect(reader.localOnly, isTrue);
    expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  for (final dark in [false, true]) {
    testWidgets('书架导入提示只保留副本的文件名（${dark ? '深色大字' : '浅色'}）', (tester) async {
      await prepareReaderPortTestConfiguration(tester, localBookUpdates: true);
      final shelf = ShelfStore.instance;
      await tester.runAsync(() async {
        await LibraryStore.instance.init();
        await shelf.init();
      });
      final name = dark ? '海上来信.txt' : '山中来信.txt';
      final saved = PlatformChannels.invoke;
      addTearDown(() => PlatformChannels.invoke = saved);
      addTearDown(
        () => completeReaderIo(
          tester,
          () => shelf.removeKeys([
            for (final r in shelf.records())
              if ('${r.item.title}.txt' == name) ShelfStore.keyOf(r.item),
          ]),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      PlatformChannels.invoke = (channel, method, args) async {
        if (channel != 'fqapp/local_books') {
          return saved?.call(channel, method, args);
        }
        return switch (method) {
          'pickBookFiles' => [
            {'name': name, 'token': 'copy'},
          ],
          'readPickedBook' => {
            'name': name,
            'bytes': utf8.encode('第一章 启程\n$name 正文。'),
            'sourceGrantLimit': true,
          },
          _ => null,
        };
      };
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(340, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await pumpReaderWidget(
        tester,
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: dark ? 1.5 : 1,
            child: child!,
          ),
          home: const LibraryPage(),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const Key('library-more-button')));
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const Key('library-menu-importBook')));
      await pumpReaderAndSettle(tester);
      final files = find.byKey(const Key('local-import-files'));
      await tester.ensureVisible(files);
      await tester.tap(files);
      final summary = find.byKey(const Key('local-batch-import-summary'));
      await waitFor(tester, summary);
      await pumpReaderAndSettle(tester);
      expect(summary, findsOneWidget);
      expect(find.textContaining('原文件修改后不会自动更新'), findsOneWidget);
      expect(
        tester
            .widget<SelectableText>(
              find.descendant(
                of: summary,
                matching: find.byType(SelectableText),
              ),
            )
            .data,
        name,
      );
      expect(shelf.records().any((r) => '${r.item.title}.txt' == name), isTrue);
      await tester.tap(find.text('知道了'));
      await pumpReaderAndSettle(tester);
      expect(summary, findsNothing);
    });
  }

  testWidgets('removing a local book from the shelf keeps history readable', (
    tester,
  ) async {
    final book = await prepareLocalBook(tester, 'shelf');
    final item = localItem(book);
    await addLocalHistory(tester, book);
    await tester.runAsync(() => ShelfStore.instance.add(item));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpReaderWidget(tester, const MaterialApp(home: LibraryPage()));
    await pumpReaderAndSettle(tester);

    final shelfRow = find.byKey(ValueKey('shelf-book-book:${book.id}'));
    expect(shelfRow, findsOneWidget);
    await tester.longPress(shelfRow);
    await pumpReaderAndSettle(tester);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('shelf-remove-action')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    for (var i = 0; i < 60 && ShelfStore.instance.records().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await pumpReaderAndSettle(tester);
    expect(ShelfStore.instance.records(), isEmpty);
    // The imported files stay on disk so saved history is not a dead entry.
    final kept = await tester.runAsync(
      () => ImportedBookStore.instance.book(book.id),
    );
    expect(kept, isNotNull);
    expect(kept!.chapters, isNotEmpty);
    final stored = await tester.runAsync(
      () => ImportedBookStore.instance.chapterText(
        book.id,
        kept.chapters.first.itemId,
      ),
    );
    expect(stored, contains('shelf 本地正文内容'));

    await tester.tap(find.text('浏览历史'));
    await pumpReaderAndSettle(tester);
    final historyRow = find.byKey(ValueKey('shelf-book-book:${book.id}'));
    expect(historyRow, findsOneWidget);
    await tester.tap(historyRow);
    await waitFor(tester, find.byType(ReaderPage));
    await pumpReaderAndSettle(tester);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, book.id);
    expect(reader.localOnly, isTrue);
    expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });
}
