import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/legado_book_service.dart';

import 'support/fakes.dart';

void main() {
  late MemoryChapterCache cache;
  setUp(() => cache = MemoryChapterCache());
  tearDown(WholeBookDownload.resetForTest);

  ChapterDownload start(
    String id,
    Future<String> Function(Chapter) load, {
    int count = 1,
    LegadoBookSource? source,
  }) => WholeBookDownload.start(
    cache: cache,
    book: CachedBook(
      id: id,
      title: id,
      chapters: [
        for (var i = 0; i < count; i++)
          Chapter(itemId: 'c$i', title: '第${i + 1}章', volumeName: ''),
      ],
    ),
    loader: load,
    startIndex: 0,
    count: count,
    sourceGate: source == null ? null : LegadoBookService.sessionGate(source),
  );

  Future<void> until(bool Function() ready) async {
    final wait = Stopwatch()..start();
    while (!ready() && wait.elapsed < const Duration(seconds: 3)) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(ready(), isTrue);
  }

  test('不同小说同时缓存，同书重复点击复用任务，暂停和继续不影响其他书', () async {
    final pending = Completer<String>();
    final second = Completer<String>();
    var attempts = 0;
    var started = false;
    final a = start('legado:a', (_) async {
      if (++attempts == 1) return pending.future;
      return '甲书新正文';
    });
    final b = start('shuqi:b', (_) {
      started = true;
      return second.future;
    });
    await until(() => attempts == 1 && started);
    expect(start('legado:a', (_) async => fail('不应重复请求')), same(a));
    WholeBookDownload.pause(a.book.id);
    expect(a.value.paused, isTrue);
    expect(b.value.running, isTrue);
    await WholeBookDownload.resume(a.book.id);
    await until(() => a.value.isCompleted);
    expect(b.value.running, isTrue);
    pending.complete('旧正文');
    second.complete('乙书正文');
    await until(() => b.value.isCompleted);
    expect(cache.content[a.book.id]!['c0'], contains('甲书新正文'));
    expect(cache.content[b.book.id]!['c0'], contains('乙书正文'));
  });

  test('补下载失败书和取消单书不会暂停另一任务', () async {
    var failOnce = true;
    final a = start('a', (_) async {
      if (failOnce) {
        failOnce = false;
        throw StateError('暂时不可用');
      }
      return '补下载正文';
    });
    await until(() => a.value.failed);
    final pending = Completer<String>();
    final b = start('b', (_) => pending.future);
    await WholeBookDownload.retry('a');
    await until(() => a.value.isCompleted);
    expect(b.value.running, isTrue);
    final cancelling = WholeBookDownload.cancel('b');
    pending.complete('已取消的正文');
    await cancelling;
    expect(WholeBookDownload.taskForBook('b'), isNull);
    expect(cache.content['b'], isNull);
    expect(cache.pinned['a'], {'c0'});
    expect(WholeBookDownload.taskForBook('a'), same(a));
  });

  test('跨书正文并发有上限，取消排队书不会在腾出名额后继续请求', () async {
    final block = Completer<void>();
    var requests = 0;
    Future<String> load(Chapter chapter) async {
      requests++;
      await block.future;
      return '已缓存内容';
    }

    final a = start('a', load, count: 3);
    final b = start('b', load, count: 3);
    await until(() => requests == 6);
    start('queued', load);
    await Future<void>.delayed(Duration.zero);
    expect(requests, 6);
    await WholeBookDownload.cancel('queued');
    block.complete();
    await until(() => a.value.isCompleted && b.value.isCompleted);
    expect(requests, 6);
  });

  testWidgets('下载超时后保留同源名额直至原请求结束，迟到结果不写入缓存', (tester) async {
    const source = LegadoBookSource(
      bookSourceUrl: 'https://slow.test',
      bookSourceName: '测试',
      ruleBookInfo: LegadoBookInfoRule(init: '@js:result'),
    );
    final pending = Completer<String>();
    final calls = <String>[];
    final first = start('a', (_) {
      calls.add('a');
      return pending.future;
    }, source: source);
    await tester.pump();
    expect(calls, ['a']);
    final second = start('b', (_) async {
      calls.add('b');
      return '乙正文';
    }, source: source);
    await tester.pump(const Duration(seconds: 31));
    expect(first.value.failed, isTrue);
    expect(first.value.errorReason, '请求超时');
    expect(calls, ['a']);
    pending.complete('过期正文');
    await tester.pump();
    expect(second.value.isCompleted, isTrue);
    expect(calls, ['a', 'b']);
    expect(cache.content['a'], isNull);
  });

  test('依赖详情变量的同源书串行取正文，其他来源仍能完成', () async {
    const source = LegadoBookSource(
      bookSourceUrl: 'https://stateful.test',
      bookSourceName: '依赖详情初始化',
      ruleBookInfo: LegadoBookInfoRule(init: '@js:result'),
    );
    final block = Completer<String>();
    final calls = <String>[];
    final a = start('a', (_) {
      calls.add('a');
      return block.future;
    }, source: source);
    await until(() => calls.isNotEmpty);
    final b = start('b', (_) async {
      calls.add('b');
      return '乙内容';
    }, source: source);
    final c = start('c', (_) async => '丙内容');
    await until(() => c.value.isCompleted);
    expect(calls, ['a']);
    block.complete('甲内容');
    await until(() => a.value.isCompleted && b.value.isCompleted);
    expect(calls, ['a', 'b']);
  });
}
