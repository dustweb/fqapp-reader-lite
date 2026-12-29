import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/book_export_service.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/export_directory_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('cached-export-');
    Hive.init(root.path);
  });
  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  final item = MediaItem(
    id: 'book-1',
    title: '测试书',
    cover: '',
    author: '',
    ep: '',
    badge: '',
    kind: 'book',
  );
  final first = Chapter(itemId: '1', title: '第一章', volumeName: '');
  final second = Chapter(itemId: '2', title: '第二章', volumeName: '');

  Future<ChapterCacheStore> cachedBook() async {
    final cache = ChapterCacheStore();
    await cache.saveBook(
      CachedBook(id: 'book-1', title: '测试书', chapters: [first]),
    );
    await cache.write(
      bookId: 'book-1',
      chapterId: '1',
      title: '第一章',
      text: ChapterContent(
        blocks: const [
          ChapterImage(url: 'https://images.test/cover'),
          ChapterParagraph('图注', isImageCaption: true),
          ChapterParagraph('\u200B \u200B \u200B'),
          ChapterParagraph('第一章'),
          ChapterParagraph('第一章'),
          ChapterParagraph('缓存正文'),
          ChapterParagraph('字面 <tag> &amp;'),
          ChapterParagraph('\u200B \u200B \u200B'),
        ],
      ).toCacheText(),
    );
    return cache;
  }

  test('导出复用图文缓存，只补取只有标题的章节并回写缓存', () async {
    final cache = await cachedBook();
    await cache.saveBook(
      CachedBook(id: 'book-1', title: '测试书', chapters: [first, second]),
    );
    await cache.write(
      bookId: 'book-1',
      chapterId: '2',
      title: '第二章',
      text: ChapterContent(
        blocks: const [
          ChapterParagraph('第二章'),
          ChapterParagraph('\u200B \u200B \u200B'),
        ],
      ).toCacheText(),
    );
    final sink = _RecordingSink();

    final client = _Client();
    final catalog = await BookExportSourceResolver.loadCatalog(
      item: item,
      cacheStore: cache,
      client: client,
      directoryLoader: () async => [first, second],
    );
    final runner = BookExportRunner(txtSinkFactory: (_) => sink);
    addTearDown(runner.dispose);
    final result = await runner.run(
      catalog: catalog,
      format: BookExportFormat.txt,
      range: const BookExportRange.all(),
      directory: ExportDirectorySelection.defaultDirectory,
    );
    expect(result.succeeded, isTrue, reason: result.message);
    expect(result.exportedCount, 2);
    expect(sink.calls.single.fileName, '测试书.txt');
    expect(
      sink.calls.single.text,
      '# 第一章\n图注\n第一章\n缓存正文\n字面 <tag> &amp;\n\n'
      '# 第二章\n正文2\n\n',
    );
    expect(client.requested, ['2']);
    expect(await cache.cachedChapterIds('book-1'), {'1', '2'});

    expect(await cache.read(bookId: 'book-1', chapterId: '2'), contains('正文2'));
  });

  test('纯插图章节仍可从缓存读取，不因缺少文本被重新请求', () async {
    final cache = await cachedBook();
    final imageOnly = ChapterContent(
      blocks: const [ChapterImage(url: 'https://images.test/page.png')],
    ).toCacheText();
    await cache.write(
      bookId: item.id,
      chapterId: first.itemId,
      title: first.title,
      text: imageOnly,
    );
    final client = _Client();
    final catalog = await BookExportSourceResolver.loadCatalog(
      item: item,
      cacheStore: cache,
      client: client,
      initialChapters: [first],
    );
    expect(await catalog.chapterLoader(first, BackendRequest()), imageOnly);
    expect(client.requested, isEmpty);
  });

  test('补章过程中取消导出不会写出文件', () async {
    final cache = await cachedBook();
    final gate = Completer<void>();
    final client = _Client(gate: gate);
    final catalog = await BookExportSourceResolver.loadCatalog(
      item: item,
      cacheStore: cache,
      client: client,
      directoryLoader: () async => [first, second],
    );
    final sink = _RecordingSink();
    final runner = BookExportRunner(txtSinkFactory: (_) => sink);
    addTearDown(runner.dispose);
    final operation = runner.run(
      catalog: catalog,
      format: BookExportFormat.txt,
      range: const BookExportRange.all(),
      directory: ExportDirectorySelection.defaultDirectory,
    );
    await client.started.future.timeout(const Duration(seconds: 5));
    runner.cancel();
    gate.complete();
    expect((await operation).cancelled, isTrue);
    expect(sink.calls, isEmpty);
  });
}

class _Client extends ApiClient {
  _Client({this.gate});
  final Completer<void>? gate;
  final started = Completer<void>();
  final requested = <String>[];

  @override
  Future<ChapterContent> chapterContent(
    String itemId, {
    String? chapterTitle,
    bool allowPlainTextFallback = true,
  }) async {
    requested.add(itemId);
    expect(allowPlainTextFallback, isFalse);
    expect(chapterTitle, '第二章');
    started.complete();
    await gate?.future;
    return ChapterContent(
      blocks: [const ChapterParagraph('第二章'), ChapterParagraph('正文$itemId')],
    );
  }
}

class _RecordingSink implements TxtSink {
  final List<({String fileName, String text})> calls = [];

  @override
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  }) async {
    calls.add((fileName: fileName, text: text));
    return ExportTarget(path: '/sdcard/Download/$fileName', isPublic: true);
  }
}
