import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fqapp/services/drama_preloader.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/drama_cache_preferences.dart';
import 'package:fqapp/services/drama_downloader.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';

const _nativePlayerChannel = MethodChannel('fqapp/native_player');

/// connectivity_plus 的方法通道。测试宿主里不打桩只会拿到 null（读成
/// 「断网」），要复现「插件没注册 / 通道报错」得让它抛。
const _connectivityChannel = MethodChannel(
  'dev.fluttercommunity.plus/connectivity',
);

/// 播放页里「边看边往后缓存」的三个判定：网络形态未知时是否跳过、画质上限
/// 跟的是哪一档、早退之后还能不能补上。
void main() {
  late MemoryDramaDownloadStore store;
  late DramaDownloader downloader;
  late Completer<EpisodeSource> blocked;
  late List<ControlledNativePlayer> players;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DramaCachePreferences.instance.resetForTest();
    QualityMemory.clearForTesting();
    // 目录直接用系统临时目录：下载器一进 _runOnce 就先问目录，测试里不必
    // 真建临时目录，也不会走到真正的取流与网络。
    store = MemoryDramaDownloadStore(videoDirectory: Directory.systemTemp);
    blocked = Completer<EpisodeSource>();
    downloader = DramaDownloader(store: store, resolve: (_) => blocked.future);
    players = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativePlayerChannel, (call) async => null);
  });

  tearDown(() {
    DramaPreloader.network.value = null;
    QualityMemory.clearForTesting();
    DramaCachePreferences.instance.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativePlayerChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_connectivityChannel, null);
  });

  void mockConnectivity(List<String> results) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          _connectivityChannel,
          (call) async => results,
        );
  }

  void mockConnectivityError() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          _connectivityChannel,
          (call) async => throw PlatformException(code: 'unavailable'),
        );
  }

  Future<void> mount(
    WidgetTester tester, {
    required Future<Map<String, dynamic>> Function(Chapter) loader,
  }) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerPage(
          bookId: 'auto-cache-series',
          title: '自动缓存测试',
          eps: [
            for (var number = 1; number <= 6; number++)
              Chapter(itemId: '$number', title: '第 $number 集', volumeName: ''),
          ],
          startIndex: 0,
          shortSeries: true,
          historyStore: MemoryReaderStore(),
          danmakuFetcher: (_) async => const PlayletCommentPage(),
          contentLoader: loader,
          playerFactory: () {
            final player = ControlledNativePlayer(hasFirstFrame: true);
            players.add(player);
            return player;
          },
          store: store,
          downloader: downloader,
        ),
      ),
    );
    await _flush(tester);
  }

  testWidgets('更改默认清晰度替换预加载的下一集，当前集不断播', (tester) async {
    mockConnectivity(['wifi']);
    final prefs = DramaCachePreferences.instance;
    await prefs.load();
    await prefs.setAhead(0);
    await QualityMemory.setPreference(DramaPlaybackQuality.p720);
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _nativePlayerChannel,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    await mount(
      tester,
      loader: (chapter) async => {
        ..._source(chapter.itemId),
        'variants': [
          for (final height in [1080, 720])
            {
              'name': '${height}P',
              'url': 'https://example.invalid/${chapter.itemId}-$height.mp4',
              'key_hex': 'key-$height',
              'quality_height': height,
            },
        ],
      },
    );
    await tester.pump(const Duration(milliseconds: 800));
    await _flush(tester);
    final next = calls.where(
      (c) => c.method == 'preloadDrama' && c.arguments['itemId'] == '2',
    );
    expect(next.single.arguments['cdnUrl'], endsWith('2-720.mp4'));
    await QualityMemory.setPreference(DramaPlaybackQuality.highest);
    await tester.pump(const Duration(milliseconds: 800));
    await _flush(tester);
    expect(next.last.arguments['cdnUrl'], endsWith('2-1080.mp4'));
    expect(next.last.arguments['keyHex'], 'key-1080');
    expect(players.single.calls.first, endsWith('1-720.mp4'));
    players.single.emitCompleted();
    await _flush(tester);
    expect(players.last.calls.first, endsWith('2-1080.mp4'));
    expect(downloader.value, isEmpty);
  });

  testWidgets('Android 短剧按顺序预取两档媒体与第三集地址，切集复用', (tester) async {
    mockConnectivity(['wifi']);
    final prefs = DramaCachePreferences.instance;
    await prefs.load();
    await prefs.setAhead(0);
    final requests = <String>[];
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativePlayerChannel, (call) async {
          calls.add(call);
          return null;
        });
    await mount(
      tester,
      loader: (chapter) async {
        requests.add(chapter.itemId);
        return _source(chapter.itemId);
      },
    );
    expect(requests, ['1']);
    await tester.pump(const Duration(milliseconds: 800));
    await _flush(tester);
    expect(players, hasLength(1));
    expect(requests, ['1', '2', '3', '4']);
    final media = calls.where((c) => c.method == 'preloadDrama');
    expect(media.map((c) => c.arguments['itemId']), ['2', '3']);
    expect(media.map((c) => c.arguments['offset']), [1, 2]);
    players.single.emitCompleted();
    await _flush(tester);
    expect(players, hasLength(2));
    expect(players.last.preloadOwner, media.first.arguments['owner']);
    expect(requests.where((id) => id == '2'), hasLength(1));
    await prefs.setPreload(false);
    await tester.pump(const Duration(seconds: 2));
    expect(media, hasLength(2));
    expect(
      calls
          .lastWhere((c) => c.method == 'retainDramaPreloads')
          .arguments['keep'],
      isEmpty,
    );
    expect(downloader.value, isEmpty);
  });

  testWidgets('移动网络默认不预加载，手动允许后仍不自动下载整集，切换网络保留媒体，断网释放', (tester) async {
    mockConnectivity(['mobile']);
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativePlayerChannel, (call) async {
          calls.add(call);
          return null;
        });
    final requests = <String>[];
    await mount(
      tester,
      loader: (chapter) async {
        requests.add(chapter.itemId);
        return _source(chapter.itemId);
      },
    );
    await tester.pump(const Duration(seconds: 2));
    await _flush(tester);
    final media = calls.where((c) => c.method == 'preloadDrama');
    expect(media, isEmpty);
    expect(requests, ['1']);
    await DramaCachePreferences.instance.setPreloadWifiOnly(false);
    await tester.pump(const Duration(seconds: 1));
    await _flush(tester);
    expect(media.map((c) => c.arguments['itemId']), ['2', '3']);
    expect(requests, ['1', '2', '3', '4']);
    expect(downloader.value, isEmpty);

    DramaPreloader.network.value = [ConnectivityResult.wifi];
    await tester.pump(const Duration(seconds: 1));
    DramaPreloader.network.value = [ConnectivityResult.mobile];
    await tester.pump(const Duration(seconds: 1));
    expect(media, hasLength(2));
    expect(calls.where((c) => c.method == 'retainDramaPreloads'), isEmpty);

    DramaPreloader.network.value = [ConnectivityResult.none];
    expect(calls.last.method, 'retainDramaPreloads');
    expect(calls.last.arguments['keep'], isEmpty);
    DramaPreloader.network.value = [ConnectivityResult.mobile];
    await tester.pump(const Duration(seconds: 1));
    expect(media, hasLength(4));
    expect(requests, ['1', '2', '3', '4']);
  });

  testWidgets('默认 Wi-Fi 的整集下载计划与短时预加载不会重复取流', (tester) async {
    mockConnectivity(['wifi']);
    final requests = <String>[];
    await mount(
      tester,
      loader: (episode) async {
        requests.add(episode.itemId);
        return _source(episode.itemId);
      },
    );
    await tester.pump(const Duration(seconds: 1));
    expect(requests, ['1']);
    await tester.pump(const Duration(seconds: 2));
    await _flush(tester);
    expect(downloader.value.map((task) => task.itemId), contains('2'));
    expect(requests, ['1']);
  });

  testWidgets('等待整集入队时 Wi-Fi 切换到移动网络，恢复片头预取', (tester) async {
    await DramaCachePreferences.instance.setPreloadWifiOnly(false);
    mockConnectivity(['wifi']);
    final requests = <String>[];
    await mount(
      tester,
      loader: (episode) async {
        requests.add(episode.itemId);
        return _source(episode.itemId);
      },
    );
    await tester.pump(const Duration(seconds: 1));
    expect(requests, ['1']);
    mockConnectivity(['mobile']);
    DramaPreloader.network.value = [ConnectivityResult.mobile];
    await tester.pump(const Duration(seconds: 2));
    await _flush(tester);
    expect(downloader.value, isEmpty);
    expect(requests, ['1', '2', '3', '4']);
  });

  testWidgets('弱网多次缓冲后复用已完成的媒体', (tester) async {
    await DramaCachePreferences.instance.setPreloadWifiOnly(false);
    mockConnectivity(['mobile']);
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativePlayerChannel, (call) async {
          calls.add(call);
          return null;
        });
    await mount(tester, loader: (episode) async => _source(episode.itemId));
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 3; i++) {
      players.single.emitBuffering(true);
      await tester.pump();
      players.single.emitBuffering(false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
    }
    expect(calls.where((c) => c.method == 'preloadDrama'), hasLength(2));
    expect(calls.where((c) => c.method == 'retainDramaPreloads'), isEmpty);
  });

  testWidgets('三分钟长集片尾仅续期一次下一集，后续切集直接命中', (tester) async {
    await DramaCachePreferences.instance.setPreloadWifiOnly(false);
    DramaPreloader.network.value = [ConnectivityResult.mobile];
    var now = Duration.zero;
    var requests = 0;
    final sources = EpisodeSourceCache(
      now: () => now,
      loader: (episode, {required bool prefetch}) async =>
          EpisodeSource('https://example.invalid/${++requests}.mp4'),
    );
    final episode = Chapter(itemId: 'next', title: '下一集', volumeName: '');
    final preload = DramaPreloader(sources);
    addTearDown(preload.dispose);
    addTearDown(sources.dispose);
    preload.start(
      (offset, _) async =>
          offset == 1 ? (series: 's', episode: episode, startMs: 0) : null,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(requests, 1);
    now = const Duration(seconds: 150);
    preload.refreshNext('next', const Duration(seconds: 30));
    await tester.pump();
    preload.refreshNext('next', const Duration(seconds: 25));
    await tester.pump();
    expect(requests, 2);
    now = const Duration(minutes: 3);
    expect((await sources.request(episode).future).url, endsWith('/2.mp4'));
    expect(requests, 2);
  });

  testWidgets('测不出网络形态时不动自动缓存', (tester) async {
    // 平台通道报错时 currentConnectivity() 报「在线且不计费」——那是给
    // 手动下载入口的（不能把入口误关死）。自动缓存没有流量确认兜底，
    // 一集几十 MB，这里必须按「不是 Wi-Fi」跳过，而不是跟着 fail-open 走。
    mockConnectivityError();
    await mount(tester, loader: (chapter) async => _source(chapter.itemId));
    expect(players, hasLength(1), reason: '起播本身不受影响');

    await tester.pump(const Duration(seconds: 2));
    await _flush(tester);

    expect(downloader.value, isEmpty);
  });

  testWidgets('网络未知时早退不会锁死这一集，Wi-Fi 恢复后还能补上', (tester) async {
    mockConnectivityError();
    await mount(tester, loader: (chapter) async => _source(chapter.itemId));
    await tester.pump(const Duration(seconds: 2));
    await _flush(tester);
    expect(downloader.value, isEmpty);

    // 回到 Wi-Fi 后再出一次首帧（重试/换流都会再触发），这一集必须还能排。
    mockConnectivity(['wifi']);
    players.single.emitFirstFrame();
    await _flush(tester);
    await tester.pump(const Duration(seconds: 2));
    await _flush(tester);

    expect(downloader.value, isNotEmpty, reason: '早退的那一次不该把这一集永久记成「已排过」');
    expect(downloader.value.first.auto, isTrue);
  });

  for (final manual in [false, true]) {
    testWidgets('自动缓存的画质上限跟选中那一档，不是列表里第一条 (播放中手选=$manual)', (tester) async {
      // 上游偶尔把两个画质名指向同一条流（同 url、不同高度）。按 url 反查
      // 只会拿到第一条 1080，而实际在播的是选中的 720。
      if (manual) {
        await QualityMemory.setPreference(DramaPlaybackQuality.p1080);
      } else {
        QualityMemory.remember('auto-cache-series', '720P');
      }
      mockConnectivity(['wifi']);
      await mount(
        tester,
        loader: (chapter) async => {
          'video_url': 'https://example.invalid/${chapter.itemId}-shared.mp4',
          'key_hex': '',
          'variants': [
            {
              'name': '1080P',
              'url': 'https://example.invalid/${chapter.itemId}-shared.mp4',
              'key_hex': '',
              'height': 1080,
              'quality_height': 1080,
            },
            {
              'name': '720P',
              'url': 'https://example.invalid/${chapter.itemId}-shared.mp4',
              'key_hex': '',
              'height': 720,
              'quality_height': 720,
            },
          ],
        },
      );
      if (manual) {
        final chrome = tester.widget<VideoPlayerChrome>(
          find.byType(VideoPlayerChrome),
        );
        chrome.onQualitySelected!(chrome.qualityVariants.last);
        await _flush(tester);
        expect(QualityMemory.nameFor('auto-cache-series'), '720P');
      }
      await tester.pump(const Duration(seconds: 2));
      await _flush(tester);

      expect(players.single.calls.first, contains('-shared.mp4'));
      expect(downloader.value, isNotEmpty);
      expect(downloader.value.first.maxHeight, 720);
    });
  }

  testWidgets('播上游默认流时按解码高度封顶，而不是取最高档', (tester) async {
    // 没选过档时上游把 `video_url` 绑到哪一档客户端并不知道，靠 url 认不出
    // 任何一档，以前会因此退回 null = 取最高档。解码完就有答案了，以实际
    // 解码高度封顶。
    mockConnectivity(['wifi']);
    await mount(
      tester,
      loader: (chapter) async => {
        'video_url': 'https://example.invalid/${chapter.itemId}.mp4',
        'key_hex': '',
        'variants': [
          {
            'name': '1080P',
            'url': 'https://example.invalid/${chapter.itemId}-1080.mp4',
            'key_hex': '',
            'height': 1080,
          },
        ],
      },
    );
    players.single.height = 480;
    await tester.pump(const Duration(seconds: 2));
    await _flush(tester);

    expect(downloader.value, isNotEmpty);
    expect(downloader.value.first.maxHeight, 480);
  });
}

Map<String, dynamic> _source(String id) => {
  'video_url': 'https://example.invalid/$id.mp4',
};

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}
