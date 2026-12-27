import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/book_export_service.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/export_directory_preferences.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/platform_channel.dart';

import 'support/temp_dir.dart';

class _FileSink implements FileEpubSink {
  _FileSink(this.save);
  final Future<ExportTarget> Function(File) save;
  int saves = 0;

  @override
  Future<ExportTarget> saveEpubFile({
    required String fileName,
    required File file,
  }) {
    saves++;
    return save(file);
  }

  @override
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  }) => throw StateError('Unexpected byte save');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final chapters = [
    for (var i = 1; i <= 4; i++)
      Chapter(itemId: '$i', title: '第$i章', volumeName: ''),
  ];
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAwUBAScY42YAAAAASUVORK5CYII=',
  );
  late Directory root;
  late Directory scratch;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('fqapp-epub-stream-');
    scratch = await root.createTemp('cache-');
    addTearDown(() => deleteTempDir(root));
  });

  Future<T> withCache<T>(Future<T> Function() run) =>
      IOOverrides.runZoned(run, getSystemTempDirectory: () => scratch);

  test(
    'runner saves a validated file via desktop and keeps the small preview',
    () async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousInvoke = PlatformChannels.invoke;
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
        PlatformChannels.invoke = previousInvoke;
      });
      final destination = await root.createTemp('saved-');
      File? staged;
      var sends = 0;
      PlatformChannels.invoke = (channel, method, args) async {
        if (channel == 'fqapp/downloads' && method == 'saveBytes') {
          sends++;
          expect(args.containsKey('bytes'), isFalse);
          staged = File(args['sourcePath'] as String);
          expect(staged!.parent.parent.path, scratch.path);
          expect(args['size'], await staged!.length());
          expect(await destination.list().toList(), isEmpty);
        }
        return DesktopPlatform.instance.invoke(channel, method, args);
      };
      final runner = BookExportRunner();
      addTearDown(runner.dispose);
      var images = 0;
      final result = await withCache(
        () => runner.run(
          catalog: BookExportCatalog(
            readerId: 'test',
            title: '山川',
            author: '行者',
            cover: '',
            chapters: chapters,
            cachedChapterIds: const {},
            isLocal: true,
            offlineFallback: false,
            chapterLoader: (c, request) async {
              if (c.itemId == '2') throw StateError('正文不可用');
              if (c.itemId == '1') {
                await Future<void>.delayed(const Duration(milliseconds: 8));
              }
              return ChapterContent(
                blocks: [
                  ChapterParagraph('山川正文 ${c.itemId}'),
                  const ChapterImage(
                    url: 'https://example.invalid/a.png',
                    alt: '河流',
                  ),
                ],
              ).toCacheText();
            },
            imageLoader: (_, url) async {
              images++;
              return png;
            },
          ),
          format: BookExportFormat.epub,
          range: const BookExportRange.all(),
          directory: ExportDirectorySelection(uri: destination.path),
        ),
      );
      expect(result.succeeded, isTrue, reason: result.message);
      expect(result.failedChapters.single.chapterNumber, 2);
      expect(result.exportedCount, 3);
      expect(sends, 1);
      expect(images, 1);
      expect(await staged!.exists(), isFalse);
      expect(await scratch.list().toList(), isEmpty);
      final bytes = await File(result.target!.path).readAsBytes();
      expect(result.exportedBytes, bytes);
      final header = ByteData.sublistView(bytes);
      expect(header.getUint32(0, Endian.little), 0x04034b50);
      expect(header.getUint16(6, Endian.little) & 8, 0);
      expect(header.getUint16(8, Endian.little), 0);
      expect(header.getUint16(28, Endian.little), 0);
      expect(ascii.decode(bytes.sublist(30, 38)), 'mimetype');
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);
      final picture = archive.where((e) => e.name.endsWith('.png')).single;
      expect(picture.compression, CompressionType.none);
      expect(picture.content, png);
      expect(archive.last.name, 'EPUB/toc.ncx');
      final parsed = parseImportedBookBytes(
        fileName: 'book.epub',
        bytes: bytes,
      );
      expect(parsed.chapters.map((c) => c.title), ['第1章', '第3章', '第4章']);
      for (final (i, c) in parsed.chapters.indexed) {
        expect(c.text, contains('山川正文 ${[1, 3, 4][i]}'));
      }
    },
  );

  test(
    'cancelling after an early chapter removes a partially written ZIP',
    () async {
      final sink = _FileSink((_) async => throw StateError('Must not save'));
      final exporter = BookEpubExport(sink: sink);
      addTearDown(exporter.dispose);
      final gate = Completer<String>();
      final wroteOne = Completer<void>();
      exporter.addListener(() {
        if (exporter.value.completed == 1 && !wroteOne.isCompleted) {
          wroteOne.complete();
        }
      });
      final random = Random(42);
      final cover = Uint8List(256 * 1024)..setAll(0, png);
      for (var i = png.length; i < cover.length; i++) {
        cover[i] = random.nextInt(256);
      }
      final task = withCache(
        () => exporter.start(
          bookId: 'test',
          title: '书',
          directoryLoader: (_) async => chapters,
          chapterLoader: (chapter) async =>
              chapter.itemId == '2' ? gate.future : '正文',
          coverBytes: cover,
        ),
      );
      try {
        await wroteOne.future.timeout(const Duration(seconds: 5));
        final file = await scratch
            .list(recursive: true)
            .where((f) => f is File)
            .single;
        expect(await (file as File).length(), greaterThan(0));
        expect(sink.saves, 0);
        expect(exporter.value.canCancel, isTrue);
        exporter.cancel();
        await task.timeout(const Duration(seconds: 2));
        expect(exporter.value.cancelled, isTrue);
      } finally {
        gate.complete('晚到的正文');
      }
      await Future<void>.delayed(Duration.zero);
      expect(sink.saves, 0);
      expect(await scratch.list().toList(), isEmpty);
    },
  );

  for (final dispose in [false, true]) {
    test(
      '${dispose ? "dispose" : "cancel"} during illustration fetch discards late results',
      () async {
        final sink = _FileSink((_) async => throw StateError('Must not save'));
        final exporter = BookEpubExport(sink: sink);
        final waiting = Completer<void>();
        final image = Completer<Uint8List?>();
        final task = withCache(
          () => exporter.start(
            bookId: 'test',
            title: '书',
            directoryLoader: (_) async => chapters,
            chapterLoader: (_) async => ChapterContent(
              blocks: const [
                ChapterImage(
                  url: 'https://example.invalid/river.png',
                  alt: '河流',
                ),
              ],
            ).toCacheText(),
            imageLoader: (_, url) {
              waiting.complete();
              return image.future;
            },
          ),
        );
        try {
          await waiting.future.timeout(const Duration(seconds: 5));
          if (dispose) {
            exporter.dispose();
          } else {
            exporter.cancel();
            addTearDown(exporter.dispose);
          }
          await task.timeout(const Duration(seconds: 2));
        } finally {
          image.complete(png);
        }
        await Future<void>.delayed(Duration.zero);
        expect(sink.saves, 0);
        expect(await scratch.list().toList(), isEmpty);
      },
    );
  }

  for (final cancelled in [false, true]) {
    test(
      'a failed save (cancelled $cancelled) discards the completed file',
      () async {
        final sink = _FileSink((file) async {
          expect(await file.length(), greaterThan(0));
          throw ExportWriteException('保存失败', cancelled);
        });
        final exporter = BookEpubExport(sink: CapturingEpubSink(sink));
        addTearDown(exporter.dispose);
        await withCache(
          () => exporter.start(
            bookId: 'test',
            title: '书',
            directoryLoader: (_) async => chapters,
            chapterLoader: (_) async => '正文',
          ),
        );
        expect(sink.saves, 1);
        expect(exporter.value.cancelled, cancelled);
        expect(exporter.value.target, isNull);
        expect((exporter.sink as CapturingEpubSink).lastBytes, isNull);
        expect(await scratch.list().toList(), isEmpty);
      },
    );
  }

  test('no chapter passed validation so no file is published', () async {
    final sink = _FileSink((_) async => throw StateError('Must not save'));
    final exporter = BookEpubExport(sink: sink);
    addTearDown(exporter.dispose);
    await withCache(
      () => exporter.start(
        bookId: 'test',
        title: '书',
        directoryLoader: (_) async => chapters,
        chapterLoader: (_) async => ' ',
      ),
    );
    expect(exporter.value.failed, chapters.length);
    expect(exporter.value.target, isNull);
    expect(sink.saves, 0);
    expect(await scratch.list().toList(), isEmpty);
  });

  test(
    'an oversized image falls back to alt text and is not written',
    () async {
      final largeImage = Uint8List(16 * 1024 * 1024 + 1)..setAll(0, png);
      final result = File('${root.path}/alt.epub');
      final sink = _FileSink((file) async {
        await file.copy(result.path);
        return ExportTarget(path: result.path, isPublic: true);
      });
      final exporter = BookEpubExport(sink: sink);
      addTearDown(exporter.dispose);
      await withCache(
        () => exporter.start(
          bookId: 'test',
          title: '书',
          directoryLoader: (_) async => [chapters.first],
          chapterLoader: (_) async => ChapterContent(
            blocks: const [
              ChapterParagraph('正文'),
              ChapterImage(url: 'epub-resource:/big.png', alt: '大图说明'),
            ],
          ).toCacheText(),
          sourceResources: {'big.png': largeImage},
          coverBytes: largeImage,
        ),
      );
      expect(exporter.value.target?.path, result.path);
      final zip = ZipDecoder().decodeBytes(
        await result.readAsBytes(),
        verify: true,
      );
      expect(zip.where((e) => e.name.startsWith('EPUB/images/')), isEmpty);
      expect(
        utf8.decode(zip.findFile('EPUB/text/chapter_00001.xhtml')!.content),
        contains('<p>大图说明</p>'),
      );
      expect(await scratch.list().toList(), isEmpty);
    },
  );

  test('large file saves do not retain preview bytes', () async {
    final large = File('${scratch.path}/big.epub');
    final handle = await large.open(mode: FileMode.write);
    try {
      await handle.truncate(32 * 1024 * 1024 + 1);
    } finally {
      await handle.close();
    }
    final sink = _FileSink(
      (file) async => ExportTarget(path: file.path, isPublic: true),
    );
    final capture = CapturingEpubSink(sink);
    await (capture as FileEpubSink).saveEpubFile(
      fileName: 'big.epub',
      file: large,
    );
    expect(sink.saves, 1);
    expect(capture.lastBytes, isNull);
  });
}
