import 'dart:isolate';

import '../models/audio_extra.dart';
import '../models/audio_time_track.dart';
import 'chapter_text_formatter.dart';

/// 在没有服务端文稿时，用章节正文 + 已有时轴反推一条**近似**字幕轨。
///
/// 背景：官方的字幕来自 TTS 合成时一并产出的时间轴
/// （`api/novel/audio/speech/text/v1`，每行形如 `[3025,0]<3025,0,0>对不起`，
/// 开头即该句起始毫秒）。没有那次合成的书就没有时间轴，官方直接 `gone`。
/// 这里给这类书补一条估算轨，代价是可能与声音差半句。
///
/// 精度分两档：
/// * 有 `/timepoints`（音频毫秒 → 段落 + 字符偏移）且段号能对上时，把字符
///   偏移换算成时间再切句，误差通常在 1 秒内；
/// * 没有可用锚点时，按字符数把句子均摊到 `[0, duration]`。
class SubtitleSynthesis {
  const SubtitleSynthesis._();

  /// 单句最长字符数：过长的句子按次要标点再切，免得一行显示不完。
  static const int maxSentenceChars = 60;

  /// 正文超过这个长度（UTF-16 code unit）时，切句放进后台 isolate。
  ///
  /// 一章几千字很常见；逐 code unit 扫描已经很快，但没必要让它占着 UI
  /// isolate。短文本（标题、弹幕）仍同步处理，不为几行字付建 isolate 的开销。
  static const int isolateThreshold = 4096;

  /// 句末标点（中英文）对应的 UTF-16 code unit。
  ///
  /// 切句和上游偏移都按 UTF-16 code unit 计数。
  static const Set<int> _sentenceEndUnits = {
    0x3002, // 。
    0xFF01, // ！
    0xFF1F, // ？
    0x0021, // !
    0x003F, // ?
    0x2026, // …
  };

  /// 右引号/右括号：应当跟在句末标点后面，而不是另起一句。
  static const Set<int> _closingQuoteUnits = {
    0x201D, // ”
    0x2019, // ’
    0x300D, // 」
    0x300F, // 』
    0xFF09, // ）
    0x0029, // )
    0x005D, // ]
    0x007D, // }
  };

  /// 长句的次要切点；保留原字符，不把 `：`/`；` 改写成 `，`。
  static const Set<int> _softUnits = {
    0xFF0C, // ，
    0x002C, // ,
    0x3001, // 、
    0xFF1B, // ；
    0x003B, // ;
    0xFF1A, // ：
    0x003A, // :
  };

  /// 结构化缓存保留了上游段号。只在每个段号都能唯一对应正文时按
  /// 段号重排，避免把跳号的 idx 当行号。无在线轨时优先用缓存的段首时间。
  static Future<SubtitleTrack> fromChapter(
    ChapterContent content, {
    required String chapterId,
    required Duration duration,
    required AudioTimeTrack anchors,
  }) async {
    final paragraphs = content.blocks
        .whereType<ChapterParagraph>()
        .where((p) => !p.isImageCaption && p.text.trim().isNotEmpty)
        .toList();
    if (paragraphs.isEmpty) return SubtitleTrack.empty;
    final text = paragraphs.map((p) => p.text).join('\n');
    final ids = <int, int>{
      for (var i = 0; i < paragraphs.length; i++) ?paragraphs[i].paraIndex: i,
    };
    final points = <AudioSyncPoint>[];
    if (anchors.isNotEmpty &&
        (anchors.novelItemId.isEmpty || anchors.novelItemId == chapterId) &&
        (anchors.textItemId.isEmpty || anchors.textItemId == chapterId) &&
        (ids.isEmpty || ids.length == paragraphs.length)) {
      for (final point in anchors.points) {
        if (!point.isBody) continue;
        final index = ids.isEmpty ? point.startPara : ids[point.startPara];
        if (index == null ||
            index < 0 ||
            index >= paragraphs.length ||
            (point.novelItemId.isNotEmpty && point.novelItemId != chapterId) ||
            point.startTime < 0 ||
            point.startTime >= duration.inMilliseconds) {
          points.clear();
          break;
        }
        points.add(
          AudioSyncPoint(
            startTime: point.startTime,
            startPara: index,
            startParaOff: point.startParaOff,
            endPara: index,
            endParaOff: paragraphs[index].text.length,
          ),
        );
      }
    }
    if (points.isEmpty) {
      for (var i = 0; i < paragraphs.length; i++) {
        final ms = paragraphs[i].startMs;
        if (ms == null ||
            ms < 0 ||
            ms >= duration.inMilliseconds ||
            (points.isNotEmpty && ms <= points.last.startTime)) {
          points.clear();
          break;
        }
        points.add(
          AudioSyncPoint(
            startTime: ms,
            startPara: i,
            startParaOff: 0,
            endPara: i,
            endParaOff: paragraphs[i].text.length,
          ),
        );
      }
    }
    return buildAsync(
      text: text,
      duration: duration,
      anchors: AudioTimeTrack(points),
    );
  }

  /// 用 [text] 和 [duration] 合成一条字幕轨。
  ///
  /// [anchors] 为空或与正文对不上时自动退回均摊。
  static SubtitleTrack build({
    required String text,
    required Duration duration,
    AudioTimeTrack? anchors,
  }) => _buildWithSentences(
    text: text,
    sentences: splitSentences(text),
    duration: duration,
    anchors: anchors,
  );

  /// [build] 的异步版本：长章节的切句在后台 isolate 完成，不阻塞 UI。
  ///
  /// 输出与 [build] 完全一致；播放链路用它。
  static Future<SubtitleTrack> buildAsync({
    required String text,
    required Duration duration,
    AudioTimeTrack? anchors,
  }) async {
    final sentences = await splitSentencesAsync(text);
    return _buildWithSentences(
      text: text,
      sentences: sentences,
      duration: duration,
      anchors: anchors,
    );
  }

  static SubtitleTrack _buildWithSentences({
    required String text,
    required List<String> sentences,
    required Duration duration,
    AudioTimeTrack? anchors,
  }) {
    if (sentences.isEmpty || duration <= Duration.zero) {
      return SubtitleTrack.empty;
    }
    final durationMs = duration.inMilliseconds;
    if (anchors == null || anchors.isEmpty) {
      return _evenlyTimed(sentences, durationMs);
    }
    final source = text.contains('\r')
        ? text.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
        : text;
    return _anchored(source, sentences, anchors, durationMs) ??
        _evenlyTimed(sentences, durationMs);
  }

  // 没有可靠锚点时沿用朗读字数，换行和句间空白不占用播放时间。
  static SubtitleTrack _evenlyTimed(List<String> sentences, int durationMs) {
    final total = sentences.fold<int>(
      0,
      (sum, sentence) => sum + sentence.length,
    );
    var spoken = 0;
    return SubtitleTrack(
      List.generate(sentences.length, (i) {
        final startMs = (durationMs * spoken / total).round();
        spoken += sentences[i].length;
        return SubtitleCue(startMs: startMs, text: sentences[i]);
      }),
    );
  }

  /// 按句末标点切句；过长的句子在次要标点处再切。
  ///
  /// 句末标点的连续串（`……`、`？！”`）连同右引号留在同一句里，
  /// 否则 `……` 会被拆成两段、`」` 会跑到下一句开头。
  static List<String> splitSentences(String text) {
    final out = <String>[];
    var start = 0;
    var pendingEnd = false;

    void flush(int end) {
      pendingEnd = false;
      if (start == end) return;
      final value = text.substring(start, end).trim();
      if (value.isEmpty) return;
      _splitLong(value, out);
    }

    for (var i = 0; i < text.length; i++) {
      final ch = text.codeUnitAt(i);
      if (ch == 0x0A || ch == 0x0D) {
        flush(i);
        start = i + 1;
        continue;
      }
      final isEnd = _sentenceEndUnits.contains(ch);
      if (pendingEnd && !isEnd && !_closingQuoteUnits.contains(ch)) {
        flush(i);
        start = i;
      }
      if (isEnd) pendingEnd = true;
    }
    flush(text.length);
    return out;
  }

  /// [splitSentences] 的异步版本：长章节放进 [Isolate.run] 切句。
  ///
  /// 输出与 [splitSentences] 完全一致；短文本仍走同步路径。
  static Future<List<String>> splitSentencesAsync(String text) {
    if (text.length < isolateThreshold) {
      return Future.value(splitSentences(text));
    }
    return Isolate.run(() => splitSentences(text));
  }

  /// 把超过 [maxSentenceChars] 的句子在次要标点处切开，分隔符留在前一段。
  static void _splitLong(String value, List<String> out) {
    if (value.length <= maxSentenceChars) {
      out.add(value);
      return;
    }
    final chunk = StringBuffer();
    var start = 0;
    for (var i = 0; i < value.length; i++) {
      if (!_softUnits.contains(value.codeUnitAt(i))) continue;
      final candidate = value.substring(start, i + 1);
      if (chunk.isNotEmpty &&
          chunk.length + candidate.length > maxSentenceChars) {
        out.add(chunk.toString());
        chunk.clear();
      }
      chunk.write(candidate);
      start = i + 1;
    }
    final rest = value.substring(start);
    if (chunk.isNotEmpty && chunk.length + rest.length > maxSentenceChars) {
      out.add(chunk.toString());
      chunk.clear();
    }
    chunk.write(rest);
    final tail = chunk.toString();
    if (tail.isNotEmpty) out.add(tail);
  }

  /// 顺序合并句首和时间点，只保留当前段及相邻的两个锚点。
  ///
  /// `AudioSyncPoint.startPara` 是上游 `<p idx>` 的段号，**不是**显示行序；
  /// 而 `contentText` 会丢掉空段落。所以只有段号恰好铺满 `0..段数-1` 时才敢
  /// 按行序使用，否则返回 null 让调用方退回均摊。
  static SubtitleTrack? _anchored(
    String text,
    List<String> sentences,
    AudioTimeTrack anchors,
    int durationMs,
  ) {
    final cues = List<SubtitleCue>.filled(
      sentences.length,
      const SubtitleCue(startMs: 0, text: ''),
      growable: true,
    );
    var written = 0;
    var sentenceStart = text.indexOf(sentences.first);
    var left = 0;
    var leftMs = 0;

    void emitThrough(int right, int rightMs) {
      while (sentenceStart >= 0 && sentenceStart <= right) {
        // 原文偏移 0 也可能在片头之后才开口，精确命中时直接用锚点时间。
        var ms = rightMs;
        if (sentenceStart < right) {
          final ratio = (sentenceStart - left) / (right - left);
          ms = (leftMs + (rightMs - leftMs) * ratio).round();
        }
        final sentence = sentences[written];
        cues[written++] = SubtitleCue(
          startMs: ms.clamp(0, durationMs),
          text: sentence,
        );
        if (written == sentences.length) {
          sentenceStart = -1;
          break;
        }
        // 切句只去掉句间空白。从上一句末尾继续找，保留换行及缩进的
        // UTF-16 偏移，也能区分原文中重复出现的句子。
        sentenceStart = text.indexOf(
          sentences[written],
          sentenceStart + sentence.length,
        );
      }
      left = right;
      leftMs = rightMs;
    }

    var para = -1;
    var start = 0;
    var end = -1;
    var chapterId = '';
    for (final point in anchors.points) {
      if (!point.isBody) continue;
      // 一条录音可能对应多章，不能把不同原著章节的同名段号拼成一章。
      if (point.novelItemId.isNotEmpty) {
        if (chapterId.isNotEmpty && chapterId != point.novelItemId) {
          return null;
        }
        chapterId = point.novelItemId;
      }
      if (point.startPara < 0) return null;
      if (point.startPara < para || point.startTime < leftMs) continue;
      final newParagraph = point.startPara != para;
      if (newParagraph) {
        // 必须逐段覆盖，跳号或越界都不能用于插值。
        if (point.startPara != para + 1 || end == text.length) return null;
        para++;
        start = end + 1;
        end = text.indexOf('\n', start);
        if (end < 0) end = text.length;
      }
      final offset = start + point.startParaOff.clamp(0, end - start);
      // 同一段重复或倒序的锚点保留首次出现的时间。
      if (!newParagraph && offset <= left) continue;
      emitThrough(offset, point.startTime);
    }
    if (end != text.length) return null;
    emitThrough(text.length, durationMs);
    return written == sentences.length ? SubtitleTrack(cues) : null;
  }
}
