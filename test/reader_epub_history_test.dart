import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/last_read_launcher.dart';
import 'package:fqapp/services/reader_history.dart';
import 'package:fqapp/widgets/reader/reader_epub_surface.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

Future<ImportedBook> _importVolume() {
  final archive = Archive();
  void add(String path, String text) =>
      archive.addFile(ArchiveFile.string(path, text));

  add('mimetype', 'application/epub+zip');
  add('META-INF/container.xml', '''
    <container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>
  ''');
  add('book.opf', '''
    <package><manifest>
      <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
      <item id="volume" href="volume.xhtml" media-type="application/xhtml+xml"/>
    </manifest><spine><itemref idref="volume"/></spine></package>
  ''');
  add('nav.xhtml', '''
    <html xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol>
      <li><a href="volume.xhtml#a">开篇</a></li>
      <li><a href="volume.xhtml#b">下篇</a></li>
    </ol></nav></body></html>
  ''');
  add('volume.xhtml', '''
    <html><body><h1>卷一</h1><h2 id="a">开篇</h2><p>甲乙</p><h2 id="b">下篇</h2><p>丙丁</p></body></html>
  ''');
  return ImportedBookStore.instance.importBytes(
    fileName: '山行.epub',
    bytes: ZipEncoder().encodeBytes(archive),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 300 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(ready(), isTrue);
  }

  testWidgets(
    'closing the reader preserves the second EPUB anchor in one physical chapter',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1380, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      setSingleChapterPrefs({
        'reader_page_mode': 'paged',
        'reader_column_mode': 'single',
        'reader_desktop_sidebar_open': true,
      });
      await prepareReaderPortTestConfiguration(tester);
      final book = (await tester.runAsync(_importVolume))!;
      final history = MemoryReaderStore();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final opening = openLocalBook(
        tester.element(find.byType(Scaffold)),
        book.toMediaItem(),
        readerStore: history,
      );

      // The route, files and initial layout can complete on different frames.
      final second = find.byKey(const ValueKey('reader-epub-navigation-1'));
      await waitFor(tester, () => history.entry != null);
      await pumpReaderAndSettle(tester);
      expect(history.entry?['epubEpisode'], 0);
      expect(second, findsOneWidget);
      await tester.tap(second);
      await pumpReaderAndSettle(tester);

      void expectSecondAnchor(Map<String, dynamic>? saved) {
        expect(saved?['chapterId'], book.chapters.single.itemId);
        expect(saved?['episode'], 0);
        expect(saved?['textOffset'], '卷一\n开篇\n甲乙\n'.length);
        expect(saved?['epubEpisode'], 1);
        expect(saved?['epubChapterCount'], 2);
        expect(saved?['progress'], 0.5);
      }

      expectSecondAnchor(history.entry);
      Navigator.of(tester.element(find.byType(ReaderPage))).pop();
      await pumpReaderAndSettle(tester);
      expect(find.byType(ReaderPage), findsNothing);
      expect(await opening, isTrue);
      expectSecondAnchor(await ReaderHistory(history).load(book.id));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'a damaged neighbor leaves the Android window readable until a real turn',
    (tester) async {
      setSingleChapterPrefs({
        'reader_page_mode': 'scroll',
        'reader_scroll_chapter_mode': 'joined',
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      final windows = <Map>[];
      late MethodChannel surface;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final args = call.arguments as Map;
          expect(args['viewType'], 'fqapp/reader_epub');
          surface = MethodChannel('fqapp/reader_epub/${args['id']}');
          messenger.setMockMethodCallHandler(surface, (call) async {
            if (call.method == 'command') {
              final data = call.arguments as Map;
              if (data['name'] == 'prepareWindow') windows.add(data);
            }
            return null;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(surface, null));
          return 1;
        }
        if (call.method == 'resize') return call.arguments;
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );
      await prepareReaderPortTestConfiguration(tester);
      final book = (await tester.runAsync(() async {
        final bytes = await buildEpubArchive(
          title: '溪边',
          author: '林川',
          chapters: [
            for (var i = 1; i <= 4; i++)
              EpubExportChapter(
                id: '$i',
                title: '第$i章',
                body: i == 4 ? '后续章节。\n' * 60 : '小溪正文 $i',
              ),
          ],
        );
        final book = await ImportedBookStore.instance.importBytes(
          fileName: '溪边.epub',
          bytes: bytes,
        );
        await File(
          '${book.directory}/${book.chapterFiles[2]}',
        ).writeAsString('第三章已改写。');
        return book;
      }))!;
      final history = MemoryReaderStore();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final opening = openLocalBook(
        tester.element(find.byType(Scaffold)),
        book.toMediaItem(),
        readerStore: history,
      );
      await waitFor(tester, () => windows.isNotEmpty);
      await pumpReaderAndSettle(tester);
      expect(windows.first['hasNext'], isTrue);
      expect(windows.first['documents'], hasLength(2));

      Future<void> event(int section, String type, {bool swipe = false}) async {
        final document = (windows.last['documents'] as List)
            .cast<Map>()
            .singleWhere((entry) => entry['section'] == section);
        await messenger.handlePlatformMessage(
          surface.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('event', {
              'type': type,
              'direction': 1,
              if (swipe) 'swipe': true,
              'docKey': document['docKey'],
              'contentRevision': document['contentRevision'],
              'section': section,
              'offset': 0,
              'endOffset': document['sourceLength'],
            }),
          ),
          (_) {},
        );
        await tester.pump();
      }

      await event(0, 'position');
      await waitFor(tester, () => history.entry?['epubEpisode'] == 0);
      // A stale overscroll must not turn when the neighbor is already ready.
      await event(0, 'boundary', swipe: true);
      await pumpReaderAndSettle(tester);
      expect(history.entry?['epubEpisode'], 0);
      await event(1, 'position');
      await waitFor(tester, () => windows.last['hasNext'] == false);
      expect(find.byType(ReaderEpubSurface), findsOneWidget);
      expect(windows.last['documents'], hasLength(2));
      expect(history.entry?['chapterId'], book.chapters[1].itemId);
      expect(history.entry?['epubEpisode'], 1);
      await event(1, 'boundary', swipe: true);
      await waitFor(
        tester,
        () => history.entry?['chapterId'] == book.chapters[2].itemId,
      );
      expect(find.byType(ReaderEpubSurface), findsNothing);
      await pumpReaderAndSettle(tester);
      expect(history.entry?['chapterId'], book.chapters[2].itemId);
      final scroll = tester.widget<ReaderJoinedScroll>(
        find.byType(ReaderJoinedScroll),
      );
      expect(scroll.chapter.text, contains('第三章已改写'));
      expect(history.entry, isNot(contains('epubEpisode')));
      expect(history.entry, isNot(contains('epubChapterCount')));
      Navigator.of(tester.element(find.byType(ReaderPage))).pop();
      await pumpReaderAndSettle(tester);
      expect(await opening, isTrue);
      expect(history.entry?['episode'], 2);
      expect(history.entry, isNot(contains('epubEpisode')));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
