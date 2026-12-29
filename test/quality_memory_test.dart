import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/quality_memory.dart';

void main() {
  setUp(() {
    QualityMemory.clearForTesting();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(QualityMemory.clearForTesting);

  test('remembers a quality name per series key', () {
    expect(QualityMemory.nameFor('a'), isNull);
    QualityMemory.remember('a', '360P');
    expect(QualityMemory.nameFor('a'), '360P');
    expect(QualityMemory.nameFor('b'), isNull);
  });

  test('a later choice overwrites the earlier one', () {
    QualityMemory.remember('a', '360P');
    QualityMemory.remember('a', '720P');
    expect(QualityMemory.nameFor('a'), '720P');
  });

  test('clear drops every remembered choice', () {
    QualityMemory.remember('a', '360P');
    QualityMemory.clearForTesting();
    expect(QualityMemory.nameFor('a'), isNull);
  });

  EpisodeVariant tier(String name, int shortEdge, {int height = 0}) =>
      EpisodeVariant(
        name: name,
        url: 'url-$name',
        keyHex: 'key-$name',
        height: height,
        qualityHeight: shortEdge,
      );
  final hd = tier('高清', 720, height: 1280);
  final full = tier('超清', 1080, height: 1920);
  final sd = tier('480P', 0);
  final source = EpisodeSource('default', '', [sd, full, hd]);

  test(
    'old, malformed and missing preferences keep the upstream default',
    () async {
      for (final value in [null, 'obsolete', 720]) {
        SharedPreferences.setMockInitialValues({
          'drama_playback_quality': ?value,
        });
        await QualityMemory.load();
        expect(QualityMemory.preference.value, DramaPlaybackQuality.automatic);
        expect(QualityMemory.select('a', source), isNull);
      }
    },
  );

  test('latest setting survives restart, per-series choices do not', () async {
    await Future.wait([
      QualityMemory.setPreference(DramaPlaybackQuality.p480),
      QualityMemory.setPreference(DramaPlaybackQuality.p720),
    ]);
    QualityMemory.remember('a', '超清', qualityHeight: 1080);
    expect(QualityMemory.select('a', source), full);
    expect(QualityMemory.select('b', source), hd);
    QualityMemory.clearForTesting();
    SharedPreferences.resetStatic();
    await QualityMemory.load();
    expect(QualityMemory.select('a', source), hd);
    expect(QualityMemory.select('a', source, applyDefault: false), isNull);
    QualityMemory.remember('a', '超清');
    await QualityMemory.setPreference(DramaPlaybackQuality.p360);
    expect(QualityMemory.nameFor('a'), isNull);
    expect(QualityMemory.select('a', source), sd);
  });

  test(
    'choose by short edge and fall back for only the missing episode',
    () async {
      await QualityMemory.setPreference(DramaPlaybackQuality.highest);
      expect(QualityMemory.select('a', source), full);
      QualityMemory.remember('a', '高清', qualityHeight: 720);
      final missing = EpisodeSource('default', '', [full, sd]);
      expect(QualityMemory.select('a', missing), sd);
      final portrait = tier('竖屏', 0, height: 1280);
      final renamed = EpisodeSource('default', '', [full, portrait, sd]);
      expect(QualityMemory.select('a', renamed), portrait);
      expect(QualityMemory.select('a', source), hd);
      expect(QualityMemory.nameFor('a'), '高清');
    },
  );

  test('540P 优先选本集对应档，缺档回退到 480P，下一集重新匹配', () async {
    await QualityMemory.setPreference(DramaPlaybackQuality.p540);
    for (final medium in [
      tier('标清', 540),
      tier('540P', 0),
      tier('竖屏', 0, height: 960),
      tier('横屏', 0, height: 540),
    ]) {
      final available = EpisodeSource('default', '', [hd, medium, sd]);
      expect(QualityMemory.select('a', available), medium);
      expect(QualityMemory.select('a', source), sd);
    }
  });

  test('single stream and unknown tiers retain a usable source', () async {
    final unknown = tier('原画', 0);
    final tiers = EpisodeSource('default', '', [unknown]);
    await QualityMemory.setPreference(DramaPlaybackQuality.p720);
    expect(QualityMemory.select('a', tiers), isNull);
    await QualityMemory.setPreference(DramaPlaybackQuality.highest);
    expect(QualityMemory.select('a', tiers), unknown);
    expect(QualityMemory.select('a', const EpisodeSource('only')), isNull);
  });
}
