import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/system_tts_settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/audio_playback_choice.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/widgets/audio/tts_live_control_sheet.dart';

import 'support/fakes.dart' show MemoryReaderStore;

const _methods = MethodChannel('fqapp/system_tts');
const _eventMethods = MethodChannel('fqapp/system_tts_events');
const _playerMethods = MethodChannel('fqapp/native_player');
const _codec = StandardMethodCodec();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  Future<void> emitTtsEvent(Map<String, Object?> event) async {
    await messenger.handlePlatformMessage(
      _eventMethods.name,
      _codec.encodeSuccessEnvelope(event),
      (_) {},
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
    calls = [];
    messenger.setMockMethodCallHandler(_eventMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_playerMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call);
      if (call.method == 'engines') {
        return {
          'defaultEngine': 'com.google.android.tts',
          'engines': [
            {'package': 'com.google.android.tts', 'label': 'Google 语音服务'},
            {'package': 'org.multitts', 'label': 'MultiTTS'},
          ],
        };
      }
      if (call.method == 'voices') {
        return [
          {
            'name': 'en-us-x-sfg-local',
            'locale': 'en-US',
            'label': '英语 (美国) · en-us',
            'network': false,
            'quality': 400,
          },
          {
            'name': 'zh-cn-network-1',
            'locale': 'zh-CN',
            'label': '中文 (在线) · 女声',
            'network': true,
            'quality': 500,
          },
          {
            'name': 'zh-cn-local-1',
            'locale': 'zh-CN',
            'label': '中文 (离线) · 晓晓',
            'network': false,
            'quality': 400,
          },
        ];
      }
      if (call.method == 'initialize') return 300;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_eventMethods, null);
    messenger.setMockMethodCallHandler(_methods, null);
    messenger.setMockMethodCallHandler(_playerMethods, null);
  });

  test(
    'SystemTtsPreferences clamps/persists pitch & voice, copyWith keeps volume, and SystemTtsVoice sorts Chinese local first',
    () async {
      const initial = SystemTtsPreferences(
        engine: 'com.google.android.tts',
        rate: 1.4,
        pitch: 1.3,
        voice: 'zh-cn-local-1',
        volume: 0.75,
      );
      await initial.save();

      final loaded = await SystemTtsPreferences.load();
      expect(loaded.engine, 'com.google.android.tts');
      expect(loaded.rate, 1.4);
      expect(loaded.pitch, 1.3);
      expect(loaded.voice, 'zh-cn-local-1');
      expect(loaded.volume, 0.75);

      // copyWith preserves volume when updating pitch/rate.
      final updated = loaded.copyWith(pitch: 1.8);
      expect(updated.volume, 0.75);
      expect(updated.voice, 'zh-cn-local-1');
      expect(updated.pitch, 1.8);

      // Voice sorting puts Chinese local first, then Chinese network, then non-Chinese.
      final voices = await SystemTts.voices();
      expect(voices.map((v) => v.name).toList(), [
        'zh-cn-local-1',
        'zh-cn-network-1',
        'en-us-x-sfg-local',
      ]);
    },
  );

  test(
    'SystemTtsPlayback supports live mid-narration speed, pitch, and voice changes via QUEUE_FLUSH without losing position',
    () async {
      final book = SystemTtsBook(
        bookId: 'book-1',
        title: '测试书',
        chapters: [
          Chapter(itemId: 'ch-1', title: '第一章', volumeName: ''),
          Chapter(itemId: 'ch-2', title: '第二章', volumeName: ''),
        ],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText(
          '第一句朗读测试。第二句紧随其后。第三句压轴登场。',
        ),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);

      playback.start();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final initialSpeaks = calls.where((c) => c.method == 'speak').toList();
      expect(initialSpeaks, isNotEmpty);
      expect(initialSpeaks.first.arguments['queue'], isFalse);

      // Live rate adjustment while narrating -> calls setRate + flushes queue from current sentence!
      calls.clear();
      await playback.setLiveRate(1.8);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.rate, 1.8);
      expect(
        calls.any((c) => c.method == 'setRate' && c.arguments['rate'] == 1.8),
        isTrue,
      );
      final afterRateSpeaks = calls.where((c) => c.method == 'speak').toList();
      expect(afterRateSpeaks, isNotEmpty);
      expect(afterRateSpeaks.first.arguments['queue'], isFalse);
      expect(afterRateSpeaks.first.arguments['text'], '第一章\n');

      // Live pitch & voice changes -> call setPitch / setVoice + flush current sentence!
      calls.clear();
      await playback.setLivePitch(1.4);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.pitch, 1.4);
      expect(
        calls.any((c) => c.method == 'setPitch' && c.arguments['pitch'] == 1.4),
        isTrue,
      );

      calls.clear();
      await playback.setLiveVoice('zh-cn-local-1');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.voice, 'zh-cn-local-1');
      expect(
        calls.any(
          (c) =>
              c.method == 'setVoice' && c.arguments['voice'] == 'zh-cn-local-1',
        ),
        isTrue,
      );
    },
  );

  test(
    'SystemTtsPlayback sleep timer supports end-of-chapter pause isolated from AudioPreferences and timed countdown',
    () async {
      final book = SystemTtsBook(
        bookId: 'book-2',
        title: '定时测试书',
        chapters: [
          Chapter(itemId: 'ch-1', title: '第一章', volumeName: ''),
          Chapter(itemId: 'ch-2', title: '第二章', volumeName: ''),
        ],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText('本章只有一句话。'),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);

      playback.start();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      // Minute timer sets countdown & cancels cleanly.
      playback.setSleepTimer(const SleepTimerChoice.minutes(15));
      expect(playback.hasSleepTimer, isTrue);
      expect(playback.sleepRemaining, isNotNull);
      expect(playback.sleepRemaining!.inMinutes, greaterThanOrEqualTo(14));
      playback.cancelSleepTimer();
      expect(playback.hasSleepTimer, isFalse);

      // End-of-chapter timer pauses after current chapter finishes without advancing to ch-2.
      playback.setSleepTimer(const SleepTimerChoice.endOfChapter());
      expect(playback.sleepAtChapterEnd, isTrue);
      expect(AudioPreferences.instance.sleepAtChapterEnd, isFalse);

      final spokenCalls = calls.where((c) => c.method == 'speak').toList();
      expect(spokenCalls.map((c) => c.arguments['text']), [
        '第一章\n',
        '本章只有一句话。',
      ]);
      for (final call in spokenCalls) {
        final utteranceId = call.arguments['id'] as String;
        await emitTtsEvent({'type': 'start', 'id': utteranceId});
        await emitTtsEvent({'type': 'done', 'id': utteranceId});
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(playback.index, 0);
      expect(playback.wantPlay, isFalse);
      expect(playback.sleepAtChapterEnd, isFalse);
    },
  );

  testWidgets(
    'SystemTtsSettingsPage renders voice picker, rate & pitch sliders, and preview button',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: const SystemTtsSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('tts-voice-picker')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-rate-slider')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-pitch-slider')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-preview-button')), findsOneWidget);

      // Pick Chinese local voice from sheet.
      await tester.tap(find.byKey(const ValueKey('tts-voice-picker')));
      await tester.pumpAndSettle();
      expect(find.text('中文 (离线) · 晓晓'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('tts-voice-option-zh-cn-local-1')),
      );
      await tester.pumpAndSettle();

      final saved = await SystemTtsPreferences.load();
      expect(saved.voice, 'zh-cn-local-1');

      // Tap preview button -> invokes native preview method.
      await tester.tap(find.byKey(const ValueKey('tts-preview-button')));
      await tester.pumpAndSettle();
      expect(calls.any((c) => c.method == 'preview'), isTrue);
    },
  );

  testWidgets(
    'showTtsLiveControlSheet adjusts rate, pitch, and sleep timer live',
    (tester) async {
      final book = SystemTtsBook(
        bookId: 'book-3',
        title: '面板测试书',
        chapters: [Chapter(itemId: 'ch-1', title: '第一章', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText('测试朗读正文。'),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showTtsLiveControlSheet(context, playback),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('tts-live-control-sheet')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('tts-live-rate-1.5')));
      await tester.pumpAndSettle();
      expect(playback.rate, 1.5);

      await tester.tap(find.byKey(const ValueKey('tts-timer-30')));
      await tester.pump();
      expect(playback.hasSleepTimer, isTrue);
      expect(find.textContaining('剩余播放'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tts-timer-chapter')));
      await tester.pump();
      expect(playback.sleepAtChapterEnd, isTrue);
      expect(find.text('剩余本章'), findsOneWidget);

      playback.cancelSleepTimer();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await playback.close();
    },
  );
}
