import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_epub_document.dart';

import 'support/temp_dir.dart';

void main() {
  late ImportedBookStore store;
  late Uint8List source;
  late ImportedBook book;
  const middle = 3;

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('fqapp-epub-window-');
    addTearDown(() => deleteTempDir(root));
    store = ImportedBookStore(rootDirectoryProvider: () async => root);
    source = await buildEpubArchive(
      title: '山行',
      author: '林川',
      chapters: [
        for (var i = 0; i < 7; i++)
          EpubExportChapter(id: 'c$i', title: '第${i + 1}章', body: '山路正文 $i'),
      ],
    );
  });

  setUp(() async {
    book = await store.importBytes(fileName: '山行.epub', bytes: source);
  });

  String id(int index) => book.chapters[index].itemId;
  File local(String name) => File('${book.directory}/$name');
  File saved(int index) => local(book.chapterFiles[index]);
  Future<ReaderEpubDocument> open() async =>
      (await store.epubDocument(book.id, chapterId: id(middle)))!;

  test(
    'window retains the full spine, navigation and history coordinates',
    () async {
      final full = (await store.epubDocument(book.id))!;
      final doc = await open();
      expect(
        doc.sections.map((s) => s.chapterId),
        book.chapters.map((c) => c.itemId),
      );
      expect(doc.toJson(), full.toJson());
      expect(doc.outline!.toJson(), full.outline!.toJson());
      final reversed = doc.outline!.ordered(true);
      final entry = reversed.forChapter(id(1), 0)!;
      expect(entry.chapterId, id(1));
      expect(reversed.readableIndex(entry), 5);
      await doc.verifyRemaining();
    },
  );

  for (final index in [middle - 1, middle, middle + 1]) {
    test('opening checks saved chapter $index in the initial window', () async {
      await saved(index).writeAsString('已变化的正文');
      await expectLater(open(), throwsFormatException);
      expect(await saved(index).readAsString(), '已变化的正文');
    });
  }

  test(
    'a damaged distant text is rejected on jump and on deferred audit',
    () async {
      await saved(0).writeAsString('远章已变化');
      final doc = await open();
      expect(await doc.readSection(id(middle)), contains('山路正文 $middle'));
      await expectLater(doc.verifyChapter(id(0)), throwsFormatException);
      final reopened = await open();
      await expectLater(reopened.verifyRemaining(), throwsFormatException);
      expect(reopened.isChapterVerified(id(0)), isFalse);
      expect(reopened.isChapterVerified(id(6)), isTrue);
    },
  );

  test(
    'paused sessions allow foreground jumps and stop independently',
    () async {
      final docs = await Future.wait([open(), open()]);
      final first = docs.first;
      final second = docs.last;
      first.pauseVerification(true);
      final paused = first.verifyRemaining();
      await Future.wait([first.verifyChapter(id(6)), second.verifyRemaining()]);
      expect(first.isChapterVerified(id(0)), isFalse);
      expect(first.isChapterVerified(id(6)), isTrue);
      expect(second.isChapterVerified(id(0)), isTrue);
      first.stopVerification();
      await paused;
      expect(first.isChapterVerified(id(0)), isFalse);
      final resumed = await open();
      resumed.pauseVerification(true);
      final scan = resumed.verifyRemaining();
      resumed.pauseVerification(false);
      await scan;
      expect(resumed.isChapterVerified(id(0)), isTrue);
    },
  );

  test(
    'a jump shares the in-flight background read of the same chapter',
    () async {
      final doc = await open();
      final outer = Zone.current;
      var reads = 0;
      await IOOverrides.runZoned(
        () => Future.wait([doc.verifyRemaining(), doc.verifyChapter(id(0))]),
        createFile: (path) {
          if (path.endsWith(book.chapterFiles[0])) reads++;
          return outer.run(() => File(path));
        },
      );
      expect(reads, 1);
    },
  );

  test('opening repairs a missing current image and stylesheet', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAwUBAScY42YAAAAASUVORK5CYII=',
    );
    final illustrated = await buildEpubArchive(
      title: '画册',
      author: '林川',
      chapters: [
        EpubExportChapter(
          id: 'a',
          title: '溪流',
          body: ChapterContent(
            blocks: const [
              ChapterParagraph('流水'),
              ChapterImage(url: 'epub-resource:/stream.png', alt: '溪水'),
            ],
          ).toCacheText(),
        ),
      ],
      sourceResources: {'stream.png': png},
    );
    book = await store.importBytes(fileName: '画册.epub', bytes: illustrated);
    final full = (await store.epubDocument(book.id))!;
    final assets = await Directory(full.directory)
        .list(recursive: true)
        .where((e) => e.path.endsWith('.css') || e.path.endsWith('.png'))
        .cast<File>()
        .toList();
    expect(assets, hasLength(2));
    for (final asset in assets) {
      final original = await asset.readAsBytes();
      await asset.delete();
      await store.epubDocument(book.id, chapterId: id(0));
      expect(await asset.readAsBytes(), original);
    }
  });

  test(
    'opening repairs a missing neighbour but still checks XHTML on read',
    () async {
      final doc = await open();
      final path = doc.sections[middle + 1].path;
      final file = File('${doc.directory}/$path');
      final bytes = await file.readAsBytes();
      await file.delete();
      final repaired = await open();
      expect(await file.readAsBytes(), bytes);
      await file.writeAsString('<html><body>替换内容</body></html>');
      await expectLater(
        repaired.readSection(id(middle + 1)),
        throwsFormatException,
      );
    },
  );

  test('an older navigation marker is upgraded without rewriting it', () async {
    final full = (await store.epubDocument(book.id))!;
    final marker = local('epub-document-v2/publication.json');
    final old = jsonDecode(await marker.readAsString()) as Map
      ..remove('outlineVersion')
      ..remove('outline')
      ..remove('navigation');
    final original = jsonEncode(old);
    await marker.writeAsString(original);
    final doc = await open();
    expect(doc.toJson(), full.toJson());
    expect(doc.outline!.toJson(), full.outline!.toJson());
    expect(await marker.readAsString(), original);
  });

  test('a broken derived marker is rebuilt from a verified source', () async {
    final marker = local('epub-document-v2/publication.json');
    await marker.writeAsString('{');
    final doc = await open();
    expect(await doc.readSection(id(middle)), contains('山路正文 $middle'));
    final repaired = jsonDecode(await marker.readAsString()) as Map;
    expect(repaired['sourceHash'], book.sourceSha256);
  });

  for (final changeLength in [false, true]) {
    test(
      'a changed original never replaces the publication (length change $changeLength)',
      () async {
        final marker = local('epub-document-v2/publication.json');
        final previous = await marker.readAsBytes();
        final changed = Uint8List.fromList(source);
        // Change only the first entry's DOS timestamp, leaving the text intact.
        changed[10] ^= 1;
        await local(
          'source.epub',
        ).writeAsBytes(changeLength ? [...changed, 0] : changed);
        await expectLater(open(), throwsFormatException);
        await expectLater(store.epubDocument(book.id), throwsFormatException);
        expect(await marker.readAsBytes(), previous);
        expect(await saved(middle).readAsString(), contains('山路正文 $middle'));
      },
    );
  }

  test(
    'legacy imports without source metadata still verify all saved text',
    () async {
      final manifest = local('book.json');
      final data = jsonDecode(await manifest.readAsString()) as Map
        ..remove('sourceSha256')
        ..remove('sourceByteLength');
      await manifest.writeAsString(jsonEncode(data));
      expect(await (await open()).readSection(id(0)), contains('山路正文 0'));
      await saved(0).writeAsString('旧书远章已变化');
      await expectLater(open(), throwsFormatException);
    },
  );

  test(
    'stopping background work does not disable explicit verification',
    () async {
      await saved(0).writeAsString('远章已变化');
      final doc = await open();
      doc.stopVerification();
      final outer = Zone.current;
      final touched = <String>[];
      await IOOverrides.runZoned(
        () => doc.verifyRemaining(),
        createFile: (path) {
          final name = path.replaceAll('\\', '/').split('/').last;
          if (book.chapterFiles.contains(name)) touched.add(name);
          return outer.run(() => File(path));
        },
      );
      expect(touched, isEmpty);
      await expectLater(doc.verifyChapter(id(0)), throwsFormatException);
    },
  );
}
