import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/native_player.dart';

void main() {
  const primary = 'https://media.example.test/first';
  const backup = 'https://other.example.test/second';
  const net = NativePlaybackException('network', errorCode: 2001);
  EpisodeSource parse({String key = 'k', int? size}) =>
      EpisodeSource.fromResponse({
        'video_url': primary,
        'key_hex': key,
        'variants': [
          {
            'name': '720P',
            'url': primary,
            'key_hex': 'k',
            'bitrate_bps': '1600000',
            'size_bytes': size,
            'backup_urls': [primary, 'file:///bad', backup],
          },
        ],
      });
  test('network failure can use each valid alternate once', () {
    final source = parse();
    final next = source.backupFor(net)!;
    expect(next.url, backup);
    expect(next.variants.single.url, backup);
    expect(next.keyHex, source.keyHex);
    expect(next.backupFor(net), isNull);
    expect(parse(key: 'other').backupFor(net), isNull);
    expect(
      source
          .backupFor(
            const NativePlaybackException('timeout', httpStatusCode: 504),
          )
          ?.url,
      backup,
    );
  });
  test('decoder, client errors and explicit limits keep original recovery', () {
    for (final error in const [
      NativePlaybackException(
        'decoder',
        errorCode: 4003,
        isVideoDecoderError: true,
      ),
      NativePlaybackException('denied', httpStatusCode: 403),
      NativePlaybackException('limited', httpStatusCode: 429),
    ]) {
      expect(parse().backupFor(error), isNull);
    }
  });
  test(
    'use reported size first and label estimates only when duration exists',
    () {
      final variant = parse().variants.single;
      expect(variant.qualityLabel, '720P · 1.60 Mbps');
      expect(variant.downloadLabel(Duration.zero), '720P');
      expect(
        variant.downloadLabel(const Duration(seconds: 60)),
        '720P · 本集约12.0 MB',
      );
      expect(
        parse(size: 3500000).variants.single.downloadLabel(Duration.zero),
        '720P · 本集3.5 MB',
      );
    },
  );
}
