import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/audio_extra.dart';
import '../../services/audio_page_theme.dart';
import 'audio_subtitle_lines.dart';

/// Non-draggable subtitles with either compact rows or full-length cues.
class AudioSubtitleScroller extends StatefulWidget {
  const AudioSubtitleScroller({
    super.key,
    required this.track,
    required this.position,
    required this.viewportHeight,
    this.realBook = false,
    this.duration = Duration.zero,
    this.fontSize = 16,
    this.startLine = 1,
    this.statusText = '',
    this.onSeek,
    this.currentLineKey = const Key('audio-subtitle-current'),
  });

  final SubtitleTrack track;
  final ValueChanged<int>? onSeek;
  final Duration position;
  final double viewportHeight;

  /// Compact listening-page rows, shared by both voice families. The parent
  /// supplies edge fading; row height scales with the system text size.
  final bool realBook;
  final Duration duration;
  final double fontSize;
  final int startLine;
  final String statusText;
  final Key currentLineKey;

  /// 真人讲书的固定行高（样稿）。
  static const double realRowHeight = 40;

  /// 真人讲书当前句字号（官方 `AudioPlaySubtitleView` 的 `n` 默认 20sp）。
  static const double realCurrentFontSize = 20;

  static const Curve officialCurve = _AccelerateDecelerateCurve();

  static Duration animationFor(double deltaPx) =>
      Duration(milliseconds: deltaPx.abs().truncate().clamp(300, 600));

  @override
  State<AudioSubtitleScroller> createState() => _AudioSubtitleScrollerState();
}

class _AccelerateDecelerateCurve extends Curve {
  const _AccelerateDecelerateCurve();

  @override
  double transformInternal(double t) => 0.5 - 0.5 * math.cos(math.pi * t);
}

/// Fixed-height inline rows only need the current source block and its
/// neighbours. Keep overlapping blocks when reading across a boundary.
class _InlineRows {
  _InlineRows(this.source, this.layout);

  final SubtitleTrack source;
  final SubtitleTrack Function(int start, int end) layout;
  static const _blockSize = 16;
  final _blocks = <int, SubtitleTrack>{};
  int _block = -1;
  SubtitleTrack _rows = SubtitleTrack.empty;
  bool _complete = false;

  SubtitleTrack at(Duration position, int margin) {
    if (_complete) return _rows;
    final count = source.cues.length;
    if (count <= 2 * _blockSize) {
      _complete = true;
      return _rows = layout(0, count);
    }
    final block = math.max(0, source.indexAt(position)) ~/ _blockSize;
    final first = math.max(0, block - 1);
    final last = math.min((count - 1) ~/ _blockSize, block + 1);
    if (block != _block) {
      _block = block;
      _blocks.removeWhere((i, _) => i < first || i > last);
      for (var i = first; i <= last; i++) {
        final start = i * _blockSize;
        _blocks.putIfAbsent(
          i,
          () => layout(start, math.min(count, start + _blockSize)),
        );
      }
      _rows = SubtitleTrack([
        for (var i = first; i <= last; i++) ..._blocks[i]!.cues,
      ]);
    }
    final index = _rows.indexAt(position);
    // Empty or punctuation-only cues can disappear during line breaking.
    // Never leave a hole or highlight the wrong line at a window edge.
    if ((first > 0 && index < margin) ||
        ((last + 1) * _blockSize < count &&
            _rows.cues.length - index <= margin)) {
      _blocks.clear();
      _complete = true;
      _rows = layout(0, count);
    }
    return _rows;
  }
}

/// Variable-height manuscript cues are positioned relative to the playing
/// cue. Only rows near that origin need a measured height.
class _ManuscriptRows {
  _ManuscriptRows(this.cues, this.width, this.style, this.painter);

  final List<SubtitleCue> cues;
  final double width;
  final TextStyle style;
  final TextPainter painter;
  final _heights = <int, double>{};

  double measure(String text) {
    painter.text = TextSpan(text: text, style: style);
    painter.layout(maxWidth: width);
    return painter.height;
  }

  double height(int i) => _heights.putIfAbsent(i, () => measure(cues[i].text));

  /// Measure adjacent steps exactly, even when a tall cue fills the screen.
  /// For a seek outside the measured window, only direction matters.
  double? distance(int from, int to) {
    if ((from - to).abs() > 1 &&
        (!_heights.containsKey(from) || !_heights.containsKey(to))) {
      return null;
    }
    var pixels = 0.0;
    for (var i = math.min(from, to); i < math.max(from, to); i++) {
      pixels += height(i);
    }
    return from < to ? pixels : -pixels;
  }

  void retain(int first, int end) {
    _heights.removeWhere((i, _) => i < first || i >= end);
  }
}

class _AudioSubtitleScrollerState extends State<AudioSubtitleScroller>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scroll;
  Object? _layoutKey;
  Duration? _syncedPosition;
  Record? _rowsKey;
  Widget? _rows;
  _InlineRows? _inline;
  SubtitleTrack _lines = SubtitleTrack.empty;
  _ManuscriptRows? _manuscript;
  double _singleLineHeight = 0;
  double _offset = 0;
  int _shownIndex = -1;
  bool _syncing = false;

  double get _baseOffset => _singleLineHeight * (widget.startLine - 1);

  @override
  void initState() {
    super.initState();
    _scroll = AnimationController.unbounded(vsync: this)
      ..addListener(() {
        if (_syncing) {
          _offset = _scroll.value;
        } else {
          setState(() => _offset = _scroll.value);
        }
      });
  }

  @override
  void dispose() {
    _manuscript?.painter.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _prepareLayout(
    double width,
    TextStyle style,
    TextScaler scaler,
    TextDirection direction,
    Locale? locale,
  ) {
    _manuscript?.painter.dispose();
    _manuscript = null;
    if (widget.realBook) {
      _singleLineHeight =
          AudioSubtitleScroller.realRowHeight *
          scaler.scale(widget.fontSize) /
          widget.fontSize;
      _inline = _InlineRows(
        widget.track,
        (start, end) => layoutInlineSubtitleLines(
          track: widget.track,
          startCue: start,
          endCue: end,
          width: width,
          style: style,
          textScaler: scaler,
          textDirection: direction,
          locale: locale,
          duration: widget.duration,
        ),
      );
    } else {
      _inline = null;
      _lines = widget.track;
      final manuscript = _ManuscriptRows(
        _lines.cues,
        width,
        style,
        TextPainter(
          textDirection: direction,
          textScaler: scaler,
          locale: locale,
        ),
      );
      _manuscript = manuscript;
      _singleLineHeight = manuscript.measure('\u5b57');
    }
  }

  void _updateWindow(_InlineRows inline, {required bool reset}) {
    final visible = (widget.viewportHeight / _singleLineHeight).ceil();
    final next = inline.at(widget.position, visible + widget.startLine);
    if (identical(next, _lines)) return;
    if (!reset && _shownIndex >= 0) {
      final previous = _lines.cues[_shownIndex];
      final anchor = next.cues.indexOf(previous);
      if (anchor >= 0) {
        // Rebase the running animation to the same physical row.
        _scroll.value = _offset + (anchor - _shownIndex) * _singleLineHeight;
      } else {
        final direction = widget.position.inMilliseconds < previous.startMs
            ? -1
            : 1;
        _scroll.value =
            (next.indexAt(widget.position) - direction) * _singleLineHeight;
      }
    }
    _shownIndex = -1;
    _lines = next;
    _rowsKey = null;
  }

  void _syncLayout(
    double width,
    TextStyle style,
    TextScaler scaler,
    TextDirection direction,
    Locale? locale,
  ) {
    final key = (
      widget.track,
      width,
      style,
      scaler,
      direction,
      locale,
      widget.realBook,
      widget.realBook ? widget.duration : Duration.zero,
      widget.fontSize,
      widget.realBook ? widget.viewportHeight : 0.0,
      widget.startLine,
    );
    final changed = _layoutKey != key;
    // Animation frames only change the paint offset. Reuse the selected rows
    // until either the playback position or a layout input actually changes.
    if (!changed && widget.position == _syncedPosition) return;
    _syncedPosition = widget.position;
    _syncing = true;
    try {
      if (changed) {
        _layoutKey = key;
        _prepareLayout(width, style, scaler, direction, locale);
      }
      final inline = _inline;
      if (inline != null) _updateWindow(inline, reset: changed);
      final index = _lines.indexAt(widget.position);
      final target = inline == null || index < 0
          ? 0.0
          : index * _singleLineHeight;
      if (changed || index < 0) {
        _scroll.value = target;
        _offset = target;
      } else if (index != _shownIndex) {
        final manuscript = _manuscript;
        if (manuscript != null) {
          // Move the origin to the new cue without moving the visible rows.
          // Preserve the unfinished part of any previous scroll.
          final shift = manuscript.distance(math.max(0, _shownIndex), index);
          _scroll.value = shift == null
              ? (_shownIndex - index).sign * _singleLineHeight
              : _offset - shift;
        }
        // A paused seek may be the last update. Retarget in-flight animations
        // rather than depending on another player tick to catch up.
        var delta = target - _offset;
        // For distant jumps the intervening rows have not been spoken.
        // Show the destination immediately and animate the last row only.
        final top = _baseOffset + delta;
        if ((inline != null || (index - _shownIndex).abs() > 1) &&
            (top < 0 || top + _singleLineHeight > widget.viewportHeight)) {
          delta = (delta.sign * _singleLineHeight)
              .clamp(
                -_baseOffset,
                math.max(
                  0.0,
                  widget.viewportHeight - _singleLineHeight - _baseOffset,
                ),
              )
              .toDouble();
          _scroll.value = target - delta;
        }
        if (delta.abs() < 0.5) {
          _scroll.value = target;
        } else {
          _scroll.animateTo(
            target,
            duration: AudioSubtitleScroller.animationFor(delta),
            curve: AudioSubtitleScroller.officialCurve,
          );
        }
      }
      _shownIndex = index;
    } finally {
      _syncing = false;
    }
  }

  TextStyle _textStyle(BuildContext context) {
    return DefaultTextStyle.of(context).style.copyWith(
      inherit: false,
      color: AudioPageThemeScope.of(context).ink,
      fontSize: widget.fontSize,
      fontWeight: FontWeight.w400,
      // Use font metrics, not Material body text's line/letter spacing.
      height: kTextHeightNone,
      letterSpacing: 0,
      wordSpacing: 0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    final style = _textStyle(context);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.maxWidth.isFinite || constraints.maxWidth <= 0) {
          return const SizedBox.shrink();
        }
        _syncLayout(constraints.maxWidth, style, scaler, direction, locale);
        if (_lines.isEmpty ||
            (_shownIndex < 0 && _lines.cues.first.endMs != null)) {
          return _statusLine(style);
        }
        final key = (
          _layoutKey,
          _shownIndex,
          _offset,
          widget.viewportHeight,
          widget.startLine,
          widget.currentLineKey,
          widget.onSeek != null,
        );
        if (_rowsKey == key && _rows != null) return _rows!;
        _rowsKey = key;
        final rows = <Widget>[];
        final manuscript = _manuscript;
        final contentTop = _offset - _baseOffset;
        var i = math.max(0, _shownIndex);
        var top = -contentTop;
        if (manuscript == null) {
          i = math.max(0, (contentTop / _singleLineHeight).ceil() - 1);
          top += i * _singleLineHeight;
        } else {
          // Walk back through the visible part of the previous cues.
          while (i > 0 && top >= 0) {
            top -= manuscript.height(--i);
          }
        }
        final first = i;
        for (; i < _lines.cues.length && top < widget.viewportHeight; i++) {
          final height = manuscript?.height(i) ?? _singleLineHeight;
          rows.add(
            _rowAt(
              i,
              top: top,
              height: height,
              style: style,
              theme: theme,
              scaler: scaler,
              direction: direction,
              locale: locale,
            ),
          );
          top += height;
        }
        manuscript?.retain(first, i);
        return _rows = ClipRect(
          child: ExcludeSemantics(
            excluding: widget.onSeek == null,
            child: Stack(children: rows),
          ),
        );
      },
    );
  }

  Widget _statusLine(TextStyle style) {
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        // 真人讲书整块有 24dp 渐隐，状态文案要避开它。
        padding: EdgeInsets.only(top: widget.realBook ? 24 : 0),
        child: Text(
          widget.statusText,
          key: const Key('audio-subtitle-status'),
          style: style,
        ),
      ),
    );
  }

  Widget _rowAt(
    int index, {
    required double top,
    required double height,
    required TextStyle style,
    required AudioPageTheme theme,
    required TextScaler scaler,
    required TextDirection direction,
    required Locale? locale,
  }) {
    final highlighted = index == _shownIndex;
    final text = Text(
      _lines.cues[index].text,
      key: highlighted ? widget.currentLineKey : null,
      style: highlighted
          ? widget.realBook
                ? style.copyWith(
                    fontSize: AudioSubtitleScroller.realCurrentFontSize,
                    fontWeight: FontWeight.w700,
                  )
                : style
          : style.copyWith(color: theme.ink.withValues(alpha: 0.4)),
      textScaler: scaler,
      textDirection: direction,
      locale: locale,
      // One cue per 40dp row; the mockup ellipsizes a long current line.
      maxLines: widget.realBook ? 1 : null,
      overflow: widget.realBook ? TextOverflow.ellipsis : null,
      softWrap: widget.realBook ? false : null,
    );
    final content = Align(
      alignment: widget.realBook ? Alignment.centerLeft : Alignment.topLeft,
      child: text,
    );
    final startMs = _lines.cues[index].startMs;
    return Positioned(
      left: 0,
      right: 0,
      top: top,
      height: height,
      child: widget.onSeek == null
          ? content
          : Semantics(
              button: true,
              selected: highlighted,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onSeek?.call(startMs),
                child: content,
              ),
            ),
    );
  }
}
