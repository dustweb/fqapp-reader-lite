import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;

import 'audio_playback_choice.dart';

/// 只认已下载的同版 MP3 帧。限制两端读入量，不上传音频或解码整本书。
Future<AudioSkipPoints> matchLocalAudio(
  String previous,
  String current,
  Duration duration,
) async {
  if (previous == current || duration.inSeconds < 60) {
    return AudioSkipPoints.none;
  }
  try {
    return await Isolate.run(() => _match(previous, current, duration));
  } on Exception {
    return AudioSkipPoints.none;
  }
}

typedef _Frame = ({int rate, Uint8List data});

List<_Frame> _frames(String path, bool tail) {
  final file = File(path).openSync();
  try {
    const limit = 1024 * 1024;
    final length = file.lengthSync();
    if (tail && length > limit) file.setPositionSync(length - limit);
    final data = file.readSync(limit);
    final out = <_Frame>[];
    const rates = [44100, 48000, 32000];
    const kbps = [
      0,
      32,
      40,
      48,
      56,
      64,
      80,
      96,
      112,
      128,
      160,
      192,
      224,
      256,
      320,
      0,
    ];
    // MPEG-1 Layer III, 1152 samples/frame. Reject malformed runs and
    // unrecognised containers instead of estimating from byte offsets.
    var offset = 0;
    if (!tail &&
        data.length >= 10 &&
        data[0] == 73 &&
        data[1] == 68 &&
        data[2] == 51) {
      offset =
          10 + data.sublist(6, 10).fold<int>(0, (a, b) => a * 128 + (b & 127));
    }
    while (offset + 4 <= data.length) {
      final flags = data[offset + 2];
      final ri = (flags >> 2) & 3;
      final bit = kbps[flags >> 4];
      if (data[offset] != 255 ||
          (data[offset + 1] & 0xfe) != 0xfa ||
          ri == 3 ||
          bit == 0) {
        if (!tail || out.length > 1) break;
        out.clear();
        offset++;
        continue;
      }
      final rate = rates[ri];
      final end = offset + 144000 * bit ~/ rate + ((flags >> 1) & 1);
      if (end > data.length) break;
      out.add((rate: rate, data: Uint8List.sublistView(data, offset, end)));
      offset = end;
    }
    if (tail && data.length - offset > 128) return [];
    return tail ? out.reversed.toList() : out;
  } finally {
    file.closeSync();
  }
}

AudioSkipPoints _match(String previous, String current, Duration duration) {
  int seconds(bool tail) {
    final a = _frames(previous, tail), b = _frames(current, tail);
    if (a.isEmpty || b.isEmpty) return 0;
    var n = 0;
    final rate = b.first.rate;
    final variation = <int>{};
    while (n < a.length &&
        n < b.length &&
        b[n].rate == rate &&
        listEquals(a[n].data, b[n].data)) {
      final frame = b[n].data;
      variation.add(Object.hashAll(frame.skip(40).take(64)));
      n++;
    }
    final s = n * 1152 ~/ rate;
    if (n == a.length ||
        n == b.length ||
        variation.length < 24 ||
        s < 3 ||
        s > 90 ||
        s * 5 > duration.inSeconds) {
      return 0;
    }
    return s;
  }

  return AudioSkipPoints(
    introSeconds: seconds(false),
    outroSeconds: seconds(true),
  );
}
