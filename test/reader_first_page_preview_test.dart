import 'package:flutter_test/flutter_test.dart';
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

ReaderPage _reader(MemoryReaderStore store, {Chapter? chapter}) => ReaderPage(
  bookId: 'local_first_page',
  title: '长篇小说',
  chapters: [chapter ?? _chapter],
  startIndex: 0,
  localOnly: true,
  readerStore: store,
  chapterCache: MemoryChapterCache(),
  chapterLoader: (chapter) async => chapter.itemId == 'a' ? _body : '归途的正文。',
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
