import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fqapp/services/drama_preloader.dart';
import 'package:fqapp/services/drama_cache_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/playback_issue.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/inline_video_playback.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:fqapp/services/player_panel_preferences.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';

MediaItem _series(String id) => MediaItem(
  id: id,
  title: '$id 作品',
  cover: '',
  author: '演员',
  badge: '',
  ep: '全12集',
  kind: 'video',
  seriesId: id,
);

void main() {
  setUp(() {
    // 冷启动静音/倍速偏好经 SharedPreferences 读；会话内第一次建播放器
    // 时各读一次，测试里给空初始值即可。
    SharedPreferences.setMockInitialValues({});
    QualityMemory.clearForTesting();
  });
  tearDown(QualityMemory.clearForTesting);

  test('推荐流在移动网络下从续播点预取，暂停后晚回的目录不会继续请求', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    DramaPreloader.network.value = [ConnectivityResult.mobile];
    addTearDown(() => DramaPreloader.network.value = null);
    final prefs = DramaCachePreferences.instance..resetForTest();
    await prefs.setPreloadWifiOnly(false);
    await prefs.load();
    final calls = <MethodCall>[];
    const channel = MethodChannel('fqapp/native_player');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    final lateDirectory = Completer<List<List<Chapter>>>();
    final loading = Completer<void>();
    final requests = <String>[];
    final history = MemoryReaderStore();
    final session = InlineVideoPlayback(
      directoryLoader: (id, tab) async {
        if (id == 'C') {
          loading.complete();
          return lateDirectory.future;
        }
        return [
          [Chapter(itemId: 'ep$id', title: '第1集', volumeName: '')],
        ];
      },
      contentLoader: (itemId, tab) async {
        requests.add(itemId);
        return {'video_url': 'https://example.invalid/$itemId.mp4'};
      },
      playerFactory: () => ControlledNativePlayer(),
      historyStore: history,
    );
    await session.activate(_series('A'));
    history.entry = {'episodeId': 'epB', 'position': 12, 'duration': 30};
    session.prepareUpcoming([_series('B'), _series('C'), _series('D')]);
    await loading.future.timeout(const Duration(seconds: 5));
    final media = calls.singleWhere((c) => c.method == 'preloadDrama');
    expect(media.arguments['itemId'], 'epB');
    expect(media.arguments['startPositionMs'], 12000);
    await session.pause();
    lateDirectory.complete([
      [Chapter(itemId: 'epC', title: '第1集', volumeName: '')],
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(requests, ['epA', 'epB']);
    expect(
      calls
          .lastWhere((c) => c.method == 'retainDramaPreloads')
          .arguments['keep'],
      isEmpty,
    );
    await session.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    prefs.resetForTest();
  });

  test('分页补入的卡片会预加载，同剧自动连播保留后续媒体', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    DramaPreloader.network.value = [ConnectivityResult.mobile];
    addTearDown(() => DramaPreloader.network.value = null);
    final prefs = DramaCachePreferences.instance..resetForTest();
    await prefs.setPreloadWifiOnly(false);
    addTearDown(prefs.resetForTest);
    final calls = <MethodCall>[];
    const channel = MethodChannel('fqapp/native_player');
    final ready = Completer<void>();
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      if (call.method == 'preloadDrama' &&
          call.arguments['offset'] == 2 &&
          !ready.isCompleted) {
        ready.complete();
      }
      return null;
    });
    final players = <ControlledNativePlayer>[];
    final session = InlineVideoPlayback(
      directoryLoader: (id, _) async => [
        [
          for (final i in [1, 2])
            Chapter(itemId: '$id-$i', title: '第$i集', volumeName: ''),
        ],
      ],
      contentLoader: (id, _) async => {
        'video_url': 'https://example.invalid/$id.mp4',
      },
      playerFactory: () {
        final player = ControlledNativePlayer();
        players.add(player);
        return player;
      },
      historyStore: MemoryReaderStore(),
    );
    addTearDown(session.dispose);
    await session.activate(_series('A'));
    session.prepareUpcoming(const []);
    expect(calls, isEmpty);
    session.prepareUpcoming([_series('B'), _series('C')]);
    await ready.future.timeout(const Duration(seconds: 5));
    expect(
      calls
          .where((c) => c.method == 'preloadDrama')
          .map((c) => c.arguments['series']),
      ['B', 'C'],
    );
    session.prepareUpcoming([_series('B'), _series('C')]);
    await Future<void>.delayed(Duration.zero);
    expect(calls, hasLength(2));
    players.single.emitCompleted();
    await Future<void>.delayed(Duration.zero);
    expect(session.activeEpisodeIndex, 1);
    final retained = calls.lastWhere((c) => c.method == 'retainDramaPreloads');
    expect(retained.arguments['keep'], containsAll(['B', 'C']));
  });

  for (final unknown in [false, true]) {
    test(
      'quick preview only for a known first episode (unknown=$unknown)',
      () async {
        final store = MemoryReaderStore();
        final player = ControlledNativePlayer();
        final session = InlineVideoPlayback(
          directoryLoader: (id, tab) async => unknown
              ? []
              : [
                  [Chapter(itemId: 'ep1', title: '第1集', volumeName: '')],
                ],
          contentLoader: (itemId, tab) async => {
            'video_url': 'https://example.invalid/$itemId.mp4',
          },
          playerFactory: () => player,
          historyStore: store,
        );
        await session.activate(
          MediaItem(
            id: 'show',
            seriesId: 'show',
            episodeId: unknown ? 'ep99' : 'ep1',
            kind: 'video',
            title: 'show',
            cover: '',
            author: '',
            badge: '',
            ep: '120',
          ),
        );
        player.emitPosition(const Duration(seconds: 2));
        await Future<void>.delayed(Duration.zero);
        await session.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(store.entry?['episodeId'], unknown ? 'ep99' : 'ep1');
        expect(
          store.entry?['quickPreview'] == true,
          !unknown,
          reason: store.entry.toString(),
        );
      },
    );
  }

  test(
    'Windows inline logs automatic switches but not retries or series changes',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final before = AppLog.instance.entries.length;
      final session = InlineVideoPlayback(
        directoryLoader: (id, tab) async => [
          [
            for (var i = 1; i <= 2; i++)
              Chapter(itemId: '$id-$i', title: '第 $i 集', volumeName: ''),
          ],
        ],
        contentLoader: (itemId, tab) async => {
          'video_url': 'https://example.invalid/$itemId.mp4',
        },
        playerFactory: () => ControlledNativePlayer(),
        historyStore: MemoryReaderStore(),
      );
      addTearDown(session.dispose);
      await session.activate(_series('private'));
      await session.activate(_series('private'), startEpisodeIndex: 0);
      await session.activate(
        _series('private'),
        startEpisodeIndex: 1,
        autoAdvance: true,
      );
      await session.activate(_series('other'), startEpisodeIndex: 0);
      expect(
        AppLog.instance.entries
            .skip(before)
            .where((entry) => entry.tag == 'drama-inline')
            .map((entry) => entry.message),
        ['episode switch from=1 to=2 automatic=true'],
      );
    },
  );

  test(
    'desktop inline volume and mute are applied before the next episode plays',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        PlayerPanelPreferences.setDefaultMute(false);
        PlayerPanelPreferences.resetVolumeForTesting();
      });
      final players = <ControlledNativePlayer>[];
      final session = InlineVideoPlayback(
        directoryLoader: (id, tab) async => [
          [
            for (var i = 1; i <= 3; i++)
              Chapter(itemId: '$id-$i', title: '第 $i 集', volumeName: ''),
          ],
        ],
        sources: EpisodeSourceCache(
          loader: (id, {required bool prefetch}) async =>
              EpisodeSource('https://example.invalid/$id.mp4'),
        ),
        playerFactory: () {
          final player = ControlledNativePlayer();
          players.add(player);
          return player;
        },
        historyStore: MemoryReaderStore(),
      );
      addTearDown(session.dispose);
      await session.activate(_series('a'));
      await session.toggleMute();
      await session.toggleMute();
      expect(players.last.calls.last, 'volume:1.0');
      await session.setVolume(.42);
      await session.activate(_series('a'), startEpisodeIndex: 1);
      expect(players.last.calls, containsAllInOrder(['volume:0.42', 'play']));
      await session.setVolume(0);
      await session.activate(_series('a'), startEpisodeIndex: 2);
      expect(players.last.calls, containsAllInOrder(['volume:0.0', 'play']));
      await session.toggleMute();
      expect(players.last.calls.last, 'volume:0.42');
      await session.setVolume(.03);
      await session.activate(_series('a'), startEpisodeIndex: 0);
      expect(players.last.calls, containsAllInOrder(['volume:0.03', 'play']));
      await session.toggleMute();
      await session.toggleMute();
      expect(players.last.calls.last, 'volume:0.03');
    },
  );

  test('desktop detaches the parked speaker during a slow switch', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final pending = Completer<void>();
    final session = InlineVideoPlayback(
      directoryLoader: (id, tab) async {
        if (id == 'b') await pending.future;
        return [
          [Chapter(itemId: '$id-1', title: '第一集', volumeName: '')],
        ];
      },
      sources: EpisodeSourceCache(
        loader: (id, {required bool prefetch}) async =>
            EpisodeSource('https://example.invalid/$id.mp4'),
      ),
      playerFactory: ControlledNativePlayer.new,
      historyStore: MemoryReaderStore(),
    );
    addTearDown(session.dispose);
    await session.activate(_series('a'));
    final a = session.player!;
    expect(session.textureId.value, isNotNull);
    final switching = session.activate(_series('b'));
    expect(session.player, isNull);
    expect(session.textureId.value, isNull);
    pending.complete();
    await switching;
    expect(session.player, isNot(same(a)));
    await session.activate(_series('a'));
    expect(session.player, same(a));
    expect(session.textureId.value, a.textureId);
  });

  test(
    'Windows mpv decoder failure swaps once before the first frame',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      NativePlaybackException mpv(String text) =>
          NativePlaybackException.fromEvent(desktopPlaybackFailure(text));
      const unknown = "Failed to initialize a decoder for codec ''.";
      expect(PlaybackIssue.needsCodecFallback(mpv(unknown)), isFalse);
      final failure = NativePlaybackException.fromEvent(
        desktopPlaybackFailure(unknown, videoDecoderLog: unknown),
      );
      expect(PlaybackIssue.needsCodecFallback(failure), isTrue);
      expect(failure.message, isNot(contains('bvc2')));
      expect(
        PlaybackIssue.needsCodecFallback(mpv('tcp: connection failed')),
        isFalse,
      );
      expect(
        PlaybackIssue.needsCodecFallback(
          mpv('Failed to initialize an audio decoder'),
        ),
        isFalse,
      );
      final players = <ControlledNativePlayer>[];
      var swaps = 0;
      final session = InlineVideoPlayback(
        directoryLoader: (id, tab) async => [
          [Chapter(itemId: '$id-1', title: '1', volumeName: '')],
        ],
        sources: EpisodeSourceCache(
          loader: (_, {required bool prefetch}) async =>
              const EpisodeSource('https://example.invalid/failed.mp4'),
          codecFallbackLoader: (chapter) async {
            swaps++;
            return const EpisodeSource('https://example.invalid/recovered.mp4');
          },
        ),
        playerFactory: () {
          final player = ControlledNativePlayer(hasFirstFrame: false);
          players.add(player);
          return player;
        },
        historyStore: MemoryReaderStore(),
      );
      addTearDown(session.dispose);
      await session.activate(_series('a'));
      players.single.errors.add(failure);
      await Future<void>.delayed(Duration.zero);
      expect(swaps, 1);
      expect(
        players.last.calls,
        contains('create:https://example.invalid/recovered.mp4'),
      );
      players.last.errors.add(failure);
      await Future<void>.delayed(Duration.zero);
      expect(swaps, 1);
      expect(session.error.value, PlaybackIssue.decoding.title);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(PlaybackIssue.needsCodecFallback(failure), isFalse);
    },
  );

  test('迟到 create 被丢弃：超前激活的播放器不被接管', () async {
    final gateA = Completer<void>();
    final players = <ControlledNativePlayer>[];
    var first = true;
    final session = InlineVideoPlayback(
      directoryLoader: (id, tab) async => [
        [Chapter(itemId: '$id-1', title: '第 1 集', volumeName: '剧集')],
      ],
      contentLoader: (itemId, tab) async => {
        'video_url': 'https://example.invalid/$itemId.mp4',
      },
      playerFactory: () {
        // 第一台播放器在 create 处被门挡住；之后建的都不挡。
        final player = ControlledNativePlayer(createGate: first ? gateA : null);
        first = false;
        players.add(player);
        return player;
      },
      historyStore: MemoryReaderStore(),
    );
    addTearDown(session.dispose);

    // A 开始建播放器，卡在 create 门前（解码器还没建出来）。
    final futureA = session.activate(_series('a'));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(players, hasLength(1));
    expect(players[0].calls, contains(startsWith('create:')));

    // B 在 A 仍被门挡住时接管：A 被入池（不销毁），B 正常播。
    await session.activate(_series('b'));
    expect(session.activeId.value, 'b');
    expect(session.playing.value, isTrue);
    expect(players, hasLength(2));
    expect(players[1].calls, contains('play'));

    // A 的 create 终于落下：超前的激活必须销毁自己的播放器而不是接管
    // 会话；B 不受影响，仍在播。
    gateA.complete();
    await futureA;
    expect(players[0].disposed, isTrue);
    expect(players[0].calls, contains('dispose'));
    expect(session.activeId.value, 'b');
    expect(session.playing.value, isTrue);
    expect(session.hasPlayer, isTrue);
    expect(players[1].disposed, isFalse);
  });

  test('首帧前媒体失败静默换新地址一次，再失败才结束会话', () async {
    final releaseGate = Completer<void>();
    addTearDown(() {
      if (!releaseGate.isCompleted) releaseGate.complete();
    });
    final players = <ControlledNativePlayer>[];
    var sourceCalls = 0;
    final store = MemoryReaderStore(
      entry: {
        'id': 'a',
        'kind': 'video',
        'episodeId': 'a-1',
        'episode': 0,
        'position': 17.0,
        'duration': 120.0,
      },
    );
    final session = InlineVideoPlayback(
      directoryLoader: (id, tab) async => [
        [Chapter(itemId: '$id-1', title: '第 1 集', volumeName: '剧集')],
      ],
      contentLoader: (itemId, tab) async => {
        'video_url': 'https://example.invalid/$itemId-${++sourceCalls}.mp4',
      },
      playerFactory: () {
        final first = players.isEmpty;
        final player = ControlledNativePlayer(
          hasFirstFrame: !first,
          releaseGate: first ? releaseGate : null,
        );
        players.add(player);
        return player;
      },
      historyStore: store,
    );
    addTearDown(() async {
      if (!releaseGate.isCompleted) releaseGate.complete();
      await session.dispose();
    });

    await session.activate(_series('a'));
    expect(sourceCalls, 1);
    expect(players.single.createdStartMs, [17000]);
    players.single.errors.add(
      const NativePlaybackException(
        'synthetic media DNS failure',
        errorCode: 2001,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.error.value, isNull, reason: '首帧前失败应静默恢复');
    expect(session.variants, isEmpty);
    expect(
      store.entry?['position'],
      17.0,
      reason: 'failed first frame must preserve resume',
    );
    expect(sourceCalls, 1, reason: '旧解码器释放完成前不能并发创建新播放器');

    releaseGate.complete();
    for (var i = 0; i < 20 && players.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(players, hasLength(2));
    expect(players.first.calls, contains('released'));
    expect(
      players.last.calls,
      contains('create:https://example.invalid/a-1-2.mp4'),
    );
    expect(players.last.createdStartMs, [17000]);
    expect(session.error.value, isNull);
    expect(session.playing.value, isTrue);

    players.last.errors.add(
      const NativePlaybackException(
        'synthetic media DNS failure',
        errorCode: 2001,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.error.value, isNotNull, reason: '同一次激活只静默恢复一次');
    expect(sourceCalls, 2);
    expect(players, hasLength(2));
  });

  test(
    'feed uses current quality even when revisiting a parked series',
    () async {
      await QualityMemory.setPreference(DramaPlaybackQuality.p720);
      final players = <ControlledNativePlayer>[];
      final session = InlineVideoPlayback(
        directoryLoader: (id, tab) async => [
          [Chapter(itemId: '$id-1', title: '第 1 集', volumeName: '剧集')],
        ],
        contentLoader: (itemId, tab) async => {
          'video_url': 'https://example.invalid/$itemId-default.mp4',
          'variants': [
            for (final height in [1080, 720])
              {
                'name': '${height}P',
                'url': 'https://example.invalid/$itemId-$height.mp4',
                'quality_height': height,
              },
          ],
        },
        playerFactory: () {
          final player = ControlledNativePlayer();
          players.add(player);
          return player;
        },
        historyStore: MemoryReaderStore(),
      );
      addTearDown(session.dispose);
      await session.activate(_series('a'));
      expect(
        players.single.calls.first,
        'create:https://example.invalid/a-1-720.mp4',
      );
      await session.switchVariant(session.currentVariant!);
      expect(players, hasLength(1));
      expect(QualityMemory.nameFor('a'), '720P');
      await session.activate(_series('b'));
      await QualityMemory.setPreference(DramaPlaybackQuality.highest);
      expect(players, hasLength(2));
      await session.activate(_series('a'));
      expect(
        players.last.calls.first,
        'create:https://example.invalid/a-1-1080.mp4',
      );
      await session.activate(_series('b'));
      expect(
        players.last.calls.first,
        'create:https://example.invalid/b-1-1080.mp4',
      );
      final previousCount = players.length;
      await QualityMemory.setPreference(DramaPlaybackQuality.p1080);
      await session.activate(_series('a'));
      expect(players, hasLength(previousCount));
      expect(session.currentVariant?.name, '1080P');
    },
  );

  test('quality choice carries to the next episode by name (#60)', () async {
    final players = <ControlledNativePlayer>[];
    Map<String, dynamic> payload(String itemId) => {
      'video_url': 'https://example.invalid/$itemId-720.mp4',
      'variants': [
        {
          'name': '1080P',
          'url': 'https://example.invalid/$itemId-1080.mp4',
          'key_hex': '',
          'height': 1080,
        },
        {
          'name': '720P',
          'url': 'https://example.invalid/$itemId-720.mp4',
          'key_hex': '',
          'height': 720,
        },
      ],
    };
    final session = InlineVideoPlayback(
      directoryLoader: (id, tab) async => [
        [
          Chapter(itemId: '$id-1', title: '第 1 集', volumeName: '剧集'),
          Chapter(itemId: '$id-2', title: '第 2 集', volumeName: '剧集'),
        ],
      ],
      contentLoader: (itemId, tab) async => payload(itemId),
      playerFactory: () {
        final player = ControlledNativePlayer();
        players.add(player);
        return player;
      },
      historyStore: MemoryReaderStore(),
    );
    addTearDown(session.dispose);

    await session.activate(_series('a'));
    expect(
      players.single.calls,
      contains('create:https://example.invalid/a-1-720.mp4'),
    );

    // 自动和 720P 指向同一条流，切换偏好无需重新创建播放器。
    for (final quality in [
      DramaPlaybackQuality.p720,
      DramaPlaybackQuality.automatic,
    ]) {
      await session.pause();
      await QualityMemory.setPreference(quality);
      await session.resume();
      expect(players, hasLength(1));
      expect(players.single.isPlaying, isTrue);
    }

    await session.switchVariant(
      const EpisodeVariant(
        name: '1080P',
        url: 'https://example.invalid/a-1-1080.mp4',
        keyHex: '',
        height: 1080,
      ),
    );
    expect(
      players.last.calls,
      contains('create:https://example.invalid/a-1-1080.mp4'),
    );
    // The choice is shared with the full-page player via QualityMemory.
    expect(QualityMemory.nameFor('a'), '1080P');

    // Next episode keeps 1080P by NAME — its own URL, not episode 1's.
    await session.activate(_series('a'), startEpisodeIndex: 1);
    expect(
      players.last.calls,
      contains('create:https://example.invalid/a-2-1080.mp4'),
    );
    expect(session.activeEpisode?.itemId, 'a-2');
  });

  test('a choice remembered elsewhere is honored on activate', () async {
    // Simulates the full-page player (or another entry point) remembering
    // a quality for this series before the feed activates it.
    QualityMemory.remember('a', '1080P');
    final players = <ControlledNativePlayer>[];
    final session = InlineVideoPlayback(
      directoryLoader: (id, tab) async => [
        [Chapter(itemId: '$id-1', title: '第 1 集', volumeName: '剧集')],
      ],
      contentLoader: (itemId, tab) async => {
        'video_url': 'https://example.invalid/$itemId-720.mp4',
        'variants': [
          {
            'name': '1080P',
            'url': 'https://example.invalid/$itemId-1080.mp4',
            'key_hex': '',
            'height': 1080,
          },
          {
            'name': '720P',
            'url': 'https://example.invalid/$itemId-720.mp4',
            'key_hex': '',
            'height': 720,
          },
        ],
      },
      playerFactory: () {
        final player = ControlledNativePlayer();
        players.add(player);
        return player;
      },
      historyStore: MemoryReaderStore(),
    );
    addTearDown(session.dispose);

    await session.activate(_series('a'));
    expect(
      players.single.calls,
      contains('create:https://example.invalid/a-1-1080.mp4'),
    );
  });

  test('完成事件播下一集:释放、暂停与末集边界', () async {
    // 同一部剧换集时旧解码器作废重建，新的必须等旧的释放结束。否则两台原生
    // 播放器同时存活：Android 撞 MediaCodec 名额、桌面端撞媒体会话未关闭，
    // 表现为「播下一集时提示播放失败」。
    final releaseGate = Completer<void>();
    final players = <ControlledNativePlayer>[];
    final store = ControlledReaderStore();
    final session = InlineVideoPlayback(
      directoryLoader: (id, tab) async => [
        [
          Chapter(itemId: '$id-1', title: '第 1 集', volumeName: '剧集'),
          Chapter(itemId: '$id-2', title: '第 2 集', volumeName: '剧集'),
          Chapter(itemId: '$id-3', title: '第 3 集', volumeName: '剧集'),
        ],
      ],
      contentLoader: (itemId, tab) async => {
        'video_url': 'https://example.invalid/$itemId.mp4',
      },
      playerFactory: () {
        final player = ControlledNativePlayer(
          // 只有第一台卡在释放门上，第二台正常建。
          releaseGate: players.isEmpty ? releaseGate : null,
        );
        players.add(player);
        return player;
      },
      historyStore: store,
    );
    addTearDown(session.dispose);

    await session.activate(_series('a'));
    expect(session.activeEpisodeIndex, 0);
    expect(players, hasLength(1));
    expect(players.single.calls, contains('play'));

    players.single.emitCompleted();
    players.single.emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(session.autoAdvancing, isTrue);
    expect(players, hasLength(1), reason: '旧解码器还在释放中，新解码器不能开始创建');
    expect(players.single.calls, contains('dispose'));
    expect(
      players.single.calls,
      isNot(contains('released')),
      reason: '释放仍被门挡住，说明断言确实卡在中间态',
    );

    releaseGate.complete();
    for (var i = 0; i < 20 && players.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(players, hasLength(2));
    expect(players[0].calls, contains('released'));
    expect(
      players[1].calls,
      contains('create:https://example.invalid/a-2.mp4'),
    );
    expect(players[1].calls, contains('play'));
    expect(session.activeEpisodeIndex, 1);
    expect(session.activeVid.value, 'a-2');
    expect(session.autoAdvancing, isFalse);

    // A direct desktop pause clears NativePlayer's play intent while the
    // session's broader playback intent remains true.
    expect(session.playing.value, isTrue);
    // The intent arrives before the decoder reports that it has stopped.
    players[1].playbackRequested = false;
    players[1].playWhenReadyEvents.add(false);
    expect(players[1].playing, isTrue);
    expect(session.playing.value, isFalse);
    players[1].isPlaying = false;
    players[1].playingEvents.add(false);
    expect(session.playing.value, isFalse);
    players[1].emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(players, hasLength(2));
    expect(session.activeEpisodeIndex, 1);

    await players[1].play();
    expect(session.playing.value, isTrue);
    players[1].emitCompleted();
    for (var i = 0; i < 20 && players.length < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(players, hasLength(3));
    expect(
      players[2].calls,
      contains('create:https://example.invalid/a-3.mp4'),
    );
    expect(players[2].calls, contains('play'));
    expect(session.activeEpisodeIndex, 2);

    players[2].emitDuration(const Duration(seconds: 120));
    players[2].emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(players, hasLength(3), reason: 'the last episode must stay stopped');
    expect(session.autoAdvancing, isFalse);
    expect(session.activeEpisodeIndex, 2);
    expect(session.playing.value, isFalse);
    expect(session.wantsPlay, isTrue, reason: 'EOF must remain replayable');
    expect(store.entry?['episodeId'], 'a-3');
    expect(store.entry?['author'], '演员');
    expect(store.entry?['episode'], 2);
    expect(
      store.entry?['position'],
      120.0,
      reason: 'completion progress must be persisted before replay',
    );

    await session.resume();
    expect(players[2].calls, contains('seek:0ms'));
    expect(players[2].isPlaying, isTrue);
    expect(session.position.value, Duration.zero);
    expect(session.seeked.value, Duration.zero);

    // Returning to the completed series exercises the pooled-player resume
    // path, which must rewind before play instead of asking Media3 to resume
    // at EOF.
    players[2].emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await session.activate(_series('b'));
    await session.activate(_series('a'));
    expect(players[2].calls.where((call) => call == 'seek:0ms'), hasLength(2));
    expect(players[2].isPlaying, isTrue);
    expect(session.activeEpisodeIndex, 2);
    expect(session.activeVid.value, 'a-3');
  });
}
