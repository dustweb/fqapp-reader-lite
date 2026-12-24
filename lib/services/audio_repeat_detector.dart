import '../models/audio_extra.dart';
import 'audio_playback_choice.dart';

/// 只比较同一音色相邻两章的原始字幕。保留上一章的首尾，不保存正文。
class AudioRepeatDetector {
  ({
    String book,
    String tone,
    String id,
    int index,
    int duration,
    List<SubtitleCue> head,
    List<SubtitleCue> tail,
  })?
  _previous;
  static final _punctuation = RegExp(r'[，。！？、,.!?：:“”「」\s]');

  AudioSkipPoints observe({
    required String book,
    required String tone,
    required String id,
    required int index,
    required Duration duration,
    required SubtitleTrack track,
  }) {
    final ms = duration.inMilliseconds;
    final cues = track.cues;
    if (ms < 60000 || cues.length < 5 || cues.last.startMs > ms) {
      return AudioSkipPoints.none;
    }
    final last = _previous;
    final current = (
      book: book,
      tone: tone,
      id: id,
      index: index,
      duration: ms,
      head: cues.take(21).toList(),
      tail: cues.reversed.take(21).toList(),
    );
    _previous = current;
    if (last == null ||
        last.id == id ||
        last.book != book ||
        last.tone != tone ||
        last.index + 1 != index) {
      return AudioSkipPoints.none;
    }

    int match(bool intro) {
      final a = intro ? last.head : last.tail;
      final b = intro ? current.head : current.tail;
      var characters = 0;
      var count = 0;
      for (; count < a.length && count < b.length; count++) {
        final line = b[count].text.replaceAll(_punctuation, '');
        if (line.isEmpty ||
            ((b[count].startMs - b.first.startMs) -
                        (a[count].startMs - a.first.startMs))
                    .abs() >
                1200 ||
            line != a[count].text.replaceAll(_punctuation, '')) {
          break;
        }
        characters += line.runes.length;
      }
      // 整章相同、只匹配一句或文字过短时不冒险截断。
      if (count < 2 ||
          characters < 16 ||
          count >= a.length ||
          count >= b.length) {
        return 0;
      }
      int boundary(List<SubtitleCue> list, int length) {
        if (intro && list.first.startMs > 5000) return 0;
        final offset = intro
            ? list[count].startMs
            : length - list[count - 1].startMs;
        if (offset < 3000 || offset > 90000 || offset * 5 > length) return 0;
        return offset;
      }

      final before = boundary(a, last.duration);
      final now = boundary(b, ms);
      if (before == 0 || now == 0 || (before - now).abs() > 1200) return 0;
      return now ~/ 1000;
    }

    return AudioSkipPoints(
      introSeconds: match(true),
      outroSeconds: match(false),
    );
  }
}
