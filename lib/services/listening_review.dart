import 'dart:convert';

import '../models/audio_extra.dart';

enum ReviewKind {
  recap('前情回顾', '用三句话梳理最近发生的事'),
  chapter('本章摘要', '概括本章已听部分的主要事件'),
  people('人物关系', '只说明指定人物之间有明确证据的关系，没有证据时回答资料不足');

  const ReviewKind(this.label, this.instruction);
  final String label;
  final String instruction;
}

/// Session-only transcript. A line qualifies when playback spans both its
/// beginning and the next timestamp. No interpolation across seek gaps.
class ListeningReview {
  final _heard = <({String book, String chapter, int end, String text})>[];
  int? _last;
  int _start = 0;
  SubtitleTrack? _track;
  String? _chapter;
  String? _book;
  void interrupt() {
    _last = null;
    _track = null;
  }

  void observe(
    String book,
    String chapter,
    SubtitleTrack track,
    Duration position,
  ) {
    final now = position.inMilliseconds;
    final prev = _last;
    _last = now;
    if (prev == null ||
        now < prev ||
        now - prev > 3000 ||
        _track != track ||
        _chapter != chapter ||
        _book != book) {
      _start = now;
      _track = track;
      _book = book;
      _chapter = chapter;
      return;
    }
    final current = track.indexAt(position);
    final previous = track.indexAt(Duration(milliseconds: prev));
    for (var i = previous < 0 ? 0 : previous; i < current; i++) {
      final end = track.cues[i + 1].startMs;
      final cue = track.cues[i];
      if (end <= prev || cue.startMs < _start) continue;
      final text = cue.text.trim();
      if (end <= cue.startMs || text.isEmpty || text.length > 500) continue;
      final line = (book: book, chapter: chapter, end: end, text: text);
      _heard.remove(line);
      _heard.add(line);
      if (_heard.length > 300) _heard.removeAt(0);
    }
  }

  List<String> excerpt(
    String book,
    List<String> order,
    int index,
    Duration position,
    ReviewKind kind,
  ) {
    if (index < 0 || index >= order.length) return [];
    final earlier = kind == ReviewKind.chapter
        ? <String>{}
        : order.take(index).toSet();
    final lines = <String>[];
    var remaining = 4000;
    for (final h in _heard.reversed) {
      if (h.book != book) continue;
      if (h.chapter == order[index]) {
        if (h.end > position.inMilliseconds) continue;
      } else if (!earlier.contains(h.chapter)) {
        continue;
      }
      remaining -= h.text.length;
      if (remaining < 0) break;
      lines.add(h.text);
    }
    return lines.reversed.toList();
  }

  static String parse(String raw, List<String> lines) {
    final decoded = jsonDecode(
      raw
          .trim()
          .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
          .replaceFirst(RegExp(r'\s*```$'), ''),
    );
    final points = decoded is Map ? decoded['points'] : null;
    if (points is! List) throw const FormatException();
    final result = <String>[];
    for (final p in points.take(5)) {
      if (p is! Map) continue;
      final i = p['line'], text = p['text'];
      if (i is! int ||
          i < 0 ||
          i >= lines.length ||
          text is! String ||
          text.trim().isEmpty ||
          text.length > 160) {
        continue;
      }
      result.add('${text.trim()}\n「${lines[i]}」');
    }
    return result.isEmpty ? '已听内容中没有足够线索。' : result.join('\n\n');
  }
}
