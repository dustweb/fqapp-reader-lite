import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart' show MemoryChapterCache, MemoryReaderStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  SystemTtsBook book(
    ChapterCache cache, {
    String id = '12345',
    Future<String> Function(Chapter)? loader,
  }) => SystemTtsBook(
    bookId: id,
    title: '离线书',
    chapters: [
      Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
      Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
    ],
    startIndex: 0,
    initialContent: ChapterContent.fromPlainText('第一段。'),
    localOnly: true,
    cache: cache,
    textLoader: loader,
    historyStore: MemoryReaderStore(),
  );

  testWidgets('offline speech advances to a downloaded chapter', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const methods = MethodChannel('fqapp/system_tts');
    const events = MethodChannel('fqapp/system_tts_events');
    const player = MethodChannel('fqapp/native_player');
    final messenger = tester.binding.defaultBinaryMessenger;
    final spoken = <Map>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(player, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'initialize') return 4000;
      if (call.method == 'speak') spoken.add(call.arguments as Map);
      return null;
    });
    final cache = MemoryChapterCache();
    await cache.write(
      bookId: '12345',
      chapterId: 'c2',
      title: '第二章',
      text: '下载的正文。',
      pinned: true,
    );
    final misses = <String>[];
    final playback = SystemTtsPlayback(
      book(
        cache,
        loader: (chapter) async {
          misses.add(chapter.itemId);
          throw StateError('此章节未缓存，请联网后从原书源打开');
        },
      ),
      beforePlay: () async {},
      onStop: () {},
    );
    try {
      playback.start();
      await tester.pump();
      expect(spoken.map((s) => s['text']), ['第一章\n', '第一段。']);
      for (final cue in spoken.toList()) {
        await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'type': 'done',
            'id': cue['id'],
          }),
          (_) {},
        );
        await tester.pump();
      }
      expect(misses, isEmpty);
      expect(playback.error, isNull);
      expect(playback.wantPlay, isTrue);
      expect(playback.chapter.itemId, 'c2');
      expect(spoken.skip(2).map((s) => s['text']), ['第二章\n', '下载的正文。']);
    } finally {
      await playback.close();
      await tester.pump();
      for (final channel in [methods, events, player]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    }
  });

  test(
    'offline speech reads the pinned body after reopening the disk cache',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'fqapp-tts-cache-',
      );
      Hive.init(directory.path);
      try {
        await ChapterCacheStore().write(
          bookId: '12345',
          chapterId: 'c2',
          title: '第二章',
          text: '重启后仍可朗读。',
          pinned: true,
        );
        await Hive.close();
        final reopened = book(
          ChapterCacheStore(),
          loader: (_) async => fail(
            'the downloaded chapter must not hit the missing chapter loader',
          ),
        );
        expect((await reopened.load(1)).toCacheText(), contains('重启后仍可朗读。'));
      } finally {
        await Hive.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test('offline misses retain the local error without API fallback', () async {
    final cache = MemoryChapterCache();
    final missing = StateError('未下载');
    final offline = book(cache, loader: (_) async => throw missing);
    await expectLater(offline.load(1), throwsA(same(missing)));
    await expectLater(
      book(cache).load(1),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', '本地书籍正文不可用'),
      ),
    );
  });

  test('imported files take precedence over an injected cache', () async {
    const id = 'local_42_abcd';
    final cache = MemoryChapterCache();
    await cache.write(bookId: id, chapterId: 'c2', title: '第二章', text: '旧缓存。');
    final imported = book(
      cache,
      id: id,
      loader: (c) async => '本地文件 ${c.itemId}。',
    );
    expect((await imported.load(1)).toCacheText(), contains('本地文件 c2。'));
  });
}
