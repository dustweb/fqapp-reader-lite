// Run explicitly in the Windows build job against the packaged libmpv.
// Capture PCM before the system mixer so CI needs no physical audio endpoint.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/desktop_volume_boost.dart';
import 'package:media_kit/media_kit.dart';

Future<void> _render(
  String source,
  String output, {
  required double speed,
  required double volume,
  required int toggles,
  int gainDb = 0,
}) async {
  final player = Player(configuration: const PlayerConfiguration(vo: 'null'));
  final native = player.platform as NativePlayer;
  final boost = DesktopVolumeBoost(
    setProperty: native.setProperty,
    getProperty: native.getProperty,
  );
  try {
    await native.setProperty('ao', 'pcm');
    await native.setProperty('ao-pcm-file', output);
    // Let mpv drain and close the WAV naturally. Stopping on eof-reached
    // can discard queued PCM before the output thread writes its last block.
    await native.setProperty('keep-open', 'no');
    await native.setProperty('gapless-audio', 'no');
    // Configure speed before the decoder queues any frames.
    await player.setRate(speed);
    await player.open(Media(source), play: false);
    if (player.state.duration == Duration.zero) {
      await player.stream.duration
          .firstWhere((d) => d > Duration.zero)
          .timeout(const Duration(seconds: 10));
    }
    await player.setVolume(volume);
    if (gainDb != 0) {
      await boost.bind(DesktopVideoGain(initialDb: gainDb));
    }
    for (var i = 0; i < toggles; i++) {
      expect(await boost.toggle(), isTrue);
    }
    expect(await native.getProperty('idle-active'), 'no');
    await player.play();
    final clock = Stopwatch()..start();
    while (await native.getProperty('idle-active') != 'yes') {
      if (clock.elapsed > const Duration(seconds: 10)) {
        fail('mpv did not finish writing $output');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  } finally {
    boost.dispose();
    await player.dispose();
  }
}

// Decode the actual WAV output, independent of mpv's chosen sample format.
Future<double> _rms(String file, double speed) async {
  final result = await Process.run('ffmpeg', [
    '-nostdin',
    '-v',
    'error',
    '-i',
    file,
    '-ac',
    '2',
    '-ar',
    '48000',
    '-f',
    'f32le',
    'pipe:1',
  ], stdoutEncoding: null);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  final samples = Float32List.sublistView(result.stdout as Uint8List);
  expect(samples.length / 96000, closeTo(3 / speed, .15), reason: file);
  var power = 0.0;
  for (final sample in samples) {
    power += sample * sample;
  }
  return math.sqrt(power / samples.length);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'packaged mpv applies desktop gain, volume and mute to AAC output',
    () async {
      final library = Platform.environment['LIBMPV_LIBRARY_PATH']!;
      expect(File(library).existsSync(), isTrue);
      MediaKit.ensureInitialized(libmpv: library);
      final dir = await Directory.systemTemp.createTemp('volume-check-');
      addTearDown(() => dir.delete(recursive: true));
      final input = '${dir.path}/input.m4a';
      final fixture = await Process.run('ffmpeg', [
        '-nostdin',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=997:sample_rate=48000:duration=3',
        '-ac',
        '2',
        '-c:a',
        'aac',
        '-b:a',
        '160k',
        input,
      ]);
      expect(fixture.exitCode, 0, reason: fixture.stderr.toString());
      const cases = [
        (name: 'baseline', volume: 100.0, toggles: 0),
        (name: 'custom', volume: 100.0, toggles: 0),
        (name: 'boost', volume: 100.0, toggles: 1),
        (name: 'off', volume: 100.0, toggles: 2),
        (name: 'mute', volume: 0.0, toggles: 1),
        (name: 'half', volume: 50.0, toggles: 0),
      ];
      const speeds = [1.0, 2.0];
      String output(double speed, String name) =>
          '${dir.path}/$speed-$name.wav';
      for (final speed in speeds) {
        for (final c in cases) {
          await _render(
            input,
            output(speed, c.name),
            speed: speed,
            volume: c.volume,
            toggles: c.toggles,
            gainDb: c.name == 'custom' ? 8 : 0,
          );
        }
      }
      for (final speed in speeds) {
        final levels = {
          for (final c in cases)
            c.name: await _rms(output(speed, c.name), speed),
        };
        stdout.writeln('Windows volume ${speed}x RMS $levels');
        final baseline = levels['baseline']!;
        expect(baseline, inInclusiveRange(.05, .08));
        double delta(String key) =>
            20 * math.log(levels[key]! / baseline) / math.ln10;
        expect(delta('custom'), closeTo(8, .15));
        expect(delta('boost'), closeTo(6, .15));
        expect(delta('off'), closeTo(0, .1));
        expect(delta('half'), closeTo(-18.06, .15));
        expect(levels['mute'], 0);
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
