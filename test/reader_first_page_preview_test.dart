import 'package:flutter/services.dart'
    show FontLoader, JSONMessageCodec, SystemChannels, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

import 'support/fakes.dart';

final _preview = find.byKey(const ValueKey('reader-first-page-preview'));
final _pager = find.byType(ReaderPagedView);
final _chapter = Chapter(itemId: 'a', title: '山间晨读', volumeName: '正文');
final _body = List.generate(
  850,
  (i) => '林舟读到第$i段。山间的清风吹过松林，溪水在石缝里流淌。抬眼望去，远处有几户人家。',
).join('\n');

ReaderPage _reader(MemoryReaderStore store, {Chapter? chapter, String? body}) =>
    ReaderPage(
      bookId: 'local_first_page',
      title: '长篇小说',
      chapters: [chapter ?? _chapter],
      startIndex: 0,
      localOnly: true,
      readerStore: store,
      chapterCache: MemoryChapterCache(),
      chapterLoader: (chapter) async =>
          chapter.itemId == 'a' ? body ?? _body : '归途的正文。',
    );

Future<void> _waitForPreview(WidgetTester tester) async {
  for (var i = 0; i < 60 && _preview.evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(_preview, findsOneWidget);
  expect(_pager, findsNothing);
}

ReaderPageContent _previewContent(WidgetTester tester) =>
    tester.widget<ReaderPageContent>(
      find.descendant(of: _preview, matching: find.byType(ReaderPageContent)),
    );

List<Object> _fragments(ReaderTextPage page) => [
  for (final f in page.fragments)
    (f.block.index, f.start, f.end, f.column, f.top, f.height, f.text),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);
  setUp(() {
    SharedPreferences.setMockInitialValues({'reader_page_mode': 'paged'});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  test('a page needs a confirmed break and keeps its original lines', () {
    for (final prefs in [
      const ReaderPreferences(columnMode: ReaderColumnMode.single),
      const ReaderPreferences(columnMode: ReaderColumnMode.dual),
      const ReaderPreferences(textLayoutMode: ReaderTextLayoutMode.vertical),
    ]) {
      final builder = ReaderChapterLayoutBuilder(
        title: _chapter.title,
        content: ChapterContent.fromPlainText(_body.substring(0, 4400)),
        spec: ReaderLayoutSpec(
          viewport: const Size(720, 420),
          textScaler: const TextScaler.linear(1.5),
          preferences: prefs,
          fontFamily: null,
        ),
      );
      builder.step(maxElements: 1);
      expect(builder.completedFirstPage, isNull);
      while (!builder.isDone && builder.completedFirstPage == null) {
        builder.step(maxElements: 1);
      }
      expect(builder.isDone, isFalse);
      final preview = builder.completedFirstPage!;
      builder.measureAll();
      final actual = builder.result!.pages.first;
      expect(_fragments(preview), _fragments(actual));
      expect(preview.fragments.last.block, same(actual.fragments.last.block));
    }
  });

  testWidgets('preview is read only, then turns and saves the correct page', (
    tester,
  ) async {
    final store = MemoryReaderStore();
    await pumpReaderWidget(tester, MaterialApp(home: _reader(store)));
    await _waitForPreview(tester);
    final page = _previewContent(tester).page;
    expect(find.textContaining('林舟读到第0段', findRichText: true), findsOneWidget);
    expect(find.bySemanticsLabel('正在排版本章，当前为首页预览'), findsOneWidget);
    await tester.dragFrom(tester.getCenter(_preview), const Offset(-220, 0));
    await tester.pump();
    expect(store.entry, isNull);
    expect(_preview, findsOneWidget);
    await pumpReaderAndSettle(tester);
    expect(_preview, findsNothing);
    final pager = tester.widget<ReaderPagedView>(_pager);
    expect(pager.pageIndex, 0);
    expect(_fragments(pager.layout.pages.first), _fragments(page));
    final rect = tester.getRect(_pager);
    await tester.tapAt(Offset(rect.right - 40, rect.center.dy));
    await pumpReaderAndSettle(tester);
    await tester.pump(const Duration(milliseconds: 600));
    await pumpReaderAndSettle(tester);
    expect(tester.widget<ReaderPagedView>(_pager).pageIndex, 1);
    expect(store.entry?['textOffset'], pager.layout.pages[1].start);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved locations never flash the opening page', (tester) async {
    final store = MemoryReaderStore(
      entry: {
        'id': 'local_first_page',
        'kind': 'book',
        'chapterId': _chapter.itemId,
        'positionVersion': 2,
        'textOffset': 12000,
      },
    );
    await pumpReaderWidget(tester, MaterialApp(home: _reader(store)));
    for (var i = 0; i < 500 && _pager.evaluate().isEmpty; i++) {
      expect(_preview, findsNothing);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final pager = tester.widget<ReaderPagedView>(_pager);
    expect(pager.pageIndex, greaterThan(0));
    expect(pager.layout.pages[pager.pageIndex].start, lessThanOrEqualTo(12000));
    expect(
      pager.layout.pages[pager.pageIndex].end,
      greaterThanOrEqualTo(12000),
    );
  });

  testWidgets('reopening restores the latest anchor and releases old lines', (
    tester,
  ) async {
    final store = MemoryReaderStore();
    Future<ReaderPagedView> open({Chapter? chapter}) async {
      await pumpReaderWidget(
        tester,
        ProviderScope(
          child: MaterialApp(home: _reader(store, chapter: chapter)),
        ),
      );
      await pumpReaderAndSettle(tester);
      return tester.widget<ReaderPagedView>(_pager);
    }

    Future<void> leave() async {
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: SizedBox.shrink())),
      );
      await pumpReaderAndSettle(tester);
    }

    final initial = (await open()).layout;
    await leave();
    final middle = initial.pages.length ~/ 2;
    final anchor = initial.pages[middle].start;
    store.entry = {
      ...store.entry!,
      'positionVersion': 2,
      'textOffset': initial.sourceOffsetForDisplay(anchor),
    };
    final resumed = await open();
    expect(resumed.pageIndex, middle);
    expect(
      _fragments(resumed.layout.pages[middle]),
      _fragments(initial.pages[middle]),
    );
    expect(resumed.layout.blocks[2], isNot(same(initial.blocks[2])));
    expect(resumed.layout.blocks[2].lines, same(initial.blocks[2].lines));
    final rect = tester.getRect(_pager);
    await tester.tapAt(Offset(rect.right - 40, rect.center.dy));
    await pumpReaderAndSettle(tester);
    await leave();
    final next = initial.pages[middle + 1].start;
    expect(store.entry?['textOffset'], initial.sourceOffsetForDisplay(next));

    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.system.name,
      const JSONMessageCodec().encodeMessage({'type': 'memoryPressure'}),
      (_) {},
    );
    final fresh = await open();
    expect(fresh.pageIndex, middle + 1);
    expect(fresh.layout.blocks[2].lines, isNot(same(initial.blocks[2].lines)));
    await leave();
    await tester.pump(const Duration(minutes: 1));
    final expired = await open();
    expect(
      expired.layout.blocks[2].lines,
      isNot(same(fresh.layout.blocks[2].lines)),
    );
    expect(expired.pageIndex, middle + 1);
    await leave();
    final revised = await open(
      chapter: Chapter(
        itemId: _chapter.itemId,
        title: _chapter.title,
        volumeName: _chapter.volumeName,
        version: 'updated',
      ),
    );
    expect(
      revised.layout.blocks[2].lines,
      isNot(same(expired.layout.blocks[2].lines)),
    );
    expect(revised.pageIndex, middle + 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a font loaded during sliced restore discards handed-off lines', (
    tester,
  ) async {
    // Keep the spec stable even if the font changes the spacing glyph height.
    SharedPreferences.setMockInitialValues({
      'reader_page_mode': 'paged',
      'reader_paragraph_spacing': 0.0,
    });
    const family = 'ReaderLateFont';
    final theme = ThemeData(fontFamily: family);
    final store = MemoryReaderStore();
    final paragraphs = List.generate(
      1000,
      (i) =>
          'Paragraph $i. A little more text to make sure that the width '
          'of the font affects line wrapping.',
    );
    Future<void> open() => pumpReaderWidget(
      tester,
      ProviderScope(
        child: MaterialApp(
          theme: theme,
          home: _reader(store, body: paragraphs.join('\n')),
        ),
      ),
    );
    Future<void> leave() async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(theme: theme, home: const SizedBox.shrink()),
        ),
      );
      await pumpReaderAndSettle(tester);
    }

    await open();
    await pumpReaderAndSettle(tester);
    final initial = tester.widget<ReaderPagedView>(_pager).layout;
    await leave();
    // Measuring some edited paragraphs keeps the job in progress even on
    // fast hosts. Both the first and last paragraphs still match the cache.
    for (var i = 10; i < 360; i++) {
      paragraphs[i] = paragraphs[i].replaceFirst('Paragraph', 'paragraph');
    }
    final saved = {...store.entry!, 'positionVersion': 2, 'textOffset': 14500};
    store.entry = saved;
    await open();
    // Wait for chapter loading to finish and the first slice to take the cache.
    final pending = find.byKey(const ValueKey('reader-layout-progress'));
    for (var i = 0; i < 60 && pending.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(pending, findsOneWidget);
    await tester.runAsync(() async {
      final loader = FontLoader(family)
        ..addFont(rootBundle.load('assets/fonts/RobotoMono-Medium.ttf'));
      await loader.load();
    });
    await pumpReaderAndSettle(tester);
    final resumed = tester.widget<ReaderPagedView>(_pager);
    await leave();
    await tester.pump(const Duration(minutes: 2));
    store.entry = saved;
    await open();
    await pumpReaderAndSettle(tester);
    final fresh = tester.widget<ReaderPagedView>(_pager);
    expect(fresh.layout.spec, initial.spec);
    expect(fresh.layout.pages.length, isNot(initial.pages.length));
    expect(resumed.layout.pages.length, fresh.layout.pages.length);
    expect(resumed.pageIndex, fresh.pageIndex);
    for (final i in [1, initial.blocks.length - 1]) {
      expect(
        resumed.layout.blocks[i].lines,
        isNot(same(initial.blocks[i].lines)),
      );
    }
    expect(
      _fragments(resumed.layout.pages[resumed.pageIndex]),
      _fragments(fresh.layout.pages[fresh.pageIndex]),
    );
  });

  testWidgets(
    'height-only resize keeps a saved page and cancels stale reflow',
    (tester) async {
      const initialSize = Size(900, 560);
      await tester.binding.setSurfaceSize(initialSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = MemoryReaderStore();
      await pumpReaderWidget(tester, MaterialApp(home: _reader(store)));
      await pumpReaderAndSettle(tester);
      ReaderPagedView pager() => tester.widget<ReaderPagedView>(_pager);
      Future<void> nextPage() async {
        final rect = tester.getRect(_pager);
        await tester.tapAt(Offset(rect.right - 40, rect.center.dy));
        await pumpReaderAndSettle(tester);
        await tester.pump(const Duration(milliseconds: 600));
        await pumpReaderAndSettle(tester);
      }

      final original = pager().layout;
      await nextPage();
      final anchor = original.pages[1].start;
      expect(store.entry?['textOffset'], anchor);

      // Start a width-dependent reflow and return to the previous width before
      // it finishes. Only the height differs from the still-visible layout.
      await tester.binding.setSurfaceSize(const Size(360, 460));
      await tester.pump();
      await tester.binding.setSurfaceSize(const Size(900, 460));
      await pumpReaderAndSettle(tester);
      final resized = pager();
      expect(resized.layout.blocks, same(original.blocks));
      expect(resized.layout.pages.length, greaterThan(original.pages.length));
      expect(resized.layout.pages[resized.pageIndex].start, anchor);
      expect(store.entry?['textOffset'], anchor);
      expect(_preview, findsNothing);

      await tester.binding.setSurfaceSize(initialSize);
      await pumpReaderAndSettle(tester);
      expect(pager().layout, same(original));
      expect(pager().pageIndex, 1);
      await nextPage();
      expect(pager().pageIndex, 2);
      expect(store.entry?['textOffset'], original.pages[2].start);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a new viewport or chapter discards the pending preview', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(350, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = MemoryReaderStore();
    await pumpReaderWidget(tester, MaterialApp(home: _reader(store)));
    await _waitForPreview(tester);
    final first = _previewContent(tester);
    await tester.binding.setSurfaceSize(const Size(900, 480));
    await tester.pump();
    await _waitForPreview(tester);
    final second = _previewContent(tester);
    expect(second.spec.viewport.width, greaterThan(first.spec.viewport.width));
    expect(second.page, isNot(same(first.page)));
    final next = Chapter(itemId: 'b', title: '归途', volumeName: '正文');
    await tester.pumpWidget(MaterialApp(home: _reader(store, chapter: next)));
    await pumpReaderAndSettle(tester);
    expect(_preview, findsNothing);
    expect(find.textContaining('归途的正文', findRichText: true), findsOneWidget);
    expect(find.textContaining('林舟读到', findRichText: true), findsNothing);
    expect(store.entry?['chapterId'], 'b');
    expect(tester.takeException(), isNull);
  });

  testWidgets('back exits while the preview is visible without saving', (
    tester,
  ) async {
    final store = MemoryReaderStore();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        initialRoute: '/reader',
        home: const Scaffold(body: Text('书架')),
        routes: {'/reader': (_) => _reader(store)},
      ),
    );
    await _waitForPreview(tester);
    await tester.binding.handlePopRoute();
    await pumpReaderAndSettle(tester);
    expect(find.text('书架'), findsOneWidget);
    expect(find.byType(ReaderPage), findsNothing);
    expect(store.entry, isNull);
    expect(tester.takeException(), isNull);
  });
}
