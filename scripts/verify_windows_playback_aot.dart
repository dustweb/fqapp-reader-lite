import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';

Future<void> _until(FutureOr<bool> Function() condition, String stage) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!(await condition())) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('Playback verification timed out: $stage');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<void> main() async {
  final sw = Stopwatch()..start();
  void logStage(String label) => stdout.writeln(
    '[windows_playback_aot +${sw.elapsedMilliseconds}ms] $label',
  );

  final source = Platform.environment['FQAPP_TEST_MEDIA'];
  if (source == null || source.isEmpty) {
    throw StateError('FQAPP_TEST_MEDIA must point to a synthetic media clip');
  }
  final libmpvPath =
      Platform.environment['LIBMPV_LIBRARY_PATH'] ??
      File(
        '${Directory.current.path}/build/windows/x64/runner/Release/libmpv-2.dll',
      ).path;

  logStage('init start (libmpv=$libmpvPath, source=$source)');
  MediaKit.ensureInitialized(libmpv: libmpvPath);
  logStage('MediaKit.ensureInitialized done');

  final player = Player(
    configuration: const PlayerConfiguration(
      vo: 'null',
      logLevel: MPVLogLevel.warn,
    ),
  );
  final errors = <String>[];
  final errorSub = player.stream.error.listen((e) {
    errors.add(e);
    stderr.writeln('[windows_playback_aot] mpv error: $e');
  });
  final logSub = player.stream.log.listen((log) {
    stdout.writeln(
      '[windows_playback_aot] mpv [${log.level}] ${log.prefix}: ${log.text}',
    );
  });

  try {
    final native = player.platform as NativePlayer;
    await native.setProperty('ao', 'null');
    // media_kit defaults to vid=no without a VideoController; enable video
    // before open() so silent video-only synthetic clips are not aborted by mpv
    // with "No video or audio streams selected".
    await native.setProperty('vid', 'auto');
    logStage('setProperty ao=null, vid=auto done');

    await player.open(Media(source), play: false);
    await _until(() => player.state.duration > Duration.zero, 'duration');
    logStage('duration ready (${player.state.duration})');

    await player.play();
    await _until(
      () => player.state.position.inMilliseconds >= 200,
      'play position >= 200ms',
    );
    logStage('play advanced (${player.state.position})');

    await player.pause();
    await _until(() => !player.state.playing, 'pause');
    logStage('pause done (pos=${player.state.position})');

    await player.seek(const Duration(milliseconds: 500));
    logStage('seek 500ms done (pos=${player.state.position})');

    await player.setRate(1.25);
    logStage('setRate 1.25 done');

    await player.play();
    await _until(() => player.state.completed, 'completed');
    logStage('completed (pos=${player.state.position})');

    if (errors.isNotEmpty) {
      throw StateError('mpv reported playback errors: $errors');
    }

    await player.stop();
    await _until(
      () async => await native.getProperty('idle-active') == 'yes',
      'idle before dispose',
    );
    logStage('idle-active=yes before dispose');
  } finally {
    await errorSub.cancel();
    await logSub.cancel();
    await player.dispose();
    logStage('dispose done');
    // media_kit 1.2.6 schedules mpv_terminate_destroy 5s after dispose.
    // Wait past that window to prove delayed native teardown does not crash.
    await Future<void>.delayed(const Duration(seconds: 6));
    logStage('delayed teardown window survived (+6s)');
  }
  logStage('PASS: desktop libmpv playback verification succeeded');
}
