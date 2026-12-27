import 'package:fqapp/services/narration_roles.dart';
import 'dart:async';
import 'dart:io';

import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/audio_bookmark_store.dart';
import 'package:fqapp/services/api_client.dart' show ApiException;
import 'package:fqapp/services/listening_options.dart';
import 'package:fqapp/services/audio_frame_match.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/ios_audio_session.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/widgets/audio/audio_control_rows.dart';

import 'support/controlled_player.dart';

void main() {
  testWidgets('倍速拖动按实际起点记录听点', (tester) async {
    final history = ControlledReaderStore();
    final player = ControlledNativePlayer();
    await _mount(tester, player: player, history: history, initialRate: 2);
    player.emitPosition(const Duration(seconds: 34));
    await _flush(tester);
    final row = tester.widget<AudioTimeSeekRow>(find.byType(AudioTimeSeekRow));
    row.onChanged!(12000);
    row.onChangeEnd!(12000);
    await _flush(tester);
    expect(
      history.writes.where((e) => e['seekFrom'] == 34).single['position'],
      12,
    );
  });
  testWidgets('撤销片尾跳过不能唤醒已暂停的播放', (tester) async {
    final first = _NativeEndingPlayer();
    await AudioPreferences.instance.setSkipOutroSeconds('boundary-book', 12);
    await _mount(tester, player: first);
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    expect(first.isPlaying, isFalse);
    await first.seek(const Duration(seconds: 109));
    await _flush(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('撤销'));
    await _flush(tester);
    expect(
      first.isPlaying,
      isFalse,
      reason: 'paused user must not hear audio on undo',
    );
  });
  testWidgets('冷启动回退到零时不再跳过固定片头', (tester) async {
    final first = _NativeEndingPlayer();
    await AudioPreferences.instance.setSkipIntroSeconds('boundary-book', 30);
    final options = ListeningOptions()..rewind = 15;
    await options.save('boundary-book');
    await _mount(
      tester,
      player: first,
      history: ControlledReaderStore(
        entry: {
          'id': 'boundary-book',
          'kind': 'audio',
          'chapterId': '1',
          'position': 10.0,
          'duration': 120.0,
          'time': DateTime.now()
              .subtract(const Duration(minutes: 6))
              .millisecondsSinceEpoch,
        },
      ),
    );
    await _flush(tester);
    expect(
      first.position,
      Duration.zero,
      reason: 'rewind must not move forward',
    );
  });
  test('扩展汉字不影响跨章别名和角色导入', () async {
    SharedPreferences.setMockInitialValues({});
    final roles = NarrationRoles('abc', 'one', '“你好”', null);
    roles.setIdentity('小马', '马哥', '男声');
    roles.manual[0] = '𠮷' * 13;
    roles.voices['𠮷' * 13] = 'voice';
    await roles.save();
    final next = NarrationRoles('abc', 'two', '“你好”', null);
    await next.load();
    expect(next.aliases['马哥'], '小马');
    expect(next.remembered, contains('𠮷' * 13));
    next.importCast(roles.exportCast(), {'voice'});
    expect(next.voices['𠮷' * 13], 'voice');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'tts_profiles_v1_abc',
      '{"names":["小马",12],"aliases":{"马哥":"小马","坏行":42},"profiles":{}}',
    );
    final recovered = NarrationRoles('abc', 'three', '', null);
    await recovered.load();
    expect(recovered.aliases, {'马哥': '小马'});
  });
  testWidgets('显示字幕提前不能扩大 AI 已听范围', (tester) async {
    await AudioPreferences.instance.saveBookPlayback(
      'boundary-book',
      subtitleDelay: -10000,
    );
    final player = ControlledNativePlayer();
    await _mount(
      tester,
      player: player,
      subtitleLoader: (_, _) async => const SubtitleTrack([
        SubtitleCue(startMs: 12000, text: '第一句'),
        SubtitleCue(startMs: 14000, text: '第二句'),
        SubtitleCue(startMs: 16000, text: '第三句'),
      ]),
    );
    for (final n in [1, 2, 3, 4]) {
      player.emitPosition(Duration(seconds: n));
      await _flush(tester);
    }
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('AI 听书回顾'));
    await tester.tap(find.text('AI 听书回顾'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本章摘要'));
    await tester.pumpAndSettle();
    expect(find.text('发送并生成'), findsNothing, reason: 'no line heard yet');
  });

  test('无字幕章节只匹配两端连续相同的音频帧', () async {
    final folder = await Directory.systemTemp.createTemp('repeat-test-');
    addTearDown(() => folder.delete(recursive: true));
    Future<String> make(int offset) async {
      final f = File('${folder.path}/$offset.mp3');
      final out = f.openWrite();
      for (var i = 0; i < 2400; i++) {
        final v = i < 160 || i >= 2240 ? i : i + offset;
        out.add([255, 251, 144, 0, ...List.filled(413, v % 251)]);
      }
      await out.close();
      return f.path;
    }

    final a = await make(1), b = await make(2);
    final points = await matchLocalAudio(a, b, const Duration(seconds: 63));
    expect(points.introSeconds, 4);
    expect(points.outroSeconds, 4);
    expect(
      (await matchLocalAudio(a, a, const Duration(seconds: 63))).isActive,
      isFalse,
    );
  });
  const fixture = String.fromEnvironment('REPEAT_FIXTURE');
  if (fixture.isNotEmpty) {
    test('检测真实 MP3 文件中的片头片尾', () async {
      final result = await matchLocalAudio(
        '$fixture/chap730.mp3',
        '$fixture/chap810.mp3',
        const Duration(seconds: 72),
      );
      expect(result.introSeconds, 6);
      expect(result.outroSeconds, 6);
    });
  }
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    ListeningSession.instance.clear();
  });

  testWidgets('锁屏回拖后确认 AI 回顾不会送出旧字幕', (tester) async {
    const channel = MethodChannel('fqapp/native_player');
    final messenger = tester.binding.defaultBinaryMessenger;
    final updates = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'startListenForeground') {
        updates.add(call.arguments as Map);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final player = ControlledNativePlayer();
    await _mount(
      tester,
      player: player,
      subtitleLoader: (_, _) async => const SubtitleTrack([
        SubtitleCue(startMs: 0, text: '第一句'),
        SubtitleCue(startMs: 1000, text: '第二句'),
        SubtitleCue(startMs: 2000, text: '第三句'),
      ]),
    );
    final active = updates.last;
    player.emitPosition(Duration.zero);
    player.emitPosition(const Duration(seconds: 2));
    await _flush(tester);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('AI 听书回顾'));
    await tester.tap(find.text('AI 听书回顾'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本章摘要'));
    await tester.pumpAndSettle();
    expect(find.text('发送并生成'), findsOneWidget);
    await PlatformChannels.notify(channel.name, 'onNotificationAction', {
      'action': 'seekTo',
      'owner': active['owner'],
      'chapterId': active['chapterId'],
      'positionMs': 0,
    });
    await _flush(tester);
    await tester.tap(find.text('发送并生成'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未发送字幕'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('连播备用音色跳过失败和缺失项，依序找到可用音色', (tester) async {
    final options = ListeningOptions()..backupTone = true;
    await options.save('boundary-book');
    final first = _NativeEndingPlayer();
    final failed = ControlledNativePlayer();
    final attempted = <String>[];
    await _mount(
      tester,
      player: first,
      secondPlayer: failed,
      voices: const [
        AudioVoice(id: '11', label: '甲'),
        AudioVoice(id: '22', label: '乙'),
        AudioVoice(id: '33', label: '丙'),
      ],
      loader: (itemId, {toneId}) async {
        if (itemId == '1') return _source(itemId);
        attempted.add(toneId!);
        if (toneId == '0' || toneId == '22') {
          throw const ApiException('NO_THIS_TONE');
        }
        return AudioSource(
          itemId: itemId,
          url: 'https://cdn.example/$toneId.mp3',
          toneId: toneId,
        );
      },
    );
    first.endPlayback();
    await _flush(tester);
    expect(attempted, ['0', '11']);
    failed.errors.add(StateError('decoder failed'));
    await _flush(tester);
    await _flush(tester);
    expect(attempted, ['0', '11', '22', '33']);
    expect(ListeningSession.instance.playing, isTrue);
  });

  testWidgets(
    'Android audiobook lock-screen seek updates the paused chapter at its saved speed',
    (tester) async {
      const channel = MethodChannel('fqapp/native_player');
      final messenger = tester.binding.defaultBinaryMessenger;
      final updates = <Map>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startListenForeground') {
          updates.add(call.arguments as Map);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final player = ControlledNativePlayer();
      await _mount(tester, player: player, savedRate: 1.5);
      player.emitDuration(const Duration(minutes: 10));
      await _flush(tester);
      final active = updates.last;
      expect(active['playing'], isTrue);
      expect(active['durationMs'], 600000);
      expect(active['seekSupported'], isTrue);
      await PlatformChannels.notify(channel.name, 'onNotificationAction', {
        'action': 'pause',
      });
      await _flush(tester);
      expect(updates.last['playing'], isFalse);
      await PlatformChannels.notify(channel.name, 'onNotificationAction', {
        'action': 'seekTo',
        'owner': active['owner'],
        'chapterId': active['chapterId'],
        'positionMs': 180000,
      });
      await _flush(tester);
      expect(player.calls, contains('seek:180000ms'));
      expect(updates.last['episode'], '第一章');
      expect(updates.last['positionMs'], 180000);
      expect(updates.last['speed'], 1.5);
      expect(updates.last['playing'], isFalse);
      // A second media page took the controls and then closed. Resume the
      // existing book from its own UI, without constructing a new controller.
      final other = NativePlayer.allocateRemoteOwner();
      NativePlayer.setRemoteCommandHandler(owner: other);
      NativePlayer.clearRemoteCommandHandler(owner: other);
      updates.clear();
      await tester.tap(find.byKey(const Key('audio_play')));
      await _flush(tester);
      expect(player.isPlaying, isTrue);
      expect(NativePlayer.ownsRemoteOwner(active['owner'] as String), isTrue);
      expect(updates.last['playing'], isTrue);
      expect(updates.last['owner'], active['owner']);
      await PlatformChannels.notify(channel.name, 'onNotificationAction', {
        'action': 'pause',
      });
      await _flush(tester);
      expect(player.isPlaying, isFalse);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('fine adjustments preserve the offset of a saved rate', (
    tester,
  ) async {
    final player = ControlledNativePlayer();
    await _mount(tester, player: player, savedRate: 1.23);
    await tester.tap(find.byKey(const ValueKey('audio-speed')));
    await tester.pumpAndSettle();
    expect(player.rate, 1.23);
    expect(find.text('1.23×'), findsOneWidget);
    for (final step in [
      ('加快', 1.28),
      ('减慢', 1.23),
      ('减慢', 1.18),
      ('加快', 1.23),
    ]) {
      await tester.tap(find.byTooltip('${step.$1} 0.05 倍'));
      await tester.pumpAndSettle();
      expect(player.rate, step.$2);
    }
    await tester.tap(find.text('原速'));
    await tester.pumpAndSettle();
    expect(player.rate, 1);
  });

  for (final action in [null, 'pause', 'playPause']) {
    testWidgets(
      'Android keeps the session buffering between chapters, action=$action',
      (tester) async {
        const channel = MethodChannel('fqapp/native_player');
        final messenger = tester.binding.defaultBinaryMessenger;
        final updates = <Map>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'startListenForeground') {
            updates.add(call.arguments as Map);
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final first = _NativeEndingPlayer();
        final second = _NativeEndingPlayer();
        final next = Completer<AudioSource>();
        await _mount(
          tester,
          player: first,
          secondPlayer: second,
          nextSource: next.future,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _flush(tester);
        updates.clear();
        first.endPlayback();
        await _flush(tester);
        await tester.pump(const Duration(seconds: 5));
        expect(updates, isNotEmpty);
        expect(
          updates.map((update) => update['playWhenReady']),
          everyElement(true),
        );
        expect(updates.last['playing'], isFalse);
        expect(updates.last['seekSupported'], isFalse);
        if (action != null) {
          await PlatformChannels.notify(channel.name, 'onNotificationAction', {
            'action': action,
          });
          await _flush(tester);
          expect(updates.last['playWhenReady'], isFalse);
        }
        next.complete(_source('2'));
        await _flush(tester);
        expect(
          second.calls.where((call) => call == 'play'),
          hasLength(action == null ? 1 : 0),
        );
        expect(updates.last['chapterId'], '2');
        expect(updates.last['playWhenReady'], action == null);
        expect(updates.last['seekSupported'], isTrue);
        if (action == null) {
          second.endPlayback();
          await _flush(tester);
          expect(updates.last['playWhenReady'], isFalse);
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets('永久失焦后一次点击即可恢复，拔耳机后不自动播放', (tester) async {
    final player = ControlledNativePlayer();
    await _mount(tester, player: player);
    player.onAudioFocusLost!();
    await _flush(tester);
    expect(player.isPlaying, isFalse);
    await tester.tap(find.byKey(const Key('audio_play')));
    await _flush(tester);
    expect(player.isPlaying, isTrue);
    await PlatformChannels.notify(
      'fqapp/native_player',
      'onAudioBecomingNoisy',
      null,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _flush(tester);
    expect(player.isPlaying, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('iOS 后台换章时来电，仅在未手动暂停时恢复', (tester) async {
    const session = MethodChannel('fqapp/audio_session');
    const events = MethodChannel('fqapp/audio_session/events');
    const native = MethodChannel('fqapp/native_player');
    final messenger = tester.binding.defaultBinaryMessenger;
    final updates = <Map>[];
    Map identity = {};
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(session, (call) async {
      if (call.method == 'claim' || call.method == 'cancelInterruption') {
        identity = call.arguments as Map;
      }
      return call.method == 'beginBackgroundWindow' ? 1 : null;
    });
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'startListenForeground') {
        updates.add(call.arguments as Map);
      }
      return null;
    });
    addTearDown(() {
      for (final channel in [session, events, native]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    // iOS 事件通道在应用生命周期内仅注册一次，两次换章使用同一个 messenger。
    for (final manualPause in [false, true]) {
      final player = _NativeEndingPlayer();
      final next = Completer<AudioSource>();
      await _mount(tester, player: player, nextSource: next.future);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      player.endPlayback();
      await _flush(tester);
      expect(updates.last['playWhenReady'], true);
      expect(updates.last['playing'], false);
      expect(updates.last['seekSupported'], false);
      final original = identity;
      Future<void> send(String action, {String? chapter}) async {
        await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            ...original,
            'action': action,
            if (chapter != null) ...{'chapterId': chapter, 'positionMs': 12000},
          }),
          (_) {},
        );
        await _flush(tester);
      }

      await send('interruptionPause');
      expect(updates.last['playWhenReady'], false);
      if (manualPause) await send('pause');
      await send('interruptionResume');
      next.complete(_source('2'));
      await _flush(tester);
      expect(player.calls, contains('reopen'));
      expect(player.isPlaying, !manualPause);
      expect(updates.last['chapterId'], '2');
      expect(updates.last['seekSupported'], true);
      await IosAudioSession.update(
        owner: original['owner'] as String,
        title: '听书',
        episode: '第二章',
        chapterId: '2',
        playing: !manualPause,
        positionMs: 0,
        durationMs: 120000,
        rate: 1,
        hasPrev: true,
        hasNext: false,
      );
      await send('seek', chapter: '1');
      expect(player.calls, isNot(contains('seek:12000ms')));
      await send('seek', chapter: '2');
      expect(player.calls, contains('seek:12000ms'));
      expect(player.isPlaying, !manualPause);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
      await _flush(tester);
    }

    // Foreground handoff uses a new decoder, unlike background reopen. Route
    // changes and interruptions must still reach the controller while it
    // waits for the next chapter's source and has no active decoder.
    for (final headphonesRemoved in [false, true]) {
      final first = _NativeEndingPlayer();
      final second = _NativeEndingPlayer();
      final next = Completer<AudioSource>();
      await _mount(
        tester,
        player: first,
        secondPlayer: second,
        nextSource: next.future,
      );
      final original = Map.of(identity);
      first.endPlayback();
      await _flush(tester);
      expect(first.calls, contains('pauseForHandoff'));
      expect(first.disposed, isTrue);
      expect(identity['intent'], original['intent']);
      expect(updates.last['playWhenReady'], isTrue);
      expect(updates.last['seekSupported'], isFalse);

      Future<void> send(String action) async {
        await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            ...original,
            'action': action,
          }),
          (_) {},
        );
        await _flush(tester);
      }

      await send(headphonesRemoved ? 'pause' : 'interruptionPause');
      expect(updates.last['playWhenReady'], isFalse);
      if (!headphonesRemoved) await send('interruptionResume');
      next.complete(_source('2'));
      await _flush(tester);
      expect(second.isPlaying, !headphonesRemoved);
      expect(updates.last['chapterId'], '2');
      expect(updates.last['playWhenReady'], !headphonesRemoved);
      await tester.pumpWidget(const SizedBox.shrink());
      await _flush(tester);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('自动切章开始播放后仍可撤销片尾跳过', (tester) async {
    final first = _NativeEndingPlayer();
    final second = _NativeEndingPlayer();
    final requests = <String>[];
    await AudioPreferences.instance.setSkipOutroSeconds('boundary-book', 12);
    await _mount(
      tester,
      player: first,
      secondPlayer: second,
      sourceRequests: requests,
    );
    first.emitPosition(const Duration(seconds: 109));
    await _flush(tester);
    await _flush(tester);
    second.emitPosition(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 400));
    expect(requests.last, '2');
    await tester.tap(find.text('撤销'));
    await _flush(tester);
    await _flush(tester);
    expect(requests.last, '1');
  });

  for (final smart in [true, false]) {
    testWidgets('同音色连续两章只在启用时跳过重复首尾 smart=$smart', (tester) async {
      final first = _NativeEndingPlayer();
      final next = _NativeEndingPlayer();
      await AudioPreferences.instance.saveBookPlayback(
        'boundary-book',
        smartSkip: smart,
      );
      await _mount(
        tester,
        player: first,
        secondPlayer: next,
        subtitleLoader: (item, _) async => SubtitleTrack([
          const SubtitleCue(startMs: 0, text: '欢迎收听长篇有声小说'),
          const SubtitleCue(startMs: 5000, text: '本节目由听书工作室制作'),
          SubtitleCue(startMs: 10000, text: '第$item章正文'),
          const SubtitleCue(startMs: 108000, text: '今天的故事就讲到这里'),
          const SubtitleCue(startMs: 114000, text: '感谢您的收听明天再见'),
        ]),
      );
      await _flush(tester);
      first.endPlayback();
      await _flush(tester);
      await _flush(tester);
      next.emitPosition(const Duration(milliseconds: 500));
      await _flush(tester);
      expect(next.calls.contains('seek:10000ms'), smart);
      if (smart) {
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('撤销'));
        await _flush(tester);
        expect(next.calls, contains('seek:500ms'));
      }
      next.emitPosition(const Duration(seconds: 109));
      await _flush(tester);
      expect(next.isPlaying, !smart);
    });
  }

  for (final bookmark in [false, true]) {
    testWidgets('字幕迟到时跨章书签=$bookmark 主动拖到片尾仍继续播放，拖回正文恢复智能跳过', (tester) async {
      final first = _NativeEndingPlayer();
      final next = _NativeEndingPlayer();
      final delayed = Completer<SubtitleTrack>();
      SubtitleTrack track(String item) => SubtitleTrack([
        const SubtitleCue(startMs: 0, text: '欢迎收听长篇有声小说'),
        const SubtitleCue(startMs: 5000, text: '本节目由听书工作室制作'),
        SubtitleCue(startMs: 10000, text: '第$item章正文'),
        const SubtitleCue(startMs: 108000, text: '今天的故事就讲到这里'),
        const SubtitleCue(startMs: 114000, text: '感谢您的收听明天再见'),
      ]);
      addTearDown(() {
        if (!delayed.isCompleted) delayed.complete(track('2'));
      });
      await AudioPreferences.instance.saveBookPlayback(
        'boundary-book',
        smartSkip: true,
      );
      await _mount(
        tester,
        player: first,
        secondPlayer: next,
        subtitleLoader: (item, _) async =>
            item == '1' ? track(item) : delayed.future,
      );
      await _flush(tester);
      if (bookmark) {
        await Hive.openBox<dynamic>(
          AudioBookmarkStore.boxName,
          bytes: Uint8List(0),
        );
        addTearDown(Hive.close);
        await AudioBookmarkStore.add(
          const AudioBookmark(
            bookId: 'boundary-book',
            chapterId: '2',
            title: '第二章',
            toneId: '0',
            position: Duration(seconds: 109),
            createdAt: 1,
            excerpt: '跨章片尾',
          ),
        );
        await tester.tap(find.byTooltip('更多'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('听书书签'));
        await tester.tap(find.text('听书书签'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('跨章片尾'));
        await tester.pump(const Duration(milliseconds: 500));
      } else {
        first.endPlayback();
      }
      await _flush(tester);
      await _flush(tester);
      expect(next.isPlaying, isTrue);

      Future<void> seek(double ms) async {
        final row = tester.widget<AudioTimeSeekRow>(
          find.byType(AudioTimeSeekRow),
        );
        row.onChanged!(ms);
        row.onChangeEnd!(ms);
        await _flush(tester);
      }

      // 本章还没有字幕时，先通过播放器进度条明确选择片尾位置。
      if (bookmark) {
        expect(next.createdStartMs, [109000]);
      } else {
        await seek(109000);
        expect(next.calls, contains('seek:109000ms'));
      }
      expect(next.position, const Duration(seconds: 109));
      delayed.complete(track('2'));
      await _flush(tester);
      next.emitPosition(const Duration(seconds: 110));
      await _flush(tester);
      expect(next.isPlaying, isTrue);
      expect(ListeningSession.instance.completed, isFalse);

      // 用户改选正文位置后，下一次自然进入片尾应恢复智能跳过。
      await seek(60000);
      next.emitPosition(const Duration(seconds: 109));
      await _flush(tester);
      expect(next.isPlaying, isFalse);
    });
  }
  test('听书书签写盘重开，保留原位置、字幕和备注，按书隔离', () async {
    final directory = await Directory.systemTemp.createTemp(
      'fqapp-audio-marks-',
    );
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    const mark = AudioBookmark(
      bookId: 'boundary-book',
      chapterId: '1',
      title: '第一章',
      toneId: '123',
      position: Duration(milliseconds: 12345),
      createdAt: 12,
      excerpt: '原声字幕',
    );
    expect(await AudioBookmarkStore.add(mark), isTrue);
    await AudioBookmarkStore.updateNote(mark, '伏笔');
    expect(await AudioBookmarkStore.add(mark), isFalse);
    await Hive.close();
    final marks = await AudioBookmarkStore.load('boundary-book');
    expect(marks.single.toMap(), {...mark.toMap(), 'note': '伏笔'});
    expect(await AudioBookmarkStore.load('another-book'), isEmpty);
    await AudioBookmarkStore.remove(marks.single);
    await Hive.close();
    expect(await AudioBookmarkStore.load('boundary-book'), isEmpty);
  });

  testWidgets('听书书签固定点击位置，编辑后仍能回跳和删除', (tester) async {
    await Hive.openBox<dynamic>(
      AudioBookmarkStore.boxName,
      bytes: Uint8List(0),
    );
    addTearDown(Hive.close);
    final player = ControlledNativePlayer();
    final next = ControlledNativePlayer();
    await _mount(tester, player: player, secondPlayer: next);
    Future<void> settle() async {
      await _flush(tester);
      await tester.pumpAndSettle();
    }

    Future<void> openList() async {
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('听书书签'));
      await tester.tap(find.text('听书书签'));
      await settle();
    }

    player.emitPosition(const Duration(milliseconds: 12345));
    await tester.tap(find.byTooltip('添加听书书签'));
    player.emitPosition(const Duration(seconds: 24));
    await settle();
    expect(find.text('已添加书签 · 00:12'), findsOneWidget);
    await tester.tap(find.text('查看'));
    await settle();
    await tester.tap(find.byTooltip('编辑备注'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '伏笔');
    player.emitPosition(const Duration(seconds: 38));
    await tester.tap(find.text('保存'));
    await settle();
    expect(find.text('伏笔'), findsOneWidget);
    await tester.tap(find.text('伏笔'));
    await settle();
    expect(player.calls, contains('seek:12345ms'));
    await tester.tap(find.byTooltip('添加听书书签'));
    await settle();
    expect(find.text('已有书签 · 00:12'), findsOneWidget);
    await AudioBookmarkStore.add(
      const AudioBookmark(
        bookId: 'boundary-book',
        chapterId: '2',
        title: '第二章',
        toneId: '0',
        position: Duration(seconds: 45),
        createdAt: 1,
        excerpt: '下一章内容',
      ),
    );
    await openList();
    await tester.tap(find.text('下一章内容'));
    await settle();
    expect(next.createdStartMs, [45000]);
    expect(next.position, const Duration(seconds: 45));
    await openList();
    await tester.tap(find.byTooltip('删除书签').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除书签').last);
    await settle();
    expect(find.text('伏笔'), findsNothing);
    expect(find.text('下一章内容'), findsOneWidget);
  });

  testWidgets('本书音量在起播前恢复，移动滑块后跨章生效', (tester) async {
    await AudioPreferences.instance.saveBookPlayback(
      'boundary-book',
      rate: 1.4,
      volume: .4,
    );
    final first = _NativeEndingPlayer();
    final second = ControlledNativePlayer();
    await _mount(tester, player: first, secondPlayer: second, savedRate: 1.2);
    expect(first.calls, containsAllInOrder(['rate:1.4', 'volume:0.4', 'play']));
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('audio-book-volume'));
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    await tester.tap(slider);
    await tester.pumpAndSettle();
    expect(first.calls, contains('volume:0.5'));
    expect(
      (await AudioPreferences.instance.bookPlayback('boundary-book')).volume,
      .5,
    );
    first.endPlayback();
    await _flush(tester);
    expect(second.calls, containsAllInOrder(['volume:0.5', 'play']));
  });

  for (final savedRate in <double?>[null, 1.25]) {
    for (final initialRate in <double?>[null, 2.5]) {
      testWidgets(
        'default rate honors history=$savedRate and explicit=$initialRate',
        (tester) async {
          await AudioPreferences.instance.setDefaultRate(1.75);
          final player = ControlledNativePlayer();
          await _mount(
            tester,
            player: player,
            savedRate: savedRate,
            initialRate: initialRate,
          );
          final expected = initialRate ?? savedRate ?? 1.75;
          expect(player.calls, contains('rate:$expected'));
          expect(
            player.calls.indexOf('rate:$expected'),
            lessThan(player.calls.indexOf('play')),
          );
          await AudioPreferences.instance.setDefaultRate(2);
          await _flush(tester);
          expect(player.calls, isNot(contains('rate:2.0')));
        },
      );
    }
  }

  testWidgets(
    'boss-key continue mode overrides ordinary background audio off',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await AudioPreferences.instance.setBackgroundPlayback(false);
        DesktopPlatform.bossKeyKeepsPlayback = true;
        final player = ControlledNativePlayer();
        await _mount(
          tester,
          player: player,
          surfaceSize: const Size(1280, 800),
        );
        expect(find.text('章节目录'), findsOneWidget);
        expect(find.text('同步字幕'), findsOneWidget);
        expect(find.byType(TabBar), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await _flush(tester);
        expect(player.isPlaying, isTrue);
        DesktopPlatform.bossKeyKeepsPlayback = false;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await _flush(tester);
        expect(player.isPlaying, isFalse);
      } finally {
        DesktopPlatform.bossKeyKeepsPlayback = false;
        debugDefaultTargetPlatformOverride = null;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.binding.setSurfaceSize(null);
      }
    },
  );

  for (final autoAdvance in [false, true]) {
    testWidgets(
      'completion leaves the listening session paused with autoAdvance=$autoAdvance',
      (tester) async {
        final player = _NativeEndingPlayer();
        await _mount(
          tester,
          player: player,
          startIndex: autoAdvance ? 1 : 0,
          autoAdvance: autoAdvance,
        );
        expect(ListeningSession.instance.playing, isTrue);
        player.endPlayback();
        await _flush(tester);
        expect(player.isPlaying, isFalse);
        expect(ListeningSession.instance.playing, isFalse);
        // autoAdvance=true 时从末章起播：官方 `v7` 对末章给的是书末提示，
        // 其余情况才是「本章已播完」。
        expect(
          find.text(autoAdvance ? '已播完最新章节，去听听其它内容吧' : '本章已播完'),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets(
    'automatic next does not publish playback while its source waits',
    (tester) async {
      final player = _NativeEndingPlayer();
      final next = Completer<AudioSource>();
      addTearDown(() {
        if (!next.isCompleted) next.complete(_source('2'));
      });
      await _mount(tester, player: player, nextSource: next.future);
      expect(
        ListeningSession.instance.matches('boundary-book', '1'),
        isTrue,
        reason:
            '${player.calls}; '
            '${ListeningSession.instance.bookId}/'
            '${ListeningSession.instance.chapterId}/'
            '${ListeningSession.instance.playing}',
      );
      player.endPlayback();
      await _flush(tester);
      expect(player.disposed, isTrue);
      expect(ListeningSession.instance.playing, isFalse);
      next.complete(_source('2'));
      await _flush(tester);
      expect(ListeningSession.instance.matches('boundary-book', '2'), isTrue);
    },
  );

  testWidgets('stopping near the end does not synthesize completion', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    await _mount(tester, player: player);
    player.emitDuration(const Duration(seconds: 554));
    player.emitPosition(const Duration(seconds: 553));
    player.isPlaying = false;
    player.playingEvents.add(false);
    await _flush(tester);
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    expect(player.disposed, isFalse);
    expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
    expect(find.text('播放出错，请稍后重试'), findsNothing);
    expect(ListeningSession.instance.chapterId, '1');
    expect(ListeningSession.instance.playing, isFalse);
    expect(ListeningSession.instance.completed, isFalse);
  });

  for (final completed in [false, true]) {
    testWidgets(
      'native error at chapter end stays visible (completed=$completed)',
      (tester) async {
        final player = _NativeEndingPlayer();
        final requests = <String>[];
        await _mount(tester, player: player, sourceRequests: requests);
        player.emitDuration(const Duration(seconds: 554));
        player.emitPosition(const Duration(seconds: 553));
        if (completed) player.endPlayback();
        player.errors.add(
          const NativePlaybackException('Playback failed', errorCode: 2001),
        );
        await _flush(tester);
        expect(find.text('播放出错，请稍后重试'), findsOneWidget);
        expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
        await tester.pump(const Duration(seconds: 5));
        await _flush(tester);
        expect(find.text('播放出错，请稍后重试'), findsOneWidget);
        expect(ListeningSession.instance.playing, isFalse);
        expect(player.disposed, isTrue);
        expect(requests, ['1']);
      },
    );
  }

  testWidgets('seek preview keeps the current chapter before release', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    final requests = <String>[];
    await _mount(tester, player: player, sourceRequests: requests);
    player.emitDuration(const Duration(minutes: 1));
    await _flush(tester);
    final row = tester.widget<AudioTimeSeekRow>(find.byType(AudioTimeSeekRow));
    row.onChanged!(30000);
    await _flush(tester);
    expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    row.onChangeEnd!(30000);
    await _flush(tester);
    expect(player.disposed, isFalse);
    expect(requests, ['1']);
    expect(ListeningSession.instance.chapterId, '1');
  });

  for (final background in [false, true]) {
    testWidgets('chapter completion respects background playback=$background', (
      tester,
    ) async {
      await AudioPreferences.instance.setBackgroundPlayback(background);
      final player = _NativeEndingPlayer();
      final requests = <String>[];
      await _mount(tester, player: player, sourceRequests: requests);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _flush(tester);
      player.endPlayback();
      await _flush(tester);
      await tester.pump(const Duration(seconds: 5));
      await _flush(tester);
      expect(requests, background ? ['1', '2'] : ['1']);
      expect(ListeningSession.instance.chapterId, background ? '2' : '1');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _flush(tester);
      expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
    });
  }

  testWidgets('Linux lock and suspend preserve the pending playback resume', (
    tester,
  ) async {
    final session = DesktopSystemSession.instance;
    addTearDown(() {
      session.accept({'type': 'locked', 'value': false});
      session.accept({'type': 'suspend', 'value': false});
    });
    final player = _NativeEndingPlayer();
    final requests = <String>[];
    await _mount(
      tester,
      player: player,
      sourceRequests: requests,
      surfaceSize: const Size(1000, 800),
    );
    await AudioPreferences.instance.setBackgroundPlayback(false);
    expect(player.isPlaying, isTrue);
    session.accept({'type': 'locked', 'value': true});
    await _flush(tester);
    expect(player.isPlaying, isFalse);
    session.accept({'type': 'suspend', 'value': true});
    await _flush(tester);
    expect(player.isPlaying, isFalse);
    session.accept({'type': 'suspend', 'value': false});
    await _flush(tester);
    expect(player.isPlaying, isFalse);
    session.accept({'type': 'locked', 'value': false});
    await _flush(tester);
    expect(player.isPlaying, isTrue);
    expect(player.disposed, isFalse);
    expect(requests, ['1']);
  }, variant: TargetPlatformVariant({TargetPlatform.linux}));

  testWidgets(
    'Linux should stay paused after sleep timer expiry while locked',
    (tester) async {
      final session = DesktopSystemSession.instance;
      addTearDown(() {
        session.accept({'type': 'locked', 'value': false});
        session.accept({'type': 'suspend', 'value': false});
      });
      final player = _NativeEndingPlayer();
      final requests = <String>[];
      await _mount(
        tester,
        player: player,
        sourceRequests: requests,
        surfaceSize: const Size(1000, 800),
      );
      await AudioPreferences.instance.setBackgroundPlayback(false);
      expect(player.isPlaying, isTrue);
      await tester.tap(find.byTooltip('定时'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义时长'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('sleep_custom_value')),
        '1',
      );
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      session.accept({'type': 'locked', 'value': true});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      await tester.pump(const Duration(minutes: 1, seconds: 1));
      await _flush(tester);
      session.accept({'type': 'suspend', 'value': true});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      session.accept({'type': 'suspend', 'value': false});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      session.accept({'type': 'locked', 'value': false});
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      expect(player.disposed, isFalse);
      expect(requests, ['1']);
    },
    variant: TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets('closing while the next source is loading prevents playback', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    final next = Completer<AudioSource>();
    final requests = <String>[];
    await _mount(
      tester,
      player: player,
      nextSource: next.future,
      sourceRequests: requests,
    );
    player.endPlayback();
    await _flush(tester);
    expect(requests, ['1', '2']);
    await tester.pumpWidget(const SizedBox.shrink());
    next.complete(_source('2'));
    await _flush(tester);
    expect(player.disposed, isTrue);
    expect(ListeningSession.instance.playing, isFalse);
  });

  testWidgets('next source failure stays on the failed next chapter', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    final next = Completer<AudioSource>();
    final requests = <String>[];
    await _mount(
      tester,
      player: player,
      nextSource: next.future,
      sourceRequests: requests,
    );
    player.endPlayback();
    await _flush(tester);
    await tester.pump(const Duration(seconds: 3));
    await _flush(tester);
    next.completeError(StateError('next chapter source unavailable'));
    await _flush(tester);
    expect(find.text('播放出错，请稍后重试'), findsOneWidget);
    expect(player.disposed, isTrue);
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    expect(find.text('播放出错，请稍后重试'), findsOneWidget);
    expect(ListeningSession.instance.playing, isFalse);
    expect(requests, ['1', '2', '2']);
  });

  Future<void> pickTimer(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(const Key('audio_sleep')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('连播重试成功后仍可撤销并恢复剩余章节', (tester) async {
    final first = _NativeEndingPlayer();
    final requests = <String>[];
    await AudioPreferences.instance.setSkipOutroSeconds('boundary-book', 12);
    await _mount(
      tester,
      player: first,
      includeThird: true,
      loader: (itemId, {toneId}) async {
        requests.add(itemId);
        if (itemId == '2' && requests.length == 2) {
          throw StateError('fail once');
        }
        return _source(itemId);
      },
    );
    await pickTimer(tester, '听完 2 章');
    first.emitPosition(const Duration(seconds: 109));
    for (var i = 0; i < 4; i++) {
      await _flush(tester);
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(requests, ['1', '2', '2']);
    await tester.tap(find.text('撤销'));
    await _flush(tester);
    await _flush(tester);
    expect(requests.last, '1', reason: 'undo after retry');
    expect(find.text('剩2章'), findsOneWidget);
  });
  testWidgets('初次缓冲时选择定时仅在起播后补写一次睡前起点', (tester) async {
    final gate = Completer<void>();
    final player = ControlledNativePlayer(playGate: gate);
    final history = ControlledReaderStore();
    await _mount(tester, player: player, history: history);
    await pickTimer(tester, '15 分钟后');
    expect(
      history.writes.where((e) => e.containsKey('sleepStartTime')),
      isEmpty,
    );
    gate.complete();
    await _flush(tester);
    await tester.pump(const Duration(seconds: 6));
    await _flush(tester);
    expect(
      history.writes.where((e) => e.containsKey('sleepStartTime')),
      hasLength(1),
    );
  });

  testWidgets('撤销片尾跳过后，听完本章仍在真实章末停止', (tester) async {
    final first = _NativeEndingPlayer();
    final requests = <String>[];
    await AudioPreferences.instance.setSkipOutroSeconds('boundary-book', 12);
    await _mount(tester, player: first, sourceRequests: requests);
    await pickTimer(tester, '听完本章');
    first.emitPosition(const Duration(seconds: 109));
    await _flush(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('撤销'));
    await _flush(tester);
    expect(first.isPlaying, isTrue);
    expect(find.text('剩余本章'), findsOneWidget);
    first.endPlayback();
    await _flush(tester);
    expect(requests, ['1']);
    expect(first.isPlaying, isFalse);
  });

  testWidgets('连续跳过片尾片头时，撤销优先回原章并还原剩余章数', (tester) async {
    final first = _NativeEndingPlayer();
    final requests = <String>[];
    await AudioPreferences.instance.setSkipIntroSeconds('boundary-book', 10);
    await AudioPreferences.instance.setSkipOutroSeconds('boundary-book', 12);
    await _mount(
      tester,
      player: first,
      sourceRequests: requests,
      includeThird: true,
    );
    await pickTimer(tester, '听完 2 章');
    first.emitPosition(const Duration(seconds: 109));
    await _flush(tester);
    await _flush(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(requests.last, '2');
    await tester.tap(find.text('撤销'));
    await _flush(tester);
    await _flush(tester);
    expect(requests.last, '1');
    expect(find.text('剩2章'), findsOneWidget);
  });

  testWidgets(
    'two chapters includes the current one and stops before the third',
    (tester) async {
      final first = _NativeEndingPlayer();
      final second = _NativeEndingPlayer();
      final requests = <String>[];
      await _mount(
        tester,
        player: first,
        secondPlayer: second,
        includeThird: true,
        sourceRequests: requests,
      );
      await pickTimer(tester, '听完 2 章');
      expect(find.text('剩2章'), findsOneWidget);
      first.endPlayback();
      await _flush(tester);
      expect(second.isPlaying, isTrue);
      expect(find.text('剩余本章'), findsOneWidget);
      second.endPlayback();
      await _flush(tester);
      expect(requests, ['1', '2']);
      expect(ListeningSession.instance.chapterId, '2');
      expect(ListeningSession.instance.playing, isFalse);
      expect(find.text('剩余本章'), findsNothing);
      expect(find.text('定时'), findsOneWidget);
    },
  );

  testWidgets(
    'manual skip preserves custom chapter count and book end clears it',
    (tester) async {
      final first = _NativeEndingPlayer();
      final second = _NativeEndingPlayer();
      await _mount(tester, player: first, secondPlayer: second);
      await pickTimer(tester, '自定义章数');
      final field = find.byKey(const ValueKey('sleep_custom_value'));
      await tester.enterText(field, '1000');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确定'))
            .onPressed,
        isNull,
      );
      await tester.enterText(field, '6');
      await tester.pump();
      await tester.tap(find.byTooltip('增加一章'));
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('剩7章'), findsOneWidget);
      await tester.tap(find.byTooltip('下一章'));
      await _flush(tester);
      expect(second.isPlaying, isTrue);
      expect(find.text('剩7章'), findsOneWidget);
      second.endPlayback();
      await _flush(tester);
      expect(find.text('定时'), findsOneWidget);
    },
  );

  testWidgets('multi-chapter timer leaves disabled auto advance off', (
    tester,
  ) async {
    final player = _NativeEndingPlayer();
    await _mount(tester, player: player, autoAdvance: false);
    await pickTimer(tester, '听完 3 章');
    player.endPlayback();
    await _flush(tester);
    expect(ListeningSession.instance.chapterId, '1');
    expect(ListeningSession.instance.playing, isFalse);
    expect(find.text('剩2章'), findsOneWidget);
  });

  testWidgets(
    'custom minutes survive chapter switch and cancelled edit, then expire once',
    (tester) async {
      final first = _NativeEndingPlayer();
      final second = _NativeEndingPlayer();
      await _mount(tester, player: first, secondPlayer: second);
      await pickTimer(tester, '自定义时长');
      final field = find.byKey(const ValueKey('sleep_custom_value'));
      for (final invalid in ['', '0', '1441']) {
        await tester.enterText(field, invalid);
        await tester.pump();
        expect(find.text('请输入 1–1440 分钟'), findsOneWidget);
      }
      await tester.enterText(field, '7');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 3));
      first.endPlayback();
      await _flush(tester);
      expect(second.isPlaying, isTrue);
      await pickTimer(tester, '7 分钟后');
      expect(tester.widget<TextField>(field).controller!.text, '7');
      await tester.enterText(field, '45');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('7 分钟后'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(second.isPlaying, isTrue);
      await tester.pump(const Duration(minutes: 4));
      await _flush(tester);
      expect(second.isPlaying, isFalse);
      expect(find.text('定时'), findsOneWidget);
    },
  );

  testWidgets(
    'changing to chapters cancels the old countdown and off clears both',
    (tester) async {
      final player = _NativeEndingPlayer();
      await _mount(tester, player: player);
      await pickTimer(tester, '15 分钟后');
      await pickTimer(tester, '听完 2 章');
      await tester.pump(const Duration(minutes: 16));
      expect(player.isPlaying, isTrue);
      expect(find.text('剩2章'), findsOneWidget);
      await pickTimer(tester, '关闭定时');
      expect(find.text('定时'), findsOneWidget);
      player.endPlayback();
      await _flush(tester);
      expect(ListeningSession.instance.chapterId, '2');
    },
  );

  for (final choice in ['听完本章', '15 分钟后']) {
    testWidgets('$choice prevents automatic next at the sleep boundary', (
      tester,
    ) async {
      final player = _NativeEndingPlayer();
      await _mount(tester, player: player);
      await tester.tap(find.byKey(const Key('audio_sleep')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      if (choice == '15 分钟后') {
        await tester.pump(const Duration(minutes: 15));
      }
      player.endPlayback();
      await _flush(tester);
      await tester.pump(const Duration(seconds: 5));
      await _flush(tester);
      expect(player.disposed, isFalse);
      expect(player.isPlaying, isFalse);
      expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
      expect(ListeningSession.instance.bookId, 'boundary-book');
      expect(ListeningSession.instance.chapterId, '1');
      expect(ListeningSession.instance.playing, isFalse);
    });
  }
}

Future<void> _mount(
  WidgetTester tester, {
  required ControlledNativePlayer player,
  ControlledNativePlayer? secondPlayer,
  bool includeThird = false,
  int startIndex = 0,
  bool autoAdvance = true,
  double? savedRate,
  double? initialRate,
  Future<AudioSource>? nextSource,
  Future<AudioSource> Function(String itemId, {String? toneId})? loader,
  List<AudioVoice>? voices,
  ControlledReaderStore? history,
  SubtitleLoader? subtitleLoader,
  List<String>? sourceRequests,
  Size surfaceSize = const Size(430, 932),
}) async {
  await tester.binding.setSurfaceSize(surfaceSize);
  var created = 0;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(null);
  });
  await tester.pumpWidget(
    MaterialApp(
      home: AudioPage(
        bookId: 'boundary-book',
        title: '播放边界',
        chapters: [
          Chapter(itemId: '1', title: '第一章', volumeName: ''),
          Chapter(itemId: '2', title: '第二章', volumeName: ''),
          if (includeThird) Chapter(itemId: '3', title: '第三章', volumeName: ''),
        ],
        startIndex: startIndex,
        initialRate: initialRate,
        subtitleLoader: subtitleLoader,
        historyStore:
            history ??
            ControlledReaderStore(
              entry: {
                'id': 'boundary-book',
                'kind': 'audio',
                'chapterId': '${startIndex + 1}',
                'autoAdvance': autoAdvance,
                'rate': ?savedRate,
              },
            ),
        playerFactory: () => created++ == 0
            ? player
            : created == 2 && secondPlayer != null
            ? secondPlayer
            : ControlledNativePlayer(),
        voicesLoader: () async =>
            voices ?? const [AudioVoice(id: '0', label: '默认音色')],
        sourceLoader:
            loader ??
            (itemId, {toneId}) {
              sourceRequests?.add(itemId);
              return itemId == '2' && nextSource != null
                  ? nextSource
                  : Future.value(_source(itemId));
            },
      ),
    ),
  );
  await _flush(tester);
}

AudioSource _source(String itemId) => AudioSource(
  itemId: itemId,
  url: 'https://cdn.example/$itemId.m4a',
  toneId: '0',
);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

class _NativeEndingPlayer extends ControlledNativePlayer {
  @override
  Future<void> pauseForInterruption() => pause();

  @override
  Future<void> pauseForHandoff() async {
    calls.add('pauseForHandoff');
    await pause();
  }

  @override
  Future<void> reopen(String cdnUrl, String keyHex) async {
    calls.add('reopen');
    emitPosition(Duration.zero);
  }

  void endPlayback() {
    // Media3 can report isPlaying=false before STATE_ENDED. Its subsequent
    // pause acknowledgement does not produce another onIsPlayingChanged.
    isPlaying = false;
    playingEvents.add(false);
    emitCompleted();
  }

  @override
  Future<void> pause() async {
    if (disposed) return;
    calls.add('pause');
    playbackRequested = false;
    playWhenReadyEvents.add(false);
    if (isPlaying) {
      isPlaying = false;
      playingEvents.add(false);
    }
  }
}
