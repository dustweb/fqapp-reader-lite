import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/desktop_listening_volume.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlayerPanelPreferences.setDefaultMute(false);
    PlayerPanelPreferences.resetVolumeForTesting();
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    DesktopListeningVolume.resetForTest();
    PlayerPanelPreferences.setDefaultMute(false);
    PlayerPanelPreferences.resetVolumeForTesting();
  });

  test('never-adjusted volume keeps the previous full level', () {
    expect(PlayerPanelPreferences.volumeLevel, 1.0);
    expect(PlayerPanelPreferences.playbackVolume, 1.0);
    PlayerPanelPreferences.setDefaultMute(true);
    expect(PlayerPanelPreferences.playbackVolume, 0.0);
  });

  test('unmuting restores the chosen level instead of full volume', () {
    PlayerPanelPreferences.setDefaultMute(true);
    PlayerPanelPreferences.selectVolume(.3);
    expect(PlayerPanelPreferences.defaultMute, isFalse);
    expect(PlayerPanelPreferences.playbackVolume, .3);

    PlayerPanelPreferences.selectVolume(0);
    expect(PlayerPanelPreferences.defaultMute, isTrue);
    expect(PlayerPanelPreferences.playbackVolume, 0.0);
    // Muting keeps the level that unmuting goes back to.
    expect(PlayerPanelPreferences.volumeLevel, .3);
  });

  test('a deliberate 50% desktop setting survives mute and reload', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    SharedPreferences.setMockInitialValues({
      PlayerPanelPreferences.volumeLevelKey: .5,
    });
    await PlayerPanelPreferences.loadVolumeLevel();
    PlayerPanelPreferences.setDefaultMute(true);
    expect(PlayerPanelPreferences.takeUnmuteLevel(), .5);
    expect(PlayerPanelPreferences.playbackVolume, 0);
    PlayerPanelPreferences.setDefaultMute(false);
    expect(PlayerPanelPreferences.playbackVolume, .5);
  });

  test(
    'only the legacy desktop half level is eligible for a one-time hint',
    () async {
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        for (final level in [.23, .49, .5, .51, 1.0]) {
          PlayerPanelPreferences.resetVolumeForTesting();
          SharedPreferences.setMockInitialValues({
            PlayerPanelPreferences.volumeLevelKey: level,
          });
          await PlayerPanelPreferences.loadVolumeLevel();
          PlayerPanelPreferences.setDefaultMute(true);
          expect(PlayerPanelPreferences.claimVolumeHint(), isFalse);
          PlayerPanelPreferences.setDefaultMute(false);
          expect(
            PlayerPanelPreferences.claimVolumeHint(),
            platform != TargetPlatform.android && level == .5,
          );
          expect(PlayerPanelPreferences.claimVolumeHint(), isFalse);
          expect(PlayerPanelPreferences.playbackVolume, level);
          await Future<void>.delayed(Duration.zero);
        }
      }
    },
  );

  test('a newly selected 50% never triggers an upgrade hint', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    PlayerPanelPreferences.selectVolume(.5);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    PlayerPanelPreferences.resetVolumeForTesting();
    await PlayerPanelPreferences.loadVolumeLevel();
    expect(PlayerPanelPreferences.playbackVolume, .5);
    expect(PlayerPanelPreferences.claimVolumeHint(), isFalse);
  });

  test('late preference reads preserve desktop adjustments and mute', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    SharedPreferences.setMockInitialValues({
      PlayerPanelPreferences.volumeLevelKey: .7,
      DesktopListeningVolume.key: .6,
    });
    final video = PlayerPanelPreferences.loadVolumeLevel();
    final listening = DesktopListeningVolume.load();
    PlayerPanelPreferences.selectVolume(.26);
    DesktopListeningVolume.select(0);
    await Future.wait([video, listening]);
    expect(PlayerPanelPreferences.takeUnmuteLevel(), .26);
    expect(DesktopListeningVolume.level.value, 0);
    expect(DesktopListeningVolume.unmute(), .6);
  });

  test(
    'first mobile unmute without a chosen level goes to 50%, then sticks',
    () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      PlayerPanelPreferences.setDefaultMute(true);
      expect(
        PlayerPanelPreferences.takeUnmuteLevel(),
        PlayerPanelPreferences.firstUnmuteLevel,
      );
      PlayerPanelPreferences.setDefaultMute(false);
      // The next episode / new player keeps 50% instead of full volume.
      expect(PlayerPanelPreferences.playbackVolume, .5);
    },
  );

  test('unmute returns to a level chosen earlier', () {
    PlayerPanelPreferences.selectVolume(.8);
    PlayerPanelPreferences.selectVolume(0);
    expect(PlayerPanelPreferences.takeUnmuteLevel(), .8);
  });

  test('tiny values passed while dragging to zero are not remembered', () {
    PlayerPanelPreferences.selectVolume(.4);
    PlayerPanelPreferences.selectVolume(.01);
    expect(PlayerPanelPreferences.defaultMute, isFalse);
    expect(PlayerPanelPreferences.volumeLevel, .4);
  });

  test('mute listeners see the selected level when sound comes back', () {
    final levels = <double>[];
    void record() => levels.add(PlayerPanelPreferences.playbackVolume);
    final mute = PlayerPanelPreferences.defaultMuteListenable;
    mute.addListener(record);
    addTearDown(() => mute.removeListener(record));

    PlayerPanelPreferences.setDefaultMute(true);
    PlayerPanelPreferences.selectVolume(.4);
    PlayerPanelPreferences.selectVolume(0);
    PlayerPanelPreferences.selectVolume(.01);
    expect(levels, [0, .4, 0, .01]);
    expect(PlayerPanelPreferences.volumeLevel, .4);
  });

  test('the chosen level is persisted and loaded on the next start', () async {
    PlayerPanelPreferences.selectVolume(.6);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getDouble(PlayerPanelPreferences.volumeLevelKey), .6);

    PlayerPanelPreferences.resetVolumeForTesting();
    expect(PlayerPanelPreferences.volumeLevel, 1.0);
    await PlayerPanelPreferences.loadVolumeLevel();
    expect(PlayerPanelPreferences.volumeLevel, .6);
  });
}
