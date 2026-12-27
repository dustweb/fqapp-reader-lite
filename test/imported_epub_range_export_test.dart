import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/book_export_service.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/export_directory_preferences.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import 'support/temp_dir.dart';

class _DiskSink implements EpubSink {
  const _DiskSink(this.file);

  final File file;

  @override
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  }) async {
    await file.writeAsBytes(bytes, flush: true);
    return ExportTarget(path: file.path, isPublic: false);
  }
}

Uint8List _png(int red) {
  final image = img.Image(width: 2, height: 1, numChannels: 4);
  image.setPixelRgba(0, 0, red, 30, 40, 255);
  image.setPixelRgba(1, 0, red, 30, 40, 0);
  return img.encodePng(image);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = ImportedBookStore.instance;
  final selectedImage = _png(120);
  late Directory root;
  late Uint8List original;
  late ImportedBook book;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('fqapp-epub-range-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await deleteTempDir(root);
    });
    expect((await getApplicationSupportDirectory()).path, root.path);
    original = await buildEpubArchive(
      title: '山路',
      author: '林川',
      coverBytes: _png(10),
      coverExtension: 'png',
      sourceResources: {'other.png': _png(60), 'shared.png': selectedImage},
      chapters: [
        for (var i = 1; i <= 4; i++)
          EpubExportChapter(
            id: 'c$i',
            title: '第$i章',
            body: ChapterContent(
              blocks: [
                ChapterParagraph('山路正文 $i'),
                if (i == 1)
                  const ChapterImage(
                    url: 'epub-resource:/other.png',
                    alt: '远山',
                  ),
                if (i >= 3)
                  ChapterImage(url: 'epub-resource:/shared.png', alt: '渡口 $i'),
              ],
            ).toCacheText(),
          ),
      ],
    );
  });

  setUp(() async {
    book = await store.importBytes(fileName: '山路.epub', bytes: original);
  });

  File local(String name) => File('${book.directory}/$name');

  Future<({Archive zip, List<ChapterContent> bodies})> exportRange(
    int start,
    int end, {
    String? coverOverride,
  }) async {
    final output = File('${root.path}/${book.id}.epub');
    final catalog = await BookExportSourceResolver.loadCatalog(
      item: book.toMediaItem(),
      coverOverride: coverOverride,
    );
    final runner = BookExportRunner(epubSinkFactory: (_) => _DiskSink(output));
    addTearDown(runner.dispose);
    final result = await runner.run(
      catalog: catalog,
      format: BookExportFormat.epub,
      range: BookExportRange.custom(start: start, end: end),
      directory: ExportDirectorySelection.defaultDirectory,
    );
    expect(result.succeeded, isTrue, reason: result.message);
    expect(result.failedChapters, isEmpty);
    expect(result.exportedCount, end - start + 1);
    final bytes = await output.readAsBytes();
    expect(bytes, result.exportedBytes);
    final parsed = parseImportedBookBytes(
      fileName: result.fileName!,
      bytes: bytes,
    );
    expect(parsed.chapters.map((c) => c.title), [
      for (var i = start; i <= end; i++) '第$i章',
    ]);
    final zip = ZipDecoder().decodeBytes(bytes, verify: true);
    expect(
      zip.findFile('EPUB/images/cover.png')!.content,
      await File(book.coverPath!).readAsBytes(),
    );
    return (
      zip: zip,
      bodies: [
        for (final c in parsed.chapters) ChapterContent.fromCacheText(c.text),
      ],
    );
  }

  test(
    'text-only range skips the original and unrelated chapter files even on cover fallback',
    () async {
      final outer = Zone.current;
      final opened = <String>[];
      final result = await IOOverrides.runZoned(
        () => exportRange(2, 2, coverOverride: '${root.path}/missing.png'),
        createFile: (path) {
          final name = path.replaceAll('\\', '/').split('/').last;
          if (name == 'source.epub' || book.chapterFiles.contains(name)) {
            opened.add(name);
          }
          return outer.run(() => File(path));
        },
      );
      expect(opened, [book.chapterFiles[1]]);
      expect(result.bodies.single.legacyText, contains('山路正文 2'));
      expect(result.bodies.single.images, isEmpty);
      expect(await local('source.epub').readAsBytes(), original);
    },
  );

  test(
    'only the selected illustration is embedded once across chapters',
    () async {
      final result = await exportRange(3, 4);
      final images = result.zip.where(
        (f) => f.name.startsWith('EPUB/images/image_'),
      );
      expect(images.single.content, selectedImage);
      expect(result.bodies.map((c) => c.images.single.alt), ['渡口 3', '渡口 4']);
      expect(await local('source.epub').readAsBytes(), original);
    },
  );

  test('duplicate ZIP names cannot silently replace the selected image', () {
    final archive = ZipDecoder().decodeBytes(original, verify: true);
    final image = archive.firstWhere(
      (f) => f.name.startsWith('EPUB/images/image_'),
    );
    final output = OutputMemoryStream();
    try {
      final encoder = ZipEncoder()..startEncode(output);
      for (final file in archive) {
        encoder.add(ArchiveFile.bytes(file.name, file.content));
      }
      encoder.add(ArchiveFile.bytes(image.name, _png(254)));
      encoder.endEncode();
      expect(
        () => parseImportedBookBytes(
          fileName: 'duplicate.epub',
          bytes: output.getBytes(),
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('重复'),
          ),
        ),
      );
    } finally {
      output.closeSync();
    }
  });

  test('an export opens the original only once and only for images', () async {
    final output = File('${root.path}/images.epub');
    final exporter = BookEpubExport(sink: _DiskSink(output));
    addTearDown(exporter.dispose);
    var opens = 0;
    Future<void> run({required bool allChapters}) => exporter.start(
      bookId: book.id,
      title: book.title,
      directoryLoader: (_) async =>
          allChapters ? book.chapters : [book.chapters[1]],
      chapterLoader: (chapter) => store.chapterText(book.id, chapter.itemId),
      localArchiveLoader: () {
        opens++;
        return book.openEpubArchive();
      },
    );

    await run(allChapters: false);
    expect(exporter.value.target, isNotNull);
    expect(opens, 0);
    await run(allChapters: true);
    expect(exporter.value.target, isNotNull);
    expect(opens, 1);
    final zip = ZipDecoder().decodeBytes(
      await output.readAsBytes(),
      verify: true,
    );
    expect(
      zip.where((f) => f.name.startsWith('EPUB/images/image_')),
      hasLength(2),
    );
  });

  test(
    'a slow source archive uses the book budget, not a chapter timeout',
    () async {
      final output = File('${root.path}/slow.epub');
      final exporter = BookEpubExport(
        sink: _DiskSink(output),
        timeout: const Duration(milliseconds: 10),
      );
      addTearDown(exporter.dispose);
      final archive = Archive()
        ..addFile(ArchiveFile.bytes('photo.png', selectedImage));
      await exporter.start(
        bookId: book.id,
        title: book.title,
        directoryLoader: (_) async => [book.chapters.first],
        chapterLoader: (_) async => ChapterContent(
          blocks: const [
            ChapterParagraph('正文'),
            ChapterImage(url: 'epub-resource:/photo.png', alt: '照片'),
          ],
        ).toCacheText(),
        localArchiveLoader: () =>
            Future.delayed(const Duration(milliseconds: 40), () => archive),
      );
      expect(exporter.value.target?.path, output.path);
      final zip = ZipDecoder().decodeBytes(
        await output.readAsBytes(),
        verify: true,
      );
      expect(
        zip.findFile('EPUB/images/image_00001.png')?.content,
        selectedImage,
      );
    },
  );

  testWidgets('an unresponsive archive times out before publishing', (
    tester,
  ) async {
    final output = File('${root.path}/expired.epub');
    final exporter = BookEpubExport(sink: _DiskSink(output));
    addTearDown(exporter.dispose);
    final archive = Completer<Archive>();
    final running = exporter.start(
      bookId: book.id,
      title: book.title,
      directoryLoader: (_) async => [book.chapters.first],
      chapterLoader: (_) async => ChapterContent(
        blocks: const [
          ChapterParagraph('正文'),
          ChapterImage(url: 'epub-resource:/photo.png', alt: '照片'),
        ],
      ).toCacheText(),
      localArchiveLoader: () => archive.future,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    expect(exporter.value.running, isTrue);
    await tester.pump(const Duration(seconds: 90));
    expect(exporter.value.running, isFalse);
    expect(exporter.value.message, contains('打包或校验失败'));
    archive.complete(Archive());
    await running;
    await tester.pump();
    expect(exporter.value.target, isNull);
    expect(output.existsSync(), isFalse);
  });

  test('cancelling a pending archive load never publishes a file', () async {
    final output = File('${root.path}/cancelled.epub');
    final exporter = BookEpubExport(sink: _DiskSink(output));
    addTearDown(exporter.dispose);
    final loading = Completer<void>();
    final archive = Completer<Archive>();
    final running = exporter.start(
      bookId: book.id,
      title: book.title,
      directoryLoader: (_) async => [book.chapters.first],
      chapterLoader: (chapter) => store.chapterText(book.id, chapter.itemId),
      localArchiveLoader: () {
        loading.complete();
        return archive.future;
      },
    );
    try {
      await loading.future.timeout(const Duration(seconds: 5));
      expect(exporter.value.canCancel, isTrue);
      exporter.cancel();
      await running.timeout(const Duration(seconds: 2));
      expect(exporter.value.cancelled, isTrue);
      expect(await output.exists(), isFalse);
    } finally {
      archive.complete(ZipDecoder().decodeBytes(original, verify: true));
    }
    await Future<void>.delayed(Duration.zero);
    expect(exporter.value.target, isNull);
    expect(await output.exists(), isFalse);
  });

  test(
    'missing illustration keeps the saved text and image description',
    () async {
      final chapter = local(book.chapterFiles[2]);
      final edited = ChapterContent(
        blocks: const [
          ChapterParagraph('保存的内容'),
          ChapterImage(url: 'epub-resource:/missing.png', alt: '失落的插画'),
        ],
      ).toCacheText();
      await chapter.writeAsString(edited);
      final result = await exportRange(3, 3);
      expect(result.bodies.single.images, isEmpty);
      expect(result.bodies.single.legacyText, contains('保存的内容'));
      expect(result.bodies.single.legacyText, contains('失落的插画'));
      expect(await chapter.readAsString(), edited);
    },
  );

  for (final field in ['sourceSha256', 'sourceByteLength', 'legacy']) {
    test('retained illustration respects $field metadata', () async {
      final file = local('book.json');
      final manifest = jsonDecode(await file.readAsString()) as Map;
      if (field == 'legacy') {
        manifest.remove('sourceSha256');
        manifest.remove('sourceByteLength');
      } else {
        manifest[field] = field == 'sourceSha256'
            ? '0' * 64
            : original.length + 1;
      }
      final saved = jsonEncode(manifest);
      await file.writeAsString(saved);
      store.invalidateCache(book.id);
      final result = await exportRange(3, 3);
      final chapter = result.bodies.single;
      expect(chapter.legacyText, contains('山路正文 3'));
      if (field == 'legacy') {
        expect(chapter.images.single.alt, '渡口 3');
      } else {
        expect(chapter.images, isEmpty);
        expect(chapter.legacyText, contains('渡口 3'));
      }
      expect(await file.readAsString(), saved);
      expect(await local('source.epub').readAsBytes(), original);
    });
  }
}
