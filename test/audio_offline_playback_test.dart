import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/services/offline_transcript.dart';
import 'package:fqapp/services/listening_options.dart';
import 'package:fqapp/services/listening_session.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_preferences.dart';

import 'support/fakes.dart';

/// 只提供「已下载章节」查询能力的内存记录箱：离线优先这条链路不需要真实
/// Hive 箱参与。
class _MemoryAudioStore implements AudioDownloadStore {
  _MemoryAudioStore(this.dir);

  final Directory dir;
  final Map<String, CachedAudioChapter> chapters = {};

  @override
  bool isReady = true;

  @override
  final ValueNotifier<int> changes = ValueNotifier(0);

  @override
  Future<void> warmUp() async {}

  @override
  Future<Directory> directory() async => dir;

  @override
  Future<void> ensureBook(CachedAudioBook book) async {}

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) async {
    chapters['${chapter.itemId}|${chapter.toneId}'] = chapter;
  }

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) async =>
      chapters.containsKey('$itemId|$toneId');

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async => chapters['$itemId|$toneId'];

  @override
  Future<Set<String>> downloadedIds(
    String bookId, {
    required String toneId,
  }) async => {
    for (final entry in chapters.values)
      if (entry.bookId == bookId && entry.toneId == toneId) entry.itemId,
  };

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) async {
    chapters.remove('$itemId|$toneId');
  }

  @override
  Future<void> removeBook(String bookId, {required String toneId}) async {
    chapters.removeWhere(
      (_, value) => value.bookId == bookId && value.toneId == toneId,
    );
  }

  @override
  Future<int> totalBytes() async => 0;
}

class _StreamingPlayer extends FakeNativePlayer {
  @override
  int? get transcriptPlayerId => 73;
}

void main() {
  test('离线字幕识别仅在打包了 Vosk 的 Android 架构上可用', () {
    expect(OfflineTranscript.isSupported(abi: Abi.androidArm), isFalse);
    expect(OfflineTranscript.isSupported(abi: Abi.androidArm64), isTrue);
  });

  late Directory temp;
  late _MemoryAudioStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    temp = await Directory.systemTemp.createTemp('fqapp-audio-offline-');
    store = _MemoryAudioStore(temp);
  });

  tearDown(() async {
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  CachedAudioChapter downloaded({
    String itemId = '1',
    String toneId = 'toneA',
    String keyHex = '00112233445566778899aabbccddeeff',
    bool withFile = true,
  }) {
    final file = File('${temp.path}${Platform.pathSeparator}$itemId.m4a');
    if (withFile) file.writeAsBytesSync(List<int>.filled(32, 9));
    return CachedAudioChapter(
      bookId: 'book',
      itemId: itemId,
      toneId: toneId,
      title: '第$itemId章',
      index: 0,
      keyHex: keyHex,
      bytes: 32,
      filePath: file.path,
      cachedAt: 1700000000000,
      durationMs: 90000,
    );
  }

  Widget app({
    required FakeNativePlayer player,
    required List<String> loads,
    SubtitleLoader? subtitleLoader,
  }) => MaterialApp(
    home: AudioPage(
      bookId: 'book',
      title: '测试听书',
      chapters: [
        Chapter(itemId: '1', title: '第1章', volumeName: ''),
        Chapter(itemId: '2', title: '第2章', volumeName: ''),
      ],
      initialToneId: 'toneA',
      historyStore: MemoryReaderStore(),
      downloadStore: store,
      subtitleLoader: subtitleLoader,
      voicesLoader: () async => const [],
      extrasLoader: (bookId) async => const AudioExtras(),
      sourceLoader: (itemId, {toneId}) async {
        loads.add('$itemId:$toneId');
        return AudioSource(
          itemId: itemId,
          url: 'https://cdn.invalid/$itemId.m4a',
          toneId: toneId ?? 'toneA',
          keyHex: player is _StreamingPlayer
              ? ''
              : 'ffeeddccbbaa99887766554433221100',
        );
      },
      playerFactory: () => player,
    ),
  );

  Future<void> waitForPlayback(
    WidgetTester tester,
    FakeNativePlayer player,
  ) async {
    // File.stat runs on the I/O service. Let the real event loop deliver it.
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (player.calls.any((call) => call.startsWith('create:'))) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    fail('Audio player did not receive a source');
  }

  // Verifying the cached file is real I/O even inside a fake-clock test.
  Future<void> waitForFileCheck(
    WidgetTester tester,
    bool Function() ready,
  ) async {
    for (var i = 0; i < 80 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(ready(), isTrue);
    await tester.pumpAndSettle();
  }

  const channel = MethodChannel('fqapp/offline_transcript');
  const words =
      '[[90,"第一张"],[1560,"今天"],[2040,"的"],[2160,"天气"],[2670,"很好"],[4020,"我们"],[4500,"一起去"],[5160,"公园"],[5580,"散步"]]';

  test('按本地模型的逐词时间戳分行并丢弃逆序和无效片段', () {
    final track = RecognizedTranscript.parse(words);
    expect(track.cues.map((c) => c.startMs), [90, 1560, 4020]);
    expect(track.cueAt(const Duration(seconds: 70)), isNull);
    expect(track.endMsAt(2), 7080);
    expect(track.cueAt(const Duration(seconds: 3))?.text, '今天的天气很好');
    expect(
      RecognizedTranscript.parse(
        '[[200,"甲"],[110,"乙"],[-1,"错误"],[300,"丙"]]',
      ).cues.single.text,
      '甲丙',
    );
  });

  test('取消后丢弃迟到的识别结果，不向识别器传递加密音频', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    final response = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'recognize') return response.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final task = OfflineTranscript();
    expect((await task.read(downloaded(), cached: false)).isEmpty, isTrue);
    expect(calls, isEmpty);
    final pending = task.read(downloaded(keyHex: ''), cached: false);
    task.cancel();
    response.complete(words);
    expect((await pending).isEmpty, isTrue);
    expect(calls, ['recognize', 'cancel']);
  });

  for (final mode in ['pause', 'disable', 'manual']) {
    testWidgets('pending recognition respects automatic cancellation $mode', (
      tester,
    ) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final pending = Completer<String>();
      final calls = <String>[];
      final task = OfflineTranscript();
      await task.setAutomatic(true);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'installed') return true;
        if (call.method == 'recognize') return pending.future;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final chapter = downloaded(keyHex: '');
      if (mode != 'pause') {
        final result = task.read(
          chapter,
          cached: false,
          automatic: mode != 'manual',
        );
        await task.setAutomatic(false);
        pending.complete(words);
        expect((await result).isEmpty, mode == 'disable');
        expect(calls.contains('cancel'), mode == 'disable');
        return;
      }
      final player = FakeNativePlayer();
      store.chapters['1|toneA'] = chapter;
      await tester.pumpWidget(
        app(
          player: player,
          loads: [],
          subtitleLoader: (_, _) async => SubtitleTrack.empty,
        ),
      );
      await waitForPlayback(tester, player);
      await waitForFileCheck(tester, () => calls.contains('recognize'));
      expect(calls, contains('recognize'));
      await tester.tap(find.byTooltip('暂停'));
      await tester.pumpAndSettle();
      expect(calls, contains('cancel'));
      pending.complete(words);
      await tester.pumpAndSettle();
      expect(ListeningSession.instance.subtitles?.isNotEmpty, isNot(true));
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('边听边识别只订阅当前播放器，暂停丢弃过期结果，继续播放后恢复', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final requests = <MethodCall>[];
    final pending = <Completer<String>>[];
    await OfflineTranscript().setAutomatic(true);
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests.add(call);
      if (call.method == 'installed') return true;
      if (call.method == 'listen') {
        final response = Completer<String>();
        pending.add(response);
        return response.future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final player = _StreamingPlayer();
    await tester.pumpWidget(
      app(
        player: player,
        loads: [],
        subtitleLoader: (_, _) async => SubtitleTrack.empty,
      ),
    );
    await waitForPlayback(tester, player);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    final args =
        requests.singleWhere((r) => r.method == 'listen').arguments as Map;
    expect(args['playerId'], 73);
    expect(args.containsKey('url'), isFalse);
    expect(args.containsKey('path'), isFalse);
    expect(args.containsKey('keyHex'), isFalse);
    Future<void> partial(String id, String data) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('partial', {'id': id, 'data': data}),
        ),
        (_) {},
      );
      await tester.pump();
    }

    await partial(args['id'] as String, words);
    expect(ListeningSession.instance.subtitles?.cues.last.text, '我们一起去公园散步');
    await tester.tap(find.byTooltip('暂停'));
    await tester.pumpAndSettle();
    expect(requests.last.method, 'cancel');
    await partial(args['id'] as String, '[[1,"已取消"]]');
    pending.first.complete('[[1,"过期"]]');
    await tester.pump();
    expect(ListeningSession.instance.subtitles?.cues.last.text, '我们一起去公园散步');
    await tester.tap(find.byTooltip('播放'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(pending, hasLength(2));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(requests.last.method, 'cancel');
    pending.last.complete(words);
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'Model installation should outlive late official subtitle response',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final requests = <MethodCall>[];
      final model = Completer<void>();
      final official = Completer<SubtitleTrack>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        requests.add(call);
        if (call.method == 'installed') return false;
        if (call.method == 'install') await model.future;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final player = _StreamingPlayer();
      await tester.pumpWidget(
        app(
          player: player,
          loads: [],
          subtitleLoader: (_, _) => official.future,
        ),
      );
      await waitForPlayback(tester, player);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('离线识别字幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('离线识别字幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('下载中文模型'));
      await tester.pumpAndSettle();
      expect(requests.map((r) => r.method), contains('install'));
      official.complete(
        const SubtitleTrack([SubtitleCue(startMs: 0, text: '官方字幕')]),
      );
      await tester.pumpAndSettle();

      model.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(requests.map((r) => r.method), isNot(contains('cancel')));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final stale in ['missing', 'truncated']) {
    testWidgets('失效的下载记录不阻止在线识别 $stale', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      final record = downloaded(keyHex: '', withFile: false);
      if (stale == 'truncated') File(record.filePath).writeAsBytesSync([1]);
      await store.saveChapter(record);
      await OfflineTranscript().setAutomatic(true);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'installed') return true;
        if (call.method == 'listen') return words;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final player = _StreamingPlayer();
      await tester.pumpWidget(
        app(
          player: player,
          loads: [],
          subtitleLoader: (_, _) async => SubtitleTrack.empty,
        ),
      );
      await waitForPlayback(tester, player);
      await waitForFileCheck(tester, () => calls.contains('listen'));
      expect(calls, contains('listen'));
      expect(calls, isNot(contains('recognize')));
      expect(calls, isNot(contains('cached')));
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  for (final mode in ['cached', 'official', 'manual', 'automatic']) {
    testWidgets('离线字幕路径 $mode', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      if (mode == 'automatic') await OfflineTranscript().setAutomatic(true);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'installed') return true;
        if (call.method == 'cached' && mode == 'cached') return words;
        if (call.method == 'recognize') return words;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final player = FakeNativePlayer();
      store.chapters['1|toneA'] = downloaded(keyHex: '');
      await tester.pumpWidget(
        app(
          player: player,
          loads: [],
          subtitleLoader: (_, _) async => mode == 'official'
              ? const SubtitleTrack([SubtitleCue(startMs: 0, text: '官方字幕')])
              : SubtitleTrack.empty,
        ),
      );
      await waitForPlayback(tester, player);
      await tester.pumpAndSettle();
      if (mode != 'official') {
        await waitForFileCheck(
          tester,
          () => calls.contains(mode == 'automatic' ? 'recognize' : 'cached'),
        );
      }
      if (mode == 'manual') {
        expect(calls, isNot(contains('recognize')));
        await tester.tap(find.byTooltip('更多'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('离线识别字幕'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('离线识别字幕'));
        await waitForFileCheck(
          tester,
          () => find.text('识别本章').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('识别本章'));
        await tester.pumpAndSettle();
        expect(find.text('已生成 3 行字幕'), findsOneWidget);
        await tester.tap(find.text('查看同步字幕'));
        await tester.pumpAndSettle();
        expect(find.text('字幕由本机语音识别生成，可能存在误差'), findsOneWidget);
      }
      if (mode == 'official') {
        expect(calls, isEmpty);
        expect(ListeningSession.instance.subtitles?.cues.single.text, '官方字幕');
      } else {
        expect(
          ListeningSession.instance.subtitles?.cues.last.text,
          '我们一起去公园散步',
        );
        expect(
          calls.where((m) => m == 'recognize'),
          hasLength(mode == 'cached' ? 0 : 1),
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (done()) return;
    }
    fail('Timed out waiting for offline playback');
  }

  Future<BuildContext> listeningSession(
    WidgetTester tester, {
    required List<FakeNativePlayer> players,
    required List<String> requests,
    String? initialToneId,
    TimePointLoader? timePoints,
    MemoryReaderStore? history,
    bool backup = false,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (_, child) =>
            AudioPlaybackScope(navigatorKey: navigator, child: child!),
        home: AudioPage(
          bookId: 'book',
          title: '测试听书',
          chapters: [
            for (final id in ['1', '2'])
              Chapter(itemId: id, title: '第$id章', volumeName: ''),
          ],
          initialToneId: initialToneId,
          historyStore: history ?? MemoryReaderStore(),
          downloadStore: store,
          voicesLoader: () async => backup
              ? const [
                  AudioVoice(id: 'toneA', label: '甲'),
                  AudioVoice(id: 'toneB', label: '乙'),
                ]
              : const [],
          extrasLoader: (_) async => const AudioExtras(),
          sourceLoader: (itemId, {toneId}) async {
            requests.add('$itemId:$toneId');
            if (itemId != '1' || requests.length > 1) {
              throw const SocketException('offline');
            }
            return AudioSource(
              itemId: itemId,
              toneId: 'toneA',
              url: 'https://cdn.invalid/1.m4a',
            );
          },
          timePointLoader: timePoints,
          playerFactory: () {
            final player = FakeNativePlayer(
              totalDuration: const Duration(minutes: 10),
            );
            players.add(player);
            return player;
          },
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
    await waitFor(tester, () => players.isNotEmpty && players.first.isPlaying);
    return tester.element(find.byType(AudioPage));
  }

  testWidgets(
    'automatic retry skips a downloaded voice after decoder failure',
    (tester) async {
      await (ListeningOptions()..backupTone = true).save('book');
      store.chapters['2|toneA'] = downloaded(itemId: '2');
      store.chapters['2|toneB'] = downloaded(
        itemId: '2',
        toneId: 'toneB',
        keyHex: '11112222333344445555666677778888',
      );
      final players = <FakeNativePlayer>[];
      final requests = <String>[];
      await listeningSession(
        tester,
        players: players,
        requests: requests,
        backup: true,
      );
      players.first.completedEvents.add(true);
      await waitFor(tester, () => players.length > 1 && players.last.isPlaying);
      expect(players.last.calls, contains(startsWith('create:file://')));
      expect(
        players.last.createdKeys.single,
        '00112233445566778899aabbccddeeff',
      );
      players.last.errors.add(StateError('decoder failed'));
      await waitFor(tester, () => players.length > 2 && players.last.isPlaying);
      expect(players.last.calls, contains(startsWith('create:file://')));
      expect(
        players.last.createdKeys.single,
        '11112222333344445555666677778888',
      );
      expect(requests, ['1:0']);
    },
  );

  testWidgets(
    'automatic voice uses the active download for a cross-chapter seek',
    (tester) async {
      store.chapters['2|toneA'] = downloaded(itemId: '2');
      final players = <FakeNativePlayer>[];
      final requests = <String>[];
      final context = await listeningSession(
        tester,
        players: players,
        requests: requests,
      );
      expect(requests, ['1:0']);

      expect(
        AudioPlaybackScope.jumpToChapter(
          context,
          '2',
          const Duration(seconds: 37),
        ),
        isTrue,
      );
      await waitFor(
        tester,
        () =>
            requests.length > 1 ||
            (players.length > 1 && players.last.isPlaying),
      );
      expect(requests, ['1:0']);
      expect(players.last.calls, contains(startsWith('create:file://')));
      expect(players.last.position, const Duration(seconds: 37));
      expect(
        AudioPlaybackScope.jumpToChapter(
          context,
          '2',
          const Duration(seconds: 64),
        ),
        isTrue,
      );
      await tester.pump();
      expect(players.last.calls, contains('seek:64'));
      expect(players, hasLength(2));
    },
  );

  testWidgets('cold resume with a saved automatic voice can seek offline', (
    tester,
  ) async {
    store.chapters['1|toneA'] = downloaded();
    final players = <FakeNativePlayer>[];
    final requests = <String>[];
    final context = await listeningSession(
      tester,
      players: players,
      requests: requests,
      history: MemoryReaderStore(
        entry: {
          'id': 'book',
          'kind': 'audio',
          'chapterId': '1',
          'toneId': 'toneA',
          'automaticTone': true,
          'position': 25.0,
        },
      ),
    );
    expect(requests, isEmpty);
    expect(players.single.position, const Duration(seconds: 25));
    expect(
      AudioPlaybackScope.seekActive(context, const Duration(seconds: 53)),
      isTrue,
    );
    await tester.pump();
    expect(players.single.calls, contains('seek:53'));
    expect(requests, isEmpty);
  });

  testWidgets(
    'a missing automatic download does not force the previous voice online',
    (tester) async {
      store.chapters['2|toneB'] = downloaded(itemId: '2', toneId: 'toneB');
      final players = <FakeNativePlayer>[];
      final requests = <String>[];
      final context = await listeningSession(
        tester,
        players: players,
        requests: requests,
      );
      expect(
        AudioPlaybackScope.jumpToChapter(context, '2', Duration.zero),
        isTrue,
      );
      await waitFor(tester, () => requests.length > 1 || players.length > 1);
      expect(requests, ['1:0', '2:0']);
      expect(players, hasLength(1));
    },
  );

  testWidgets('an offline paragraph jump reuses the active chapter timeline', (
    tester,
  ) async {
    store.chapters['1|toneA'] = downloaded();
    final players = <FakeNativePlayer>[];
    final requests = <String>[];
    var lookups = 0;
    final context = await listeningSession(
      tester,
      players: players,
      requests: requests,
      initialToneId: 'toneA',
      timePoints: (itemId, toneId) async {
        if (++lookups > 1) throw const SocketException('offline');
        return const AudioTimeTrack([
          AudioSyncPoint(
            startTime: 42000,
            startPara: 3,
            startParaOff: 0,
            endPara: 3,
            endParaOff: 12,
          ),
        ], novelItemId: '1');
      },
    );
    await tester.pump();
    await tester.tap(find.byTooltip('暂停'));
    await waitFor(tester, () => !players.first.isPlaying);
    expect(lookups, 1);
    expect(
      AudioPlaybackScope.jumpToParagraph(
        context,
        '1',
        paraIndex: 3,
        ordinal: 3,
      ),
      isTrue,
    );
    await waitFor(
      tester,
      () => players.first.calls.contains('seek:42') || lookups > 1,
    );
    expect(lookups, 1);
    expect(players, hasLength(1));
    expect(players.first.calls, contains('seek:42'));
    expect(players.first.isPlaying, isFalse);
    expect(
      AudioPlaybackScope.jumpToParagraph(
        context,
        '1',
        paraIndex: 3,
        ordinal: 3,
        autoplay: true,
      ),
      isTrue,
    );
    await waitFor(tester, () => players.first.isPlaying);
    expect(lookups, 1);
    expect(players, hasLength(1));
    expect(requests, isEmpty);
  });

  testWidgets('a downloaded chapter plays the local file, not the network', (
    tester,
  ) async {
    store.chapters['1|toneA'] = downloaded();
    final player = FakeNativePlayer();
    final loads = <String>[];

    await tester.pumpWidget(app(player: player, loads: loads));
    await waitForPlayback(tester, player);

    expect(loads, isEmpty, reason: '本地命中时不应再请求取流接口');
    expect(
      player.calls,
      contains(startsWith('create:file://')),
      reason: '播放器应拿到 file:// 地址走本地文件桥',
    );
    expect(player.createdKeys, contains('00112233445566778899aabbccddeeff'));
  });

  testWidgets('an unknown chapter still goes to the network loader', (
    tester,
  ) async {
    final player = FakeNativePlayer();
    final loads = <String>[];

    await tester.pumpWidget(app(player: player, loads: loads));
    await waitForPlayback(tester, player);

    expect(loads, ['1:toneA']);
    expect(player.calls, contains('create:https://cdn.invalid/1.m4a'));
  });

  testWidgets('a record whose file was deleted falls back to the network', (
    tester,
  ) async {
    final cached = downloaded(withFile: false);
    store.chapters['1|toneA'] = cached;
    final player = FakeNativePlayer();
    final loads = <String>[];

    await tester.pumpWidget(app(player: player, loads: loads));
    await waitForPlayback(tester, player);

    expect(loads, ['1:toneA']);
    expect(player.calls, contains('create:https://cdn.invalid/1.m4a'));
  });

  testWidgets('a download recorded for another tone is not reused', (
    tester,
  ) async {
    store.chapters['1|toneB'] = downloaded(toneId: 'toneB');
    final player = FakeNativePlayer();
    final loads = <String>[];

    await tester.pumpWidget(app(player: player, loads: loads));
    await waitForPlayback(tester, player);

    expect(loads, ['1:toneA']);
    expect(player.calls, contains('create:https://cdn.invalid/1.m4a'));
  });
}
