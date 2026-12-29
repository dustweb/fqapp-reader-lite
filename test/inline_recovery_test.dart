import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/playback_issue.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/inline_video_playback.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/quality_memory.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';

MediaItem _series(String id, {String? episodeId}) => MediaItem(
  id: id,
  episodeId: episodeId,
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

  group('推荐流换档续播', () {
    late List<ControlledNativePlayer> players;
    late ControlledReaderStore history;
    late InlineVideoPlayback session;
    late bool catalogueReady;
    ControlledNativePlayer Function()? createPlayer;

    setUp(() async {
      await QualityMemory.setPreference(DramaPlaybackQuality.p720);
      players = [];
      history = ControlledReaderStore();
      catalogueReady = true;
      createPlayer = null;
      session = InlineVideoPlayback(
        directoryLoader: (id, _) async => [
          if (catalogueReady)
            [
              for (var i = 1; i <= 5; i++)
                Chapter(itemId: '$id-$i', title: '第$i集', volumeName: ''),
            ],
        ],
        contentLoader: (id, _) async => {
          'video_url': 'https://example.invalid/$id-1080.mp4',
          'variants': [
            for (final p in [1080, 720])
              {
                'name': '${p}P',
                'url': 'https://example.invalid/$id-$p.mp4',
                'quality_height': p,
                if (p == 720)
                  'backup_urls': ['https://example.invalid/$id-720-backup.mp4'],
              },
          ],
        },
        historyStore: history,
        playerFactory: () {
          final player = createPlayer?.call() ?? ControlledNativePlayer();
          players.add(player);
          return player;
        },
      );
    });
    tearDown(() => session.dispose());

    test('单集兜底恢复完整目录后按集 ID 续播', () async {
      catalogueReady = false;
      await session.activate(_series('a', episodeId: 'a-5'));
      expect(session.activeEpisode?.hasKnownIndex, isFalse);
      players.single.emitPosition(const Duration(milliseconds: 17321));
      await session.pause();
      catalogueReady = true;
      await QualityMemory.setPreference(DramaPlaybackQuality.highest);
      await session.resume();
      expect(session.activeEpisode?.itemId, 'a-5');
      expect(session.activeEpisodeIndex, 4);
      expect(players.last.calls.first, endsWith('a-5-1080.mp4'));
      expect(players.last.createdStartMs, [17321]);
      await session.pause();
      expect(history.entry?['episodeId'], 'a-5');
    });

    test('下一集首帧前滑走，池中剧集换档不能回退到上一集', () async {
      createPlayer = () =>
          ControlledNativePlayer(hasFirstFrame: players.isEmpty);
      await session.activate(_series('a'));
      players.single.emitDuration(const Duration(seconds: 30));
      players.single.emitCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(session.activeEpisode?.itemId, 'a-2');
      expect(players.last.firstFrameRendered, isFalse);
      await session.pause(swiping: true);
      await session.activate(_series('b'));
      await session.pause();
      expect(history.entry?['episodeId'], 'a-1');
      await QualityMemory.setPreference(DramaPlaybackQuality.highest);
      await session.activate(_series('a'));
      expect(session.activeEpisode?.itemId, 'a-2');
      expect(players.last.calls.first, endsWith('a-2-1080.mp4'));
      expect(players.last.createdStartMs, isEmpty);
    });

    test('原生创建未完成时切出改档，返回后不能播放旧流', () async {
      final gate = Completer<void>();
      final entered = Completer<void>();
      createPlayer = () {
        if (players.isEmpty) entered.complete();
        return ControlledNativePlayer(createGate: gate);
      };
      final opening = session.activate(
        _series('a'),
        startPosition: const Duration(seconds: 12),
      );
      await entered.future;
      await session.pause();
      await QualityMemory.setPreference(DramaPlaybackQuality.highest);
      await session.resume();
      gate.complete();
      await opening;
      expect(players.first.calls, isNot(contains('play')));
      expect(players.first.disposed, isTrue);
      expect(players.last.calls.first, endsWith('a-1-1080.mp4'));
      expect(players.last.createdStartMs, [12000]);
      expect(players.last.isPlaying, isTrue);
    });

    test('手动换档期间暂停，换档完成后等用户恢复再按最新偏好续播', () async {
      await session.activate(_series('a'));
      await session.seek(const Duration(seconds: 17));
      final gate = Completer<void>();
      final entered = Completer<void>();
      createPlayer = () {
        entered.complete();
        return ControlledNativePlayer(createGate: gate);
      };
      final switching = session.switchVariant(
        session.variants.firstWhere((v) => v.name == '1080P'),
      );
      await entered.future;
      createPlayer = null;
      await session.pause();
      await QualityMemory.setPreference(DramaPlaybackQuality.p540);
      gate.complete();
      await switching;
      expect(players, hasLength(2));
      expect(players.last.calls, isNot(contains('play')));
      expect(session.wantsPlay, isFalse);
      await session.resume();
      expect(players.last.calls.first, endsWith('a-1-720.mp4'));
      expect(players.last.createdStartMs, [17000]);
      expect(players.last.isPlaying, isTrue);
    });

    test('切到备用地址后改回自动，仍能找到上游默认流', () async {
      createPlayer = () => ControlledNativePlayer(hasFirstFrame: false);
      await session.activate(_series('a'));
      players.single.errors.add(
        const NativePlaybackException(
          '503',
          errorCode: 2004,
          httpStatusCode: 503,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(players.last.calls.first, endsWith('a-1-720-backup.mp4'));
      players.last.emitFirstFrame();
      await Future<void>.delayed(Duration.zero);
      await session.pause();
      await session.resume();
      expect(players, hasLength(2));
      await session.pause();
      await QualityMemory.setPreference(DramaPlaybackQuality.automatic);
      await session.resume();
      expect(players.last.calls.first, endsWith('a-1-1080.mp4'));
    });
  });

  test(
    'inline transport retry uses the selected tier backup once without a new lookup',
    () async {
      const primary = 'https://media.example.test/first';
      const backup = 'https://media.example.test/second';
      final players = <ControlledNativePlayer>[];
      var requests = 0;
      final session = InlineVideoPlayback(
        directoryLoader: (id, tab) async => [
          [Chapter(itemId: 'a-1', title: 'one', volumeName: '')],
        ],
        sources: EpisodeSourceCache(
          loader: (chapter, {required bool prefetch}) async {
            requests++;
            return const EpisodeSource(primary, 'k', [
              EpisodeVariant(
                name: '720P',
                url: primary,
                keyHex: 'k',
                height: 720,
                backupUrls: [backup],
              ),
            ]);
          },
        ),
        historyStore: MemoryReaderStore(),
        playerFactory: () {
          final player = ControlledNativePlayer(hasFirstFrame: false);
          players.add(player);
          return player;
        },
      );
      addTearDown(session.dispose);
      await session.activate(_series('a'));
      const error = NativePlaybackException('offline', errorCode: 2001);
      players.single.errors.add(error);
      await Future<void>.delayed(Duration.zero);
      expect(players, hasLength(2));
      expect(players.last.calls, contains('create:$backup'));
      expect(players.last.createdKeys, ['k']);
      expect(session.currentVariant?.url, backup);
      players.last.errors.add(error);
      await Future<void>.delayed(Duration.zero);
      expect(players, hasLength(2));
      expect(requests, 1);
    },
  );

  test(
    'Windows decoder retry must not let remembered quality reselect the failed stream',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      QualityMemory.remember('a', '720P');
      const failed = 'https://example.invalid/hevc720.mp4';
      const good = 'https://example.invalid/avc1080.mp4';
      const oldTier = EpisodeVariant(
        name: '720P',
        url: failed,
        keyHex: 'old-key',
        height: 720,
      );
      const newTier = EpisodeVariant(
        name: '1080P',
        url: good,
        keyHex: 'new-key',
        height: 1080,
      );
      final players = <ControlledNativePlayer>[];
      var swaps = 0;
      final session = InlineVideoPlayback(
        directoryLoader: (id, tab) async => [
          [
            for (var i = 1; i <= 2; i++)
              Chapter(itemId: '$id-$i', title: '$i', volumeName: ''),
          ],
        ],
        sources: EpisodeSourceCache(
          loader: (chapter, {required bool prefetch}) async =>
              chapter.itemId == 'a-1'
              ? const EpisodeSource(failed, 'old-key', [oldTier])
              : const EpisodeSource(good, 'new-key', [newTier, oldTier]),
          codecFallbackLoader: (_) async {
            swaps++;
            return const EpisodeSource(good, 'new-key', [newTier, oldTier]);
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
      expect(players.single.calls, contains('create:$failed'));
      final error = NativePlaybackException.fromEvent(
        desktopPlaybackFailure('Failed to initialize a video decoder'),
      );
      expect(PlaybackIssue.needsCodecFallback(error), isTrue);
      players.single.errors.add(error);
      await Future<void>.delayed(Duration.zero);
      expect(swaps, 1);
      expect(players, hasLength(2));
      expect(QualityMemory.nameFor('a'), '720P');
      expect(players.last.calls, contains('create:$good'));
      expect(players.last.createdKeys, ['new-key']);
      expect(session.currentVariant?.name, '1080P');
      expect(session.currentVariant?.keyHex, 'new-key');
      final recovered = players.last;
      recovered.emitFirstFrame();
      await Future<void>.delayed(Duration.zero);
      await session.activate(_series('b'));
      await session.activate(_series('a'));
      expect(session.currentVariant?.url, good);
      expect(players, hasLength(3));
      await session.activate(_series('a'), startEpisodeIndex: 1);
      expect(players.last.calls, contains('create:$failed'));
      expect(players.last.createdKeys, ['old-key']);
      expect(session.currentVariant?.name, '720P');
    },
  );

  group('Windows startup recovery', () {
    const bad = 'https://example.invalid/bad';
    const alt = 'https://example.invalid/other';
    const tier = EpisodeVariant(
      name: '480P',
      url: alt,
      keyHex: 'alternate',
      height: 480,
    );
    const initial = EpisodeSource(bad, 'initial', [tier]);
    late InlineVideoPlayback session;
    final players = <ControlledNativePlayer>[];
    var swaps = 0;
    final error = const NativePlaybackException(
      'decoder',
      errorCode: 4005,
      isVideoDecoderError: true,
    );
    late Future<EpisodeSource> Function() swap;
    late EpisodeSourceCache sources;
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      players.clear();
      swaps = 0;
      swap = () async => initial;
      sources = EpisodeSourceCache(
        loader: (chapter, {required bool prefetch}) async =>
            chapter.itemId == 'a'
            ? initial
            : const EpisodeSource(alt, 'alternate', [tier]),
        codecFallbackLoader: (_) {
          swaps++;
          return swap();
        },
      );
      session = InlineVideoPlayback(
        sources: sources,
        directoryLoader: (id, tab) async => [
          [Chapter(itemId: id, title: id, volumeName: '')],
        ],
        playerFactory: () {
          final player = ControlledNativePlayer(hasFirstFrame: false);
          players.add(player);
          return player;
        },
        historyStore: MemoryReaderStore(),
      );
    });
    tearDown(() async {
      await session.dispose();
      debugDefaultTargetPlatformOverride = null;
    });
    test(
      'old core echoes the failed URL, use an untried variant and cache its key',
      () async {
        await session.activate(_series('a'));
        players.single.errors.add(error);
        await Future<void>.delayed(Duration.zero);
        expect(players.last.calls, contains('create:$alt'));
        expect(players.last.createdKeys, ['alternate']);
        final cached = await sources.request(session.activeEpisode!).future;
        expect(cached.url, alt);
        expect(cached.keyHex, 'alternate');
        expect(swaps, 1);
      },
    );
    test('old core without an alternative stops after one swap', () async {
      swap = () async => const EpisodeSource(bad, 'initial');
      await session.activate(_series('a'));
      players.single.errors.add(error);
      await Future<void>.delayed(Duration.zero);
      expect(swaps, 1);
      expect(players.single.calls.where((c) => c.startsWith('create:')), [
        'create:$bad',
      ]);
      expect(session.error.value, isNotNull);
    });
    for (final dispose in [false, true]) {
      test(
        'late swap cannot replace another episode or revive a disposed player (dispose=$dispose)',
        () async {
          final pending = Completer<EpisodeSource>();
          swap = () => pending.future;
          await session.activate(_series('a'));
          players.single.errors.add(error);
          await Future<void>.delayed(Duration.zero);
          expect(swaps, 1);
          if (dispose) {
            await session.dispose();
          } else {
            await session.activate(_series('b'));
          }
          pending.complete(
            const EpisodeSource('https://example.invalid/stale', 'stale'),
          );
          await Future<void>.delayed(Duration.zero);
          expect(players, hasLength(dispose ? 1 : 2));
          if (!dispose) {
            expect(session.currentVariant?.url, alt);
            expect(session.activeEpisode?.itemId, 'b');
          }
        },
      );
    }
    for (final issue in [
      const NativePlaybackException('network', errorCode: 2001),
      const NativePlaybackException('audio', errorCode: 4005),
      const NativePlaybackException(
        'http',
        errorCode: 4005,
        isVideoDecoderError: true,
        httpStatusCode: 403,
      ),
      error,
    ]) {
      test(
        'no compatibility request for ${issue.message} outside pre-frame video failures',
        () async {
          await session.activate(_series('a'));
          if (issue == error) {
            players.single.emitFirstFrame();
            await Future<void>.delayed(Duration.zero);
          }
          players.single.errors.add(issue);
          await Future<void>.delayed(Duration.zero);
          expect(swaps, 0);
          expect(players, hasLength(issue == error ? 1 : 2));
          expect(players.last.calls, contains('create:$bad'));
        },
      );
    }
  });
}
