import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_catalogue.dart';

const _book = LegadoBookItem(
  sourceUrl: 'https://old.example.test',
  sourceName: '旧版',
  bookUrl: 'https://old.example.test/book',
  name: '松风',
);
const _toc = [
  LegadoChapterItem(index: 0, title: '上卷', url: '', isVolume: true),
  LegadoChapterItem(index: 1, title: '第一章', url: '/1'),
  LegadoChapterItem(index: 2, title: '第二章', url: '/2'),
];
const _another = 'legado:another:edition';
const _image = 'https://old.example.test/cover.jpg';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final id = _book.scopedBookId;
  final first = _toc[1].chapterId;
  final second = _toc[2].chapterId;
  final saved = LegadoReaderCatalogue(_toc).cachedBook(_book);
  final initial = LegadoReaderCatalogue(
    _toc.take(2).toList(),
  ).cachedBook(_book);
  late Directory root;
  late ChapterCacheStore cache;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('legado-cache-consistency-');
    Hive.init(root.path);
    cache = ChapterCacheStore.instance;
  });
  tearDown(() async {
    await cache.closeForTesting();
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> seed() async {
    await cache.saveBook(initial);
    await cache.write(
      bookId: id,
      chapterId: first,
      title: '第一章',
      text: '旧版正文',
      pinned: true,
    );
  }

  Future<bool> clear(ChapterCacheWriteToken token, {bool current = true}) =>
      cache.clearEditionIfUnchanged(
        token: token,
        expectedCount: 1,
        isCurrent: () => current,
      );

  test('清除前同一章节被替换，章数与字节数都不变也不能删除新正文', () async {
    await seed();
    final review = cache.writeToken(id);
    final write = cache.writeIfCurrent(
      token: review,
      bookId: id,
      chapterId: first,
      title: '第一章',
      text: '新版正文',
    );
    // Queue confirmation before the replacement reaches disk.
    final remove = clear(review);
    expect(await write, isTrue);
    expect(await remove, isFalse);
    expect(await cache.read(bookId: id, chapterId: first), '新版正文');
    expect(await cache.saveBookIfCurrent(saved, token: review), isTrue);
    expect(await cache.cachedChapterIds(id), {first});
  });

  test('目录或等长离线插图发生变化时保留新内容，来源状态变动也取消清理', () async {
    await seed();
    final before = cache.writeToken(id);
    await cache.saveBook(saved);
    expect(await clear(before), isFalse);
    expect(await clear(cache.writeToken(id), current: false), isFalse);
    expect((await cache.cachedBook(id))!.chapters, hasLength(2));
    Future<bool> picture(int n) => cache.saveOfflineIllustration(
      id,
      first,
      _image,
      Uint8List.fromList([n]),
    );
    expect(await picture(1), isTrue);
    final review = cache.writeToken(id);
    expect(await picture(2), isTrue);
    expect(await clear(review), isFalse);
    expect(await cache.offlineIllustration(id, first, _image), [2]);
    expect(await clear(cache.writeToken(id)), isTrue);
    expect(await cache.offlineIllustration(id, first, _image), isNull);
  });

  test('只读与其他版本更新不影响清除，迟到的目录、正文和试读不能复活旧版本', () async {
    await seed();
    final token = cache.writeToken(id);
    await cache.write(
      bookId: _another,
      chapterId: first,
      title: '第一章',
      text: '其他书源',
    );
    expect(await cache.read(bookId: id, chapterId: first), '旧版正文');
    final remove = clear(token);
    final lateWrite = cache.writeIfCurrent(
      token: token,
      bookId: id,
      chapterId: second,
      title: '第二章',
      text: '迟到正文',
    );
    expect(await remove, isTrue);
    expect(await lateWrite, isFalse);
    expect(await cache.saveBookIfCurrent(saved, token: token), isFalse);
    expect(
      await LegadoReaderCatalogue.cacheVerifiedChapter(
        _book,
        _toc,
        2,
        '迟到试读',
        token,
      ),
      isFalse,
    );
    await cache.closeForTesting();
    expect(await cache.savedCatalogue(id), isNull);
    expect(await cache.read(bookId: id, chapterId: second), isNull);
    expect(await cache.read(bookId: _another, chapterId: first), '其他书源');
  });

  test('试读期间更新的同一版本不会被旧试读覆盖，重新试读后冷启可读', () async {
    await seed();
    final stale = cache.writeToken(id);
    await cache.write(
      bookId: id,
      chapterId: first,
      title: '第一章',
      text: '已重新下载',
      pinned: true,
    );
    expect(
      await LegadoReaderCatalogue.cacheVerifiedChapter(
        _book,
        _toc,
        1,
        '旧试读',
        stale,
      ),
      isFalse,
    );
    expect(await cache.read(bookId: id, chapterId: first), '已重新下载');
    expect((await cache.savedCatalogue(id))!.chapters, hasLength(1));
    expect(
      await LegadoReaderCatalogue.cacheVerifiedChapter(
        _book,
        _toc,
        2,
        '新试读',
        cache.writeToken(id),
      ),
      isTrue,
    );
    await cache.closeForTesting();
    expect((await cache.cachedBook(id))!.chapters.map((c) => c.itemId), [
      first,
      second,
    ]);
    expect(await cache.cachedChapterIds(id), {first, second});
    final raw = await cache.read(bookId: id, chapterId: second);
    expect(ChapterContent.fromCacheText(raw!).legacyText, '新试读');
    expect(await cache.read(bookId: id, chapterId: first), '已重新下载');
  });

  test('正文写入超限失败时原目录和原正文不变', () async {
    cache = ChapterCacheStore(maxBytes: 16);
    await seed();
    await expectLater(
      cache.savePreviewIfCurrent(
        token: cache.writeToken(id),
        book: saved,
        chapterId: second,
        text: '12345678901234567',
      ),
      throwsStateError,
    );
    await cache.closeForTesting();
    expect((await cache.savedCatalogue(id))!.chapters.single.itemId, first);
    expect(await cache.cachedChapterIds(id), {first});
    expect(await cache.read(bookId: id, chapterId: first), '旧版正文');
  });

  test('自动容量为零时不能报告试读写入成功或留下试读目录', () async {
    cache = ChapterCacheStore(maxEntries: 0);
    expect(
      await cache.savePreviewIfCurrent(
        token: cache.writeToken(id),
        book: saved,
        chapterId: second,
        text: '无法持久化',
      ),
      isFalse,
    );
    expect(await cache.savedCatalogue(id), isNull);
    expect(await cache.cachedChapterIds(id), isEmpty);
  });
}
