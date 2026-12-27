import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_source.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_style_store.dart';

import '../support/temp_dir.dart';

class _FakeCache implements ChapterCache {
  final Map<String, CachedBook> catalogs = {};
  final Map<String, String> texts = {};
  int catalogCalls = 0;
  int readCalls = 0;

  int get calls => catalogCalls + readCalls;

  @override
  int get chapterCapacity => 500;

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async {
    readCalls++;
    return texts['$bookId\u0000$chapterId'];
  }

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {
    texts['$bookId\u0000$chapterId'] = text;
  }

  @override
  Future<void> saveBook(CachedBook book) async {
    catalogs[book.id] = book;
  }

  @override
  Future<Set<String>> cachedChapterIds(String bookId) async => {
    for (final key in texts.keys)
      if (key.startsWith('$bookId\u0000')) key.split('\u0000').last,
  };

  @override
  Future<CachedBook?> savedCatalogue(String bookId) async {
    catalogCalls++;
    return catalogs[bookId];
  }

  @override
  Future<CachedBook?> cachedBook(String bookId) async {
    catalogCalls++;
    return catalogs[bookId];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late ImportedBookStore books;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('fqapp-ai-source-');
    books = ImportedBookStore(rootDirectoryProvider: () async => root);
    ReaderStyleStore.instance.resetForTesting(
      supportDirectoryProvider: () async => root,
      preferencesProvider: () async => SharedPreferences.getInstance(),
    );
  });

  tearDown(() async {
    await ReaderStyleStore.instance.drainWritesForTesting();
    ReaderStyleStore.instance.resetForTesting();
    await deleteTempDir(root);
  });

  Future<ImportedBook> importTxt() => books.importBytes(
    fileName: '本地反馈.txt',
    bytes: Uint8List.fromList(
      utf8.encode('第一章 开始\n本地正文第一段。\n\n第二章 继续\n本地正文第二段。'),
    ),
  );

  test('本地 TXT 目录与正文走私有存储，不触碰章节缓存', () async {
    final book = await importTxt();
    final cache = _FakeCache();
    final source = AiChapterSource(
      importedBooks: books,
      cache: cache,
      styles: ReaderStyleStore.instance,
    );

    final catalog = await source.catalogForBook(book.id);
    expect(catalog, isNotNull);
    expect(
      catalog!.chapters.map((chapter) => chapter.itemId).toList(),
      book.chapters.map((chapter) => chapter.itemId).toList(),
    );

    final chapter = book.chapters.first;
    final raw = await books.chapterText(book.id, chapter.itemId);
    expect(await source.chapterTextForBook(book.id, chapter.itemId), raw);
    final snapshot = await source.snapshotForChapter(
      bookId: book.id,
      chapterId: chapter.itemId,
      chapterTitle: chapter.title,
    );
    final expected = AiChapterSnapshotBuilder.fromContent(
      ChapterContent.fromPlainText(raw, illustrationsChecked: true),
      chapter.title,
    );
    expect(snapshot, isNotNull);
    expect(snapshot!.canonicalHash, expected.canonicalHash);
    expect(snapshot.requestText, contains('本地正文第一段'));
    expect(cache.calls, 0);
  });

  test('本地 EPUB 结构化缓存按 fromCacheText 解析并与阅读器哈希一致', () async {
    final book = await books.importBytes(
      fileName: 'structured_blocks.epub',
      bytes: File('test/fixtures/structured_blocks.epub').readAsBytesSync(),
    );
    final chapter = book.chapters.single;
    final stored = await books.chapterText(book.id, chapter.itemId);
    expect(ChapterContent.isStructuredCache(stored), isTrue);
    final cache = _FakeCache();
    final source = AiChapterSource(
      importedBooks: books,
      cache: cache,
      styles: ReaderStyleStore.instance,
    );

    final content = await source.chapterContentForBook(book.id, chapter.itemId);
    expect(content, isNotNull);
    expect(content!.blocks.whereType<ChapterTableBlock>(), isNotEmpty);
    expect(content.blocks.whereType<ChapterCodeBlock>(), isNotEmpty);

    final snapshot = await source.snapshotForChapter(
      bookId: book.id,
      chapterId: chapter.itemId,
      chapterTitle: chapter.title,
    );
    final expected = AiChapterSnapshotBuilder.fromContent(
      ChapterContent.fromCacheText(stored),
      chapter.title,
    );
    expect(snapshot, isNotNull);
    expect(snapshot!.canonicalHash, expected.canonicalHash);
    expect(cache.calls, 0);
  });

  test('阅读器手动段落编辑优先于本地章节文件', () async {
    final book = await importTxt();
    final chapter = book.chapters.first;
    final editedText = ChapterContent.fromPlainText(
      '${chapter.title}\n本机编辑后的正文。',
      illustrationsChecked: true,
    ).toCacheText();
    await ReaderStyleStore.instance.load();
    await ReaderStyleStore.instance.updateBook(book.id, {
      'chapterContentEdits': {chapter.itemId: editedText},
    });
    final source = AiChapterSource(
      importedBooks: books,
      cache: _FakeCache(),
      styles: ReaderStyleStore.instance,
    );

    final snapshot = await source.snapshotForChapter(
      bookId: book.id,
      chapterId: chapter.itemId,
      chapterTitle: chapter.title,
    );

    final expected = AiChapterSnapshotBuilder.fromContent(
      ChapterContent.fromCacheText(editedText),
      chapter.title,
    );
    expect(snapshot, isNotNull);
    expect(snapshot!.canonicalHash, expected.canonicalHash);
    expect(snapshot.requestText, contains('本机编辑后的正文'));
    expect(snapshot.requestText, isNot(contains('本地正文第一段')));
  });

  test('在线书保持缓存目录与正文读取，缺失返回 null', () async {
    final cache = _FakeCache();
    final chapters = [
      Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
      Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
    ];
    await cache.saveBook(
      CachedBook(id: 'online-1', title: '在线书', chapters: chapters),
    );
    await cache.write(
      bookId: 'online-1',
      chapterId: 'c1',
      title: '第一章',
      text: ChapterContent.fromPlainText('第一章\n在线正文。').toCacheText(),
    );
    final source = AiChapterSource(
      importedBooks: books,
      cache: cache,
      styles: ReaderStyleStore.instance,
    );

    expect((await source.catalogForBook('online-1'))!.chapters, hasLength(2));
    expect(await source.chapterTextForBook('online-1', 'c1'), contains('在线正文'));
    final snapshot = await source.snapshotForChapter(
      bookId: 'online-1',
      chapterId: 'c1',
      chapterTitle: '第一章',
    );
    expect(snapshot, isNotNull);
    expect(snapshot!.requestText, contains('在线正文'));
    expect(await source.chapterTextForBook('online-1', 'missing'), isNull);
    expect(await source.catalogForBook('local_1_ab'), isNull);
    expect(
      await source.chapterTextForBook('local_1_ab', 'local_1_ab:chapter:0'),
      isNull,
    );
  });
}
