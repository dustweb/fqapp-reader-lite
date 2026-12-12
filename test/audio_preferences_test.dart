import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/audio_source_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    AudioPreferences.instance.resetForTest();
  });

  test(
    'Windows migrates a saved system engine to smart and persists it',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      SharedPreferences.setMockInitialValues({'audio_listen_engine': 'system'});
      final prefs = AudioPreferences.instance;
      await prefs.load();
      expect(prefs.listenEngine.value, ListenEngine.smart);
      final storage = await SharedPreferences.getInstance();
      expect(storage.getString('audio_listen_engine'), 'smart');

      await prefs.setListenEngine(ListenEngine.system);
      expect(prefs.listenEngine.value, ListenEngine.smart);
      expect(storage.getString('audio_listen_engine'), 'smart');
      prefs.resetForTest();
      await prefs.load();
      expect(prefs.listenEngine.value, ListenEngine.smart);
    },
  );

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  ]) {
    test(
      '$platform preserves system narration and switching back to smart',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        SharedPreferences.setMockInitialValues({
          'audio_listen_engine': 'system',
        });
        final prefs = AudioPreferences.instance;
        await prefs.load();
        expect(prefs.listenEngine.value, ListenEngine.system);
        for (final engine in [
          ListenEngine.smart,
          ListenEngine.system,
          ListenEngine.smart,
        ]) {
          await prefs.setListenEngine(engine);
          prefs.resetForTest();
          await prefs.load();
          expect(prefs.listenEngine.value, engine);
        }
      },
    );
  }

  test('defaults to background playback enabled', () async {
    expect(AudioPreferences.instance.backgroundPlayback.value, true);
    await AudioPreferences.instance.load();
    expect(AudioPreferences.instance.backgroundPlayback.value, true);
  });

  test('loads saved background playback preference when false', () async {
    SharedPreferences.setMockInitialValues({
      'audio_background_playback_enabled': false,
    });
    await AudioPreferences.instance.load();
    expect(AudioPreferences.instance.backgroundPlayback.value, false);
  });

  test('saves and persists background playback preference', () async {
    await AudioPreferences.instance.setBackgroundPlayback(false);
    expect(AudioPreferences.instance.backgroundPlayback.value, false);

    final sp = await SharedPreferences.getInstance();
    expect(sp.getBool('audio_background_playback_enabled'), false);

    AudioPreferences.instance.resetForTest();
    await AudioPreferences.instance.load();
    expect(AudioPreferences.instance.backgroundPlayback.value, false);
  });

  // issue #170：1.0.133 把听书默认变速引擎改成 WSOLA（FFmpeg atempo 移植）
  // 后，部分设备一直停在「缓冲中」且没有任何声音；1.0.121 正常。默认先退回
  // 内建 Sonic（1.0.121 的行为），WSOLA 只作为设置里的可选项。
  test('defaults the listen-mode rate engine to the built-in Sonic', () async {
    expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.builtIn);
    await AudioPreferences.instance.load();
    expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.builtIn);
  });

  test('keeps WSOLA selectable and persisted for opt-in', () async {
    await AudioPreferences.instance.setRateEngine(AudioRateEngine.wsola);
    expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.wsola);

    final sp = await SharedPreferences.getInstance();
    expect(sp.getString('audio_rate_engine'), 'wsola');

    AudioPreferences.instance.resetForTest();
    expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.builtIn);
    await AudioPreferences.instance.load();
    expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.wsola);
  });

  test('loads and persists the saved rate engine', () async {
    await AudioPreferences.instance.setRateEngine(AudioRateEngine.builtIn);
    expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.builtIn);

    final sp = await SharedPreferences.getInstance();
    expect(sp.getString('audio_rate_engine'), 'builtIn');

    AudioPreferences.instance.resetForTest();
    expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.builtIn);
    await AudioPreferences.instance.load();
    expect(AudioPreferences.instance.rateEngine.value, AudioRateEngine.builtIn);
  });

  test(
    'unknown persisted rate engine names fall back to the built-in Sonic',
    () async {
      SharedPreferences.setMockInitialValues({'audio_rate_engine': 'turbo'});
      await AudioPreferences.instance.load();
      expect(
        AudioPreferences.instance.rateEngine.value,
        AudioRateEngine.builtIn,
      );
    },
  );

  test('dart and kotlin rate engine names stay in sync', () {
    // Kotlin 侧 AudioRateEngine 用 wireName 逐字解析（BUILT_IN ↔ builtIn），
    // 改一处必须同步另一处。
    expect(AudioRateEngine.values.map((value) => value.name), [
      'wsola',
      'platform',
      'builtIn',
    ]);
  });

  test(
    'work source survives reload through novel and recording aliases',
    () async {
      final preferences = AudioSourcePreferences();
      await preferences.remember(
        const AudioSourceChoice(
          workId: '7180279419959774247',
          kind: AudioSourceKind.narrator,
          bookId: '7239243941252598845',
          toneId: '0',
          title: '录音',
        ),
        aliases: ['another-recording'],
      );
      // A fresh store reads the persisted choice; no playback/history is needed.
      final reopened = AudioSourcePreferences();
      for (final id in [
        '7180279419959774247',
        '7239243941252598845',
        'another-recording',
      ]) {
        final choice = await reopened.load(id);
        expect(choice?.bookId, '7239243941252598845');
        expect(choice?.kind, AudioSourceKind.narrator);
        expect(choice?.toneId, '0');
      }
    },
  );

  test(
    'concurrent choices retain independent works and forget only one work',
    () async {
      final preferences = AudioSourcePreferences();
      await Future.wait([
        preferences.remember(
          const AudioSourceChoice(
            workId: 'novel-a',
            kind: AudioSourceKind.intelligent,
            bookId: 'novel-a',
            toneId: '115',
          ),
          aliases: ['recording-a'],
        ),
        preferences.remember(
          const AudioSourceChoice(
            workId: 'novel-b',
            kind: AudioSourceKind.narrator,
            bookId: 'recording-b',
            toneId: '0',
          ),
        ),
      ]);
      expect((await preferences.load('recording-a'))?.toneId, '115');
      expect((await preferences.load('novel-b'))?.bookId, 'recording-b');
      await preferences.forget('recording-a');
      expect(await preferences.load('novel-a'), isNull);
      expect(await preferences.load('recording-a'), isNull);
      expect((await preferences.load('novel-b'))?.bookId, 'recording-b');
    },
  );

  test(
    'malformed choices fall back without inventing a narrator tone',
    () async {
      SharedPreferences.setMockInitialValues({
        AudioSourcePreferences.storageKey:
            '{"aliases":{"n":"n"},"choices":{"n":{"workId":"n",'
            '"kind":"narrator","bookId":"recording","toneId":"recording"}}}',
      });
      final preferences = AudioSourcePreferences();
      expect(await preferences.load('n'), isNull);
      await preferences.remember(
        const AudioSourceChoice(
          workId: 'n',
          kind: AudioSourceKind.intelligent,
          bookId: 'n',
          toneId: '64',
        ),
      );
      expect((await preferences.load('n'))?.toneId, '64');
    },
  );
}
