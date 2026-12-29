import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/legado_cache_foreground.dart';

import 'support/fakes.dart' show MemoryChapterCache;

class _Batch {
  static const channel = MethodChannel('fqapp/legado_cache');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final foreground = LegadoCacheForeground.instance;
  final cache = MemoryChapterCache();
  final pending = Completer<String>();
  final updates = <Map<Object?, Object?>>[];
  int stops = 0;
  int permissionRequests = 0;
  bool granted = true;

  String get session => updates.last['session'] as String;

  void install() {
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'requestNotifications':
          permissionRequests++;
          return granted;
        case 'update':
          updates.add(call.arguments as Map<Object?, Object?>);
        case 'stop':
          stops++;
        default:
          fail('未预期的缓存服务调用 ${call.method}');
      }
      return null;
    });
    foreground.install();
  }

  Future<void> action(String action, {String? from}) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('action', {'session': from ?? session, 'action': action}),
      ),
      null,
    );
  }

  CachedBook book(String id, int count) => CachedBook(
    id: id,
    title: '书名 $id',
    chapters: [
      for (var i = 1; i <= count; i++)
        Chapter(itemId: '$i', title: '第$i章', volumeName: ''),
    ],
  );

  // Hold the last chapter until the test releases the simulated network.
  ChapterDownload start(String id, {int count = 1}) {
    return WholeBookDownload.start(
      cache: cache,
      book: book(id, count),
      startIndex: 0,
      count: count,
      loader: (chapter) =>
          chapter.itemId == '$count' ? pending.future : Future.value('已下载的正文'),
    );
  }

  Future<void> close(WidgetTester tester) async {
    WholeBookDownload.resetForTest();
    if (!pending.isCompleted) pending.complete('迟到的正文');
    await tester.pump();
    messenger.setMockMethodCallHandler(channel, null);
  }
}

void main() {
  void check(
    String name,
    Future<void> Function(WidgetTester tester, _Batch batch) run,
  ) {
    testWidgets(name, (tester) async {
      final batch = _Batch()..install();
      try {
        await run(tester, batch);
      } finally {
        await batch.close(tester);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  check('通知汇总书源任务，暂停、继续和取消不影响书旗', (tester, batch) async {
    final other = batch.start('shuqi:normal');
    await tester.pump();
    expect(batch.updates, isEmpty);
    final first = batch.start('legado:a', count: 2);
    expect(batch.updates.single['title'], first.book.title);
    final second = batch.start('legado:b', count: 3);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(batch.session, isNotEmpty);
    expect(batch.updates.last, {
      'session': batch.session,
      'title': '',
      'running': 2,
      'paused': 0,
      'completed': 3,
      'total': 5,
    });
    expect(batch.permissionRequests, 0);
    await batch.action('pause');
    expect(first.value.paused && second.value.paused, isTrue);
    expect(batch.updates.last['paused'], 2);
    expect(batch.updates.last['running'], 0);
    expect(other.value.running, isTrue);
    await batch.action('resume');
    expect(first.value.running && second.value.running, isTrue);
    expect(batch.updates.last['running'], 2);
    await batch.action('cancel');
    expect(WholeBookDownload.tasks, [other]);
    expect(other.value.running, isTrue);
    expect(batch.stops, 1);
    expect(batch.cache.pinned[first.book.id], {'1'});
    expect(batch.cache.pinned[second.book.id], {'1', '2'});
  });

  check('同一本书的新任务忽略旧通知，暂停前的取消按钮也会失效', (tester, batch) async {
    final first = batch.start('legado:one');
    final original = batch.session;
    await batch.action('pause');
    expect(batch.session, isNot(original));
    await batch.action('cancel', from: original);
    expect(first.value.paused, isTrue);
    final paused = batch.session;
    await batch.action('cancel');
    final next = batch.start(first.book.id);
    expect(next, isNot(same(first)));
    expect(batch.session, isNot(paused));
    await batch.action('pause', from: original);
    await batch.action('cancel', from: paused);
    expect(WholeBookDownload.taskForBook(first.book.id), same(next));
    expect(next.value.running, isTrue);
  });

  check('服务超时暂停任务，迟到的更新和旧通知都不能自行重启', (tester, batch) async {
    final task = batch.start('legado:timeout', count: 2);
    await tester.pump();
    expect(task.value.completed, 1);
    final previous = batch.session;
    final sent = batch.updates.length;
    await batch.action('timeout');
    expect(task.value.paused, isTrue);
    await batch.action('resume', from: previous);
    batch.start('shuqi:other');
    await tester.pump(const Duration(seconds: 1));
    expect(batch.updates, hasLength(sent));
    expect(task.value.paused, isTrue);
    await WholeBookDownload.resume(task.book.id);
    expect(batch.session, isNot(previous));
    expect(task.value.running, isTrue);
    batch.pending.complete('恢复后的正文');
    await tester.pump();
    expect(task.value.isCompleted, isTrue);
    expect(batch.cache.pinned[task.book.id], {'1', '2'});
    expect(batch.stops, 1);
  });

  check('冷启动恢复的暂停任务在用户继续前不请求正文或启动服务', (tester, batch) async {
    final book = batch.book('legado:restored', 1);
    var requests = 0;
    final task = WholeBookDownload.restorePaused(
      cache: batch.cache,
      book: book,
      targets: book.chapters,
      cachedCount: 0,
      loader: (chapter) {
        requests++;
        return batch.pending.future;
      },
      canSkipFetchError: (_) => false,
    )!;
    await tester.pump(const Duration(seconds: 1));
    expect(task.value.paused, isTrue);
    expect(requests, 0);
    expect(batch.updates, isEmpty);
    expect(batch.permissionRequests, 0);
    await WholeBookDownload.resume(book.id);
    await tester.pump();
    expect(requests, 1);
    expect(batch.updates.single['running'], 1);
    expect(batch.updates.single['title'], book.title);
  });

  check('拒绝通知只引导到下载管理，缓存仍能完成', (tester, batch) async {
    batch.granted = false;
    await batch.foreground.requestNotifications();
    expect(batch.permissionRequests, 1);
    final task = batch.start('legado:denied');
    expect(batch.foreground.notice.value, contains('下载管理'));
    expect(batch.updates.single['running'], 1);
    batch.pending.complete('离线正文');
    await tester.pump();
    expect(task.value.isCompleted, isTrue);
    expect(batch.cache.pinned[task.book.id], {'1'});
    expect(batch.stops, 1);
    batch.granted = true;
    await batch.foreground.requestNotifications();
    expect(batch.foreground.notice.value, isNull);
  });
}
