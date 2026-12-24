import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

void main() {
  for (final status in [0, 1]) {
    testWidgets(status == 0 ? '连载中不应提示本季已播完' : '退出播放页后应撤销选季续播提示', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const channel = MethodChannel('fqapp/native_player');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final player = ControlledNativePlayer(hasFirstFrame: true);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('首页')),
        ),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage(
            bookId: '11',
            title: '作品',
            kind: 'video',
            shortSeries: true,
            startIndex: 0,
            eps: [Chapter(itemId: '1', title: '第一集', volumeName: '')],
            historyStore: ControlledReaderStore(),
            initialSeriesDetail: SeriesDetail(
              title: '作品',
              seriesId: '11',
              relatedAlbumId: '7',
              status: status,
              episodeCount: 1,
            ),
            contentLoader: (_) async => {
              'video_url': 'https://example.test/video.mp4',
            },
            hotCommentsLoader: (_, _) async => const PlayletCommentPage(),
            danmakuFetcher: (_) async => const PlayletCommentPage(),
            playerFactory: () => player,
          ),
        ),
      );
      try {
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 500));
        expect(player.isPlaying, isTrue);
        player.emitCompleted();
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 350));
        if (status == 1) {
          expect(find.text('本季已播完'), findsOneWidget);
          navigator.currentState!.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 6));
          await _flush(tester);
          expect(find.text('首页'), findsOneWidget);
        }
        expect(find.text('本季已播完'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await _flush(tester);
      }
    });
  }

  testWidgets(
    'fullscreen backup follows network errors and preserves same-tier metadata',
    (tester) async {
      const channel = MethodChannel('fqapp/native_player');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      SharedPreferences.setMockInitialValues({});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const primary = 'https://primary.example.test/first';
      const backup = 'https://other.example.test/second';
      var requests = 0;
      final players = <ControlledNativePlayer>[];
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerPage(
            bookId: 'net',
            title: '季',
            eps: [Chapter(itemId: '1', title: '第一集', volumeName: '')],
            startIndex: 0,
            historyStore: ControlledReaderStore(),
            contentLoader: (_) async {
              requests++;
              return {
                'video_url': primary,
                'key_hex': 'k',
                'variants': [
                  {
                    'name': '720P',
                    'url': primary,
                    'key_hex': 'k',
                    'height': 720,
                    'backup_urls': [backup],
                  },
                ],
              };
            },
            playerFactory: () {
              final player = ControlledNativePlayer(hasFirstFrame: false);
              players.add(player);
              return player;
            },
          ),
        ),
      );
      await _flush(tester);
      players.single.errors.add(
        const NativePlaybackException('network', errorCode: 2001),
      );
      await _flush(tester);
      expect(players, hasLength(2));
      expect(players.last.calls, contains('create:$backup'));
      expect(players.last.createdKeys, ['k']);
      expect(requests, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await _flush(tester);
    },
  );

  for (final secondFailure in [false, true]) {
    testWidgets(
      'Windows playback page respects decoder retry, second failure=$secondFailure',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          SharedPreferences.setMockInitialValues({});
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('fqapp/native_player'),
                (call) async => null,
              );
          await tester.binding.setSurfaceSize(const Size(1280, 800));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          QualityMemory.remember('mixed', '720P');
          const failed = 'https://example.invalid/hevc720.mp4';
          const good = 'https://example.invalid/avc1080.mp4';
          const third = 'https://example.invalid/other480.mp4';
          final players = <ControlledNativePlayer>[];
          var requests = 0;
          await tester.pumpWidget(
            MaterialApp(
              home: PlayerPage(
                bookId: 'mixed',
                title: '兼容流选择',
                eps: [Chapter(itemId: '1', title: '第1集', volumeName: '')],
                startIndex: 0,
                historyStore: ControlledReaderStore(),
                contentLoader: (_) async {
                  final retry = ++requests == 2;
                  return {
                    'video_url': retry ? good : failed,
                    'key_hex': retry ? 'avc-key' : 'hevc-key',
                    'variants': [
                      if (retry)
                        {
                          'name': '1080P',
                          'url': good,
                          'height': 1080,
                          'key_hex': 'avc-key',
                        },
                      {
                        'name': '720P',
                        'url': failed,
                        'height': 720,
                        'key_hex': 'hevc-key',
                      },
                      {
                        'name': '480P',
                        'url': third,
                        'height': 480,
                        'key_hex': 'third-key',
                      },
                    ],
                  };
                },
                playerFactory: () {
                  final player = ControlledNativePlayer(hasFirstFrame: false);
                  players.add(player);
                  return player;
                },
              ),
            ),
          );
          await _flush(tester);
          expect(players.single.calls, contains('create:$failed'));
          players.single.errors.add(
            NativePlaybackException.fromEvent(
              desktopPlaybackFailure('Failed to initialize a video decoder'),
            ),
          );
          await _flush(tester);
          expect(requests, 2);
          expect(players, hasLength(2));
          expect(QualityMemory.nameFor('mixed'), '720P');
          expect(players.last.calls, contains('create:$good'));
          expect(players.last.createdKeys, ['avc-key']);
          if (secondFailure) {
            final error = NativePlaybackException.fromEvent(
              desktopPlaybackFailure('Failed to initialize a video decoder'),
            );
            players.last.errors.add(error);
            players.last.errors.add(error);
            await _flush(tester);
            expect(players, hasLength(3));
            expect(players.last.calls, contains('create:$third'));
            expect(players.last.createdKeys, ['third-key']);
            players.last.errors.add(error);
            await _flush(tester);
            expect(requests, 3);
            expect(players, hasLength(3));
            expect(QualityMemory.nameFor('mixed'), '720P');
            await tester.tap(find.widgetWithText(OutlinedButton, '重试'));
            // Let the playback surface's double-tap recognizer settle.
            await tester.pump(const Duration(milliseconds: 350));
            await _flush(tester);
            expect(players, hasLength(4));
            expect(players.last.calls, contains('create:$failed'));
            expect(players.last.createdKeys, ['hevc-key']);
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await _flush(tester);
          await tester.binding.setSurfaceSize(null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('fqapp/native_player'),
                null,
              );
          QualityMemory.clearForTesting();
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}
