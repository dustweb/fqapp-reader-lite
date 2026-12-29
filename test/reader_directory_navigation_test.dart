import 'dart:async';
import 'dart:ui' show Tristate;
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/text_replacement_engine.dart';
import 'package:fqapp/services/text_replacement_store.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/system_insets_scope.dart';
import 'package:fqapp/widgets/reader/reader_book_notes.dart';
import 'package:fqapp/widgets/reader/reader_directory_sheet.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

final _book = MediaItem(
  id: 'panel-book',
  title: '缓存书名',
  cover: '',
  author: '缓存作者',
  badge: '',
  ep: '',
  kind: 'book',
  intro: '离线保留的简介',
  categories: ['缓存分类'],
);
const _author = BookAuthor(id: 'author-7', name: '详情作者');
const _detail = BookDetail(
  bookId: 'panel-book',
  title: '完整书名',
  author: _author,
  abstract: '重新加载后的完整简介',
  tags: ['完整分类'],
);
final _chapters = [
  for (var i = 0; i < 40; i++)
    Chapter(
      itemId: 'chapter-$i',
      title: '第 $i 章${i == 2 || i == 5 ? ' · 相逢' : ''}',
      volumeName: '',
    ),
];

class _Bookmarks extends ReaderBookmarkStore {
  final records = <ReaderBookmark>[];
  @override
  Future<List<ReaderBookmark>> loadBook(String bookId) async =>
      records.where((r) => r.bookId == bookId).toList();
}

class _Underlines extends ReaderUnderlineStore {
  final paragraphs = <ReaderUnderline>[];
  final ranges = <ReaderRangeUnderline>[];
  @override
  Future<List<ReaderUnderline>> loadBook(String bookId) async =>
      paragraphs.where((r) => r.bookId == bookId).toList();
  @override
  Future<List<ReaderRangeUnderline>> loadBookRanges(String bookId) async =>
      ranges.where((r) => r.bookId == bookId).toList();
  @override
  Future<Map<String, ReaderUnderline>> load(
    String bookId,
    String chapterId,
  ) async => {
    for (final r in paragraphs)
      if (r.bookId == bookId && r.chapterId == chapterId) r.key: r,
  };
  @override
  Future<List<ReaderRangeUnderline>> loadRanges(
    String bookId,
    String chapterId,
  ) async => ranges
      .where((r) => r.bookId == bookId && r.chapterId == chapterId)
      .toList();
}

class _DirectoryFixture {
  final bookmarks = _Bookmarks();
  final insets = ValueNotifier<double>(0);
  String? selectedChapter;

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double scale = 1,
    List<Chapter>? chapters,
    ReaderThemePreset preset = ReaderThemePreset.light,
  }) async {
    final style = AppThemeStyleStore();
    await style.select(AppThemeStyle.classic);
    addTearDown(style.dispose);
    addTearDown(bookmarks.changes.dispose);
    addTearDown(insets.dispose);
    _size(tester, size);
    await pumpReaderWidget(
      tester,
      MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.classic,
        ),
        builder: (context, child) => AppUiScope(
          store: style,
          child: ValueListenableBuilder<double>(
            valueListenable: insets,
            builder: (context, bottom, _) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
                viewInsets: EdgeInsets.only(bottom: bottom),
              ),
              child: child!,
            ),
          ),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                child: const Text('打开目录'),
                onPressed: () async {
                  selectedChapter = await Navigator.of(context).push<String>(
                    MaterialPageRoute(
                      builder: (context) => RawSystemInsets(
                        child: ReaderDirectorySheet(
                          title: _book.title,
                          author: _book.author,
                          bookmarkStore: bookmarks,
                          chapters: chapters ?? _chapters,
                          currentIndex: 2,
                          currentProgress: .426,
                          cachedIds: const {'chapter-2'},
                          bookId: _book.id,
                          aiStatuses: [
                            AiChapterCheckStatus(
                              bookId: _book.id,
                              chapterId: 'chapter-2',
                              chapterVersion: '',
                              state: AiChapterCheckState.checked,
                              updatedAt: DateTime(2026),
                            ),
                          ],
                          aiController: AiReadingController.instance,
                          preset: preset,
                          onChapterSelected: (id) => Navigator.pop(context, id),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开目录'));
    await pumpReaderAndSettle(tester);
  }
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Finder _key(String key) => find.byKey(ValueKey(key));
Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await pumpReaderAndSettle(tester);
}

Future<void> _query(WidgetTester tester, String text) async {
  if (_key('reader-chapter-search').evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('搜索'));
  }
  await tester.enterText(_key('reader-chapter-search'), text);
  await tester.pump(const Duration(milliseconds: 220));
  await pumpReaderAndSettle(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    http.runWithClient(
      () => ApiClient.instance,
      () => MockClient(
        (_) async => http.Response(
          jsonEncode({'code': 0, 'data': <String, Object>{}}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );
  });
  setUp(() {
    setSingleChapterPrefs({
      'reader_page_mode': 'paged',
      'reader_page_turn_style': 'none',
    });
    resetAppUiTestDiagnostics();
    testerBinding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [
      'fqapp/system_tts',
      'fqapp/system_tts_events',
      'fqapp/native_player',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (call) async => call.method == 'initialize' ? 4000 : null,
      );
    }
  });
  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [
      'fqapp/system_tts',
      'fqapp/system_tts_events',
      'fqapp/native_player',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), null);
    }
  });

  testWidgets('directory shows selected chapter, cache state and AI status', (
    tester,
  ) async {
    final fixture = _DirectoryFixture();
    await fixture.open(tester);
    final row = _key('reader-directory-chapter-chapter-2');
    expect(row.hitTestable(), findsOneWidget);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      expect(
        tester.getSemantics(row).flagsCollection.isSelected,
        Tristate.isTrue,
      );
    } finally {
      semantics.dispose();
    }
    expect(find.text('已读 3 / 40 章 · 7.5%'), findsOneWidget);
    final ai = find.descendant(of: row, matching: find.text('AI 已校验'));
    expect(ai, findsOneWidget);
    final chapterTitle = tester.getRect(find.text(_chapters[2].title));
    final status = tester.getRect(ai);
    expect(status.top, greaterThanOrEqualTo(chapterTitle.bottom));
    expect(status.left, chapterTitle.left);
    expect(
      find.descendant(of: row, matching: find.byTooltip('未缓存')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: _key('reader-directory-chapter-chapter-3'),
        matching: find.byIcon(Icons.cloud_outlined),
      ),
      findsOneWidget,
    );
    expect(find.text('书签'), findsOneWidget);
    expect(find.byTooltip('搜索'), findsOneWidget);
  });
  testWidgets(
    'large directory scrolls to the end and opens a chapter in the last volume',
    (tester) async {
      final fixture = _DirectoryFixture();
      final chapters = [
        for (var index = 0; index < 9000; index++)
          Chapter(
            itemId: 'chapter-$index',
            title: '第 ${index + 1} 章',
            volumeName: index < 8000 ? '首卷' : '卷 $index',
          ),
      ];
      await fixture.open(tester, chapters: chapters);
      final scroll = _key('reader-directory-scroll');
      final position = tester.widget<ScrollView>(scroll).controller!.position;
      final viewport = tester.getRect(scroll);
      await tester.fling(scroll, const Offset(0, -450), 2600);
      await pumpReaderAndSettle(tester);
      expect(position.pixels, greaterThan(450));

      final handle = _key('reader-directory-fast-scroll');
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveTo(
        Offset(tester.getCenter(handle).dx, viewport.bottom),
      );
      await tester.pump();
      await gesture.up();
      await pumpReaderAndSettle(tester);
      expect(position.pixels, closeTo(position.maxScrollExtent, 1));
      final lastVolume = _key('volume:chapter-8999');
      expect(lastVolume.hitTestable(), findsOneWidget);
      expect(_key('reader-directory-chapter-chapter-2'), findsNothing);
      await _tap(tester, lastVolume);
      expect(_key('reader-directory-chapter-chapter-8999'), findsNothing);
      await _tap(tester, lastVolume);
      await tester.drag(scroll, const Offset(0, -180));
      await pumpReaderAndSettle(tester);
      final lastChapter = _key(
        'reader-directory-chapter-chapter-8999',
      ).hitTestable();
      expect(lastChapter, findsOneWidget);
      await _tap(tester, lastChapter);
      expect(fixture.selectedChapter, 'chapter-8999');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'chapter filter and reverse order return chapter ID through the directory route',
    (tester) async {
      final fixture = _DirectoryFixture();
      await fixture.open(tester);
      await _query(tester, '相逢');
      expect(find.text('找到 2 章'), findsOneWidget);
      expect(_key('reader-directory-chapter-chapter-0'), findsNothing);
      expect(
        tester.getTopLeft(_key('reader-directory-chapter-chapter-2')).dy,
        lessThan(
          tester.getTopLeft(_key('reader-directory-chapter-chapter-5')).dy,
        ),
      );
      await _tap(tester, find.text('升序'));
      expect(find.text('降序'), findsOneWidget);
      expect(
        tester.getTopLeft(_key('reader-directory-chapter-chapter-5')).dy,
        lessThan(
          tester.getTopLeft(_key('reader-directory-chapter-chapter-2')).dy,
        ),
      );
      await _tap(tester, _key('reader-directory-chapter-chapter-5'));
      expect(fixture.selectedChapter, 'chapter-5');
      expect(find.byType(ReaderDirectorySheet), findsNothing);
    },
  );

  for (final size in [const Size(320, 640), const Size(640, 320)]) {
    testWidgets(
      'directory works at ${size.width}x${size.height}, 2x text, keyboard and reduced motion',
      (tester) async {
        final fixture = _DirectoryFixture();
        await fixture.open(
          tester,
          size: size,
          scale: 2,
          preset: ReaderThemePreset.dark,
        );
        await _tap(tester, find.byTooltip('搜索'));

        // The full-screen directory Scaffold applies the keyboard inset once.
        fixture.insets.value = size.height < 400 ? 100 : 220;
        await pumpReaderAndSettle(tester);
        expect(tester.takeException(), isNull);

        expect(_key('reader-chapter-search'), findsOneWidget);
        fixture.insets.value = 0;
        await pumpReaderAndSettle(tester);
        await _query(tester, '相逢');
        expect(_key('reader-directory-chapter-chapter-2'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  testWidgets(
    'bookmark to an emptied chapter reports unavailable without waiting for layout',
    (tester) async {
      final bookmarks = _Bookmarks();
      addTearDown(bookmarks.changes.dispose);
      bookmarks.records.add(
        ReaderBookmark(
          bookId: _book.id,
          chapterId: 'target',
          title: '目标章',
          text: '待清空的摘录',
          sourceOffset: 0,
          createdAt: 1,
        ),
      );
      final style = AppThemeStyleStore();
      addTearDown(style.dispose);
      await style.select(AppThemeStyle.classic);
      final replacements = TextReplacementStore();
      addTearDown(replacements.dispose);
      await replacements.save(
        enabled: true,
        rules: [
          const TextReplacementRule(
            id: 'empty',
            pattern: '待清空的摘录',
            replacement: '',
          ),
        ],
      );
      final engine = TextReplacementEngine();
      final chapters = [
        Chapter(itemId: 'origin', title: '起始章', volumeName: ''),
        Chapter(itemId: 'target', title: '目标章', volumeName: ''),
      ];
      final contents = {
        'origin': ChapterContent.fromPlainText(
          '起始章的正文。',
          illustrationsChecked: true,
        ),
        'target': ChapterContent.fromPlainText(
          '待清空的摘录',
          illustrationsChecked: true,
        ),
      };
      for (final chapter in chapters) {
        await tester.runAsync(
          () => engine.transform(
            source: contents[chapter.itemId]!,
            chapterTitle: chapter.title,
            snapshot: replacements.snapshot,
          ),
        );
      }
      _size(tester, const Size(390, 800));
      await pumpReaderWidget(
        tester,
        AppUiHost(
          store: style,
          home: ReaderPage(
            bookId: _book.id,
            title: _book.title,
            chapters: chapters,
            startIndex: 0,
            localOnly: true,
            bookDetail: _detail,
            readerDevice: _Device(),
            readerStore: MemoryReaderStore(),
            chapterCache: MemoryChapterCache(),
            bookmarkStore: bookmarks,
            replacementStore: replacements,
            replacementEngine: engine,
            chapterLoader: (chapter) async =>
                contents[chapter.itemId]!.toCacheText(),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      await _openReaderPanel(tester);
      await _tap(tester, find.text('书签'));
      await tester.tap(find.text('待清空的摘录'));
      for (
        var i = 0;
        i < 30 && find.text('正文尚未就绪，请稍后打开书签').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('本章正文已被替换规则清空'), findsOneWidget);
      expect(find.text('正文尚未就绪，请稍后打开书签'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpReaderAndSettle(tester);
    },
  );

  for (final kind in [
    'paragraph-id',
    'paragraph-ordinal',
    'range-with-replacement',
  ]) {
    testWidgets(
      'real ReaderPage notes navigate across chapters by $kind and highlight exact source',
      (tester) async {
        final bookmarks = _Bookmarks();
        final underlines = _Underlines();
        addTearDown(bookmarks.changes.dispose);
        addTearDown(underlines.changes.dispose);
        final style = AppThemeStyleStore();
        addTearDown(style.dispose);
        await style.select(AppThemeStyle.classic);
        final replacements = TextReplacementStore();
        addTearDown(replacements.dispose);
        final engine = TextReplacementEngine();
        final source = ChapterContent(
          blocks: [
            const ChapterParagraph('短标', paraIndex: 10),
            for (var i = 0; i < 14; i++)
              ChapterParagraph(
                '第 $i 段背景文字，${'山风穿过树林，落叶在脚边发出轻响。' * 8}',
                paraIndex: 20 + i,
              ),
            const ChapterParagraph('我们在这里找到唯一目标选文，故事继续。', paraIndex: 72),
          ],
          illustrationsChecked: true,
        );
        if (kind == 'range-with-replacement') {
          await replacements.save(
            enabled: true,
            rules: [
              TextReplacementRule(
                id: 'expand-prefix',
                pattern: '短标',
                replacement: '展开之后的序章。' * 120,
              ),
            ],
          );
        }
        final originSource = ChapterContent.fromPlainText(
          '起始章的正文。',
          illustrationsChecked: true,
        );
        await tester.runAsync(
          () => engine.transform(
            source: originSource,
            chapterTitle: '起始章',
            snapshot: replacements.snapshot,
          ),
        );
        // Warm the real replacement engine outside fake async, as the reader's
        // existing replacement regressions do, so worker-isolate time is real.
        await tester.runAsync(
          () => engine.transform(
            source: source,
            chapterTitle: '目标章',
            snapshot: replacements.snapshot,
          ),
        );
        final chapters = [
          Chapter(itemId: 'origin', title: '起始章', volumeName: ''),
          Chapter(itemId: 'target', title: '目标章', volumeName: ''),
        ];
        _size(tester, const Size(390, 800));
        await pumpReaderWidget(
          tester,
          AppUiHost(
            store: style,
            home: ReaderPage(
              bookId: _book.id,
              title: _book.title,
              chapters: chapters,
              startIndex: 1,
              localOnly: true,
              bookDetail: _detail,
              readerDevice: _Device(),
              readerStore: MemoryReaderStore(),
              chapterCache: MemoryChapterCache(),
              bookmarkStore: bookmarks,
              underlineStore: underlines,
              replacementStore: replacements,
              replacementEngine: engine,
              chapterLoader: (chapter) async => chapter.itemId == 'target'
                  ? source.toCacheText()
                  : originSource.toCacheText(),
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        final reference = tester
            .widget<ReaderPagedView>(find.byType(ReaderPagedView))
            .layout;
        final paragraph = reference.blocks.singleWhere(
          (block) => block.paraIndex == 72,
        );
        final start = kind == 'range-with-replacement'
            ? paragraph.start + paragraph.text.indexOf('唯一目标选文')
            : paragraph.start;
        final end = kind == 'range-with-replacement'
            ? start + '唯一目标选文'.length
            : paragraph.end;
        final expectedPage = reference.pageForOffset(start);
        expect(expectedPage, greaterThan(0));
        String recordKey;
        if (kind == 'range-with-replacement') {
          final mark = ReaderRangeUnderline(
            bookId: _book.id,
            chapterId: 'target',
            text: '唯一目标选文',
            start: reference.sourceOffsetForDisplay(start),
            end: reference.sourceOffsetForDisplay(end),
          );
          expect(
            mark.start,
            lessThan(start),
            reason: 'Replacement prefix really shifts display coordinates.',
          );
          underlines.ranges.add(mark);
          recordKey = mark.key;
        } else {
          final mark = ReaderUnderline(
            bookId: _book.id,
            chapterId: 'target',
            text: paragraph.text,
            paraIndex: kind == 'paragraph-id' ? 72 : null,
            blockIndex: kind == 'paragraph-id' ? 999 : paragraph.index - 1,
          );
          underlines.paragraphs.add(mark);
          recordKey = mark.key;
        }
        // Leave the reference chapter through the actual catalogue route.
        await _openReaderPanel(tester);
        await _tap(tester, _key('reader-directory-chapter-origin'));
        final origin = tester.widget<ReaderPagedView>(
          find.byType(ReaderPagedView),
        );
        expect(
          origin.layout.blocks.any((b) => b.text.contains('起始章的正文')),
          isTrue,
        );
        await _openReaderPanel(tester);
        await _tap(tester, find.text('书签'));
        await _tap(tester, find.text('全书划线'));
        expect(find.widgetWithText(AppBar, '全书划线'), findsOneWidget);
        await _tap(tester, _key('reader-book-notes-open-underline:$recordKey'));
        expect(find.byType(ReaderDirectorySheet), findsNothing);
        expect(find.byType(ReaderBookNotes), findsNothing);
        final landed = tester.widget<ReaderPagedView>(
          find.byType(ReaderPagedView),
        );
        expect(landed.pageIndex, expectedPage);
        expect(landed.selection?.start, start);
        expect(landed.selection?.end, end);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpReaderAndSettle(tester);
      },
    );
  }
}

final testerBinding = TestWidgetsFlutterBinding.ensureInitialized();

Future<void> _openReaderPanel(WidgetTester tester) async {
  if (_key('reader-classic-toolbar').evaluate().isEmpty) {
    await tester.tapAt(tester.getRect(_key('reader-page-surface')).center);
    await pumpReaderAndSettle(tester);
  }
  await _tap(tester, _key('reader-catalogue-entry'));
  expect(find.byType(ReaderDirectorySheet), findsOneWidget);
  expect(
    tester
        .widget<ReaderDirectorySheet>(find.byType(ReaderDirectorySheet))
        .embedded,
    isFalse,
  );
}

class _Device extends ReaderDevice {
  @override
  Stream<ReaderDeviceStatus> get changes => const Stream.empty();
  @override
  Future<ReaderDeviceStatus?> start({
    required bool followSystem,
    required double brightness,
  }) async => ReaderDeviceStatus(
    time: DateTime(2026, 10, 30, 9),
    battery: 80,
    systemBrightness: .45,
  );
  @override
  Future<bool> setBrightness({
    required bool followSystem,
    required double brightness,
  }) async => true;
  @override
  Future<void> suspend() async {}

  @override
  Future<ReaderFont?> pickFont() async => null;
}
