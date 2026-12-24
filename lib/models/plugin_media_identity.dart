import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

const pluginMediaChannels = {
  'audio': 'audio',
  'video': 'drama',
  'manju': 'motion_comic',
  'manga': 'comic',
};

/// Identical on live playback and restore. Include publisher and channel even
/// when two providers use the same opaque book and chapter identifiers.
String pluginMediaBookKey(String namespace, String channel, String book) =>
    'plugin:${sha256.convert(utf8.encode(jsonEncode([namespace, channel, book])))}';

String pluginMediaChapterKey(String bookKey, String chapter) =>
    'plugin:${sha256.convert(utf8.encode(jsonEncode([bookKey, chapter])))}';
