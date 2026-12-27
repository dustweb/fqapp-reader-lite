import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/shuqi_reader_source.dart';

import 'support/fakes.dart' show MemoryChapterCache;

/// 不触磁盘的 [ChapterCache]：读永远 miss，写只记账。
class _FakeChapterCache implements ChapterCache {
  final reads = <String>[];
  final writes =
      <
        ({
          String bookId,
          String chapterId,
          String title,
          String text,
          bool pinned,
        })
      >[];
  int saveBookCalls = 0;

  @override
  int get chapterCapacity => 500;

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async {
    reads.add(chapterId);
    return null;
  }

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {
    writes.add((
      bookId: bookId,
      chapterId: chapterId,
      title: title,
      text: text,
      pinned: pinned,
    ));
  }

  @override
  Future<void> saveBook(CachedBook book) async {
    saveBookCalls++;
  }

  @override
  Future<Set<String>> cachedChapterIds(String bookId) async => {};

  @override
  Future<CachedBook?> cachedBook(String bookId) async => null;

  @override
  Future<CachedBook?> savedCatalogue(String bookId) async => null;
}

CachedBook _book(int chapterCount) => CachedBook(
  id: 'book-1',
  title: '书',
  chapters: [
    for (var i = 1; i <= chapterCount; i++)
      Chapter(itemId: 'c$i', title: '第$i章', volumeName: ''),
  ],
);

void main() {
  test('空白或只有章名时继续下载后面的正文，不写入空章或虚报完成', () async {
    final cache = _FakeChapterCache();
    final published = <String>[];
    final download = ChapterDownload(
      cache: cache,
      book: _book(5),
      loader: (chapter) async => switch (chapter.itemId) {
        'c2' => '  \n',
        'c4' => chapter.title,
        _ => '正文',
      },
      onContentAvailable: (chapter, _) => published.add(chapter.itemId),
    );
    addTearDown(download.dispose);
    await download.start(startIndex: 0, count: 5, pin: true);
    expect(cache.writes.map((w) => w.chapterId), ['c1', 'c3', 'c5']);
    expect(published, ['c1', 'c3', 'c5']);
    expect(download.value.completed, 3);
    expect(download.value.total, 5);
    expect(download.value.isCompleted, isFalse);
    expect(download.value.failed, isFalse);
    expect(download.value.message, contains('2 章正文为空'));
  });

  test('跳过空章后暂停，再遇超时从故障章续传，补下载也可重试', () async {
    final cache = _FakeChapterCache();
    final requests = <String>[];
    final timeouts = {'c4'};
    var empty = true;
    final download = ChapterDownload(
      cache: cache,
      book: _book(5),
      loader: (chapter) async {
        requests.add(chapter.itemId);
        if (chapter.itemId == 'c2' && empty) {
          throw const EmptyChapterException();
        }
        if (timeouts.contains(chapter.itemId)) {
          throw TimeoutException('timeout');
        }
        return '正文';
      },
    );
    addTearDown(download.dispose);
    var paused = false;
    download.addListener(() {
      if (!paused && download.value.missingTextChapters.isNotEmpty) {
        paused = true;
        download.pause();
      }
    });
    await download.start(startIndex: 0, count: 5, pin: true);
    expect(download.value.paused, isTrue);
    expect(download.value.completed, 1);
    requests.clear();
    await download.resume();
    expect(requests.first, 'c3');
    expect(download.value.errorReason, '请求超时');
    expect(download.value.missingTextChapters.single.itemId, 'c2');
    expect(cache.writes.map((w) => w.chapterId), ['c1', 'c3']);

    timeouts.remove('c4');
    requests.clear();
    await download.retry();
    expect(requests, ['c4', 'c5']);
    expect(download.value.completed, 4);
    expect(download.value.incomplete, isTrue);
    empty = false;
    timeouts.add('c2');
    requests.clear();
    await download.retry();
    expect(download.value.failed, isTrue);
    expect(download.value.missingTextChapters.single.itemId, 'c2');
    timeouts.clear();
    await download.retry();
    expect(requests, ['c2', 'c2']);
    expect(download.value.isCompleted, isTrue);
    expect(download.value.completed, 5);
    expect(download.value.total, 5);
    expect(download.value.missingTextChapters, isEmpty);
    expect(cache.writes.every((w) => w.pinned), isTrue);
  });

  test('书旗只跳过成功返回的空字符串，缺少正文字段仍中断', () async {
    final cache = _FakeChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: _book(4),
      loader: (c) => loadShuqiChapter(
        '1',
        c,
        loader: (_, id) async => {
          'code': 0,
          'data': {if (id != 'c3') 'content': id == 'c1' ? ' ' : '正文'},
        },
      ),
    );
    addTearDown(download.dispose);
    await download.start(startIndex: 0, count: 4);
    expect(download.value.failed, isTrue);
    expect(download.value.missingTextChapters.single.itemId, 'c1');
    expect(cache.writes.single.chapterId, 'c2');
    expect(download.value.errorReason, contains('第3章'));
  });

  test('预取失败时复用阅读器刚补齐的首个缺章，整批按顺序继续并固定缓存', () async {
    final book = _book(218);
    final cache = MemoryChapterCache();
    String body(String id) => ChapterContent.fromPlainText(
      '正文$id',
      illustrationsChecked: true,
    ).toCacheText();
    for (final chapter in book.chapters.take(2)) {
      await cache.write(
        bookId: book.id,
        chapterId: chapter.itemId,
        title: chapter.title,
        text: body(chapter.itemId),
      );
    }
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: (chapter) async {
        if (chapter.itemId == 'c3') {
          // 阅读器自己的请求先完成；下载器的请求稍后超时。
          await cache.write(
            bookId: book.id,
            chapterId: chapter.itemId,
            title: chapter.title,
            text: body('阅读器'),
          );
          throw TimeoutException('download');
        }
        return body(chapter.itemId);
      },
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 2, count: 216, pin: true);

    expect(download.value.completed, 216, reason: download.value.message);
    expect(download.value.isCompleted, isTrue);
    expect(cache.content[book.id], hasLength(218));
    expect(cache.content[book.id]!['c3'], body('阅读器'));
    expect(
      cache.pinned[book.id],
      orderedEquals(book.chapters.skip(2).map((c) => c.itemId)),
    );
  });

  test('预取失败时只有章名的缓存不能冒充有效正文', () async {
    final book = _book(2);
    final cache = MemoryChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: (chapter) async {
        await cache.write(
          bookId: book.id,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: ChapterContent.fromPlainText(
            chapter.title,
            illustrationsChecked: true,
          ).toCacheText(),
        );
        throw TimeoutException('download');
      },
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 0, count: 2, pin: true);

    expect(download.value.completed, 0);
    expect(download.value.errorReason, '请求超时');
    expect(cache.pinned, isEmpty);
  });

  test('双启：三章窗口并发预取，按序写盘且再次 start 被忽略', () async {
    final gates = <String, Completer<void>>{
      'c1': Completer<void>(),
      'c2': Completer<void>(),
      'c3': Completer<void>(),
    };
    final entered = <String, Completer<void>>{
      'c1': Completer<void>(),
      'c2': Completer<void>(),
      'c3': Completer<void>(),
    };
    final settled = <String, Completer<void>>{
      'c1': Completer<void>(),
      'c2': Completer<void>(),
      'c3': Completer<void>(),
    };
    final loaderCalls = <String>[];
    var activeLoaders = 0;
    var maxActiveLoaders = 0;
    final cache = _FakeChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: _book(6),
      loader: (chapter) async {
        final id = chapter.itemId;
        loaderCalls.add(id);
        activeLoaders++;
        if (activeLoaders > maxActiveLoaders) {
          maxActiveLoaders = activeLoaders;
        }
        entered[id]?.complete();
        try {
          await gates[id]?.future;
          return '正文$id内容……';
        } finally {
          settled[id]?.complete();
          activeLoaders--;
        }
      },
    );
    addTearDown(download.dispose);

    final first = download.start(startIndex: 0, count: 6);
    await Future.wait(entered.values.map((completer) => completer.future));
    expect(loaderCalls, ['c1', 'c2', 'c3']);
    expect(maxActiveLoaders, 3);
    expect(download.value.running, isTrue);

    // 第二次 start 在运行中：立即返回，不填充第四个 loader，不重置进度。
    final callsBeforeSecondStart = List<String>.of(loaderCalls);
    await download.start(startIndex: 0, count: 6);
    expect(loaderCalls, callsBeforeSecondStart);

    // 后两章先返回，仍必须等 c1；未提交前不能写盘或推进计数。
    gates['c2']!.complete();
    gates['c3']!.complete();
    await Future.wait([settled['c2']!.future, settled['c3']!.future]);
    expect(cache.writes, isEmpty);
    expect(download.value.completed, 0);

    gates['c1']!.complete();
    await first;
    expect(loaderCalls, ['c1', 'c2', 'c3', 'c4', 'c5', 'c6']);
    expect(maxActiveLoaders, 3);
    expect(
      [for (final write in cache.writes) write.chapterId],
      ['c1', 'c2', 'c3', 'c4', 'c5', 'c6'],
    );
    expect(download.value.running, isFalse);
    expect(download.value.completed, 6);
    expect(download.value.total, 6);
    expect(download.value.message, isNotNull);
  });

  test('下载失败保留真实原因并写入日志，不再统一提示检查网络', () async {
    AppLog.instance.clear();
    addTearDown(AppLog.instance.clear);
    final cache = _FakeChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: _book(3),
      loader: (chapter) async =>
          throw const ApiException('正文为空', statusCode: 503),
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 0, count: 3);

    final message = download.value.message!;
    expect(download.value.failed, isTrue);
    expect(download.value.missingTextChapters, isEmpty);
    expect(message, contains('已保存 0/3 章'));
    expect(message, contains('正文为空'));
    expect(message, isNot(contains('检查网络')));
    expect(cache.writes, isEmpty);

    final log = AppLog.instance.entries.lastWhere(
      (entry) => entry.tag == 'chapter-download',
    );
    expect(log.message, contains('type=ApiException'));
    expect(log.message, contains('chapter=c1'));
    expect(log.message, contains('reason=正文为空'));
  });

  test('取消：未消费预取错误被吸收，门开后不补任务也不落盘', () async {
    final gate = Completer<void>();
    final entered = <String, Completer<void>>{
      'c1': Completer<void>(),
      'c2': Completer<void>(),
      'c3': Completer<void>(),
    };
    final loaderCalls = <String>[];
    final cache = _FakeChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: _book(6),
      loader: (chapter) async {
        final id = chapter.itemId;
        loaderCalls.add(id);
        entered[id]?.complete();
        if (id == 'c1') await gate.future;
        if (id == 'c3') throw StateError('后章预取失败不会被消费');
        return '正文$id内容……';
      },
    );
    addTearDown(download.dispose);

    final first = download.start(startIndex: 0, count: 6);
    await Future.wait(entered.values.map((completer) => completer.future));
    expect(loaderCalls, ['c1', 'c2', 'c3']);
    expect(download.value.running, isTrue);

    download.cancel();
    expect(download.value.running, isFalse);
    expect(download.value.completed, 0);
    expect(download.value.message, contains('已停止'));

    // 在途的 loader 回包后，批次必须认出 job 已死：不写盘、不改计数、
    // 不覆盖取消的终态。
    gate.complete();
    await first;
    expect(cache.writes, isEmpty);
    expect(loaderCalls, ['c1', 'c2', 'c3']);
    expect(download.value.completed, 0);
    expect(download.value.running, isFalse);
    expect(download.value.message, contains('已停止'));
  });
}
