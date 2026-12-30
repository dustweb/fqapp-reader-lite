import 'chapter_text_formatter.dart';

/// A short excerpt on either side of the visible position. The reader obtains
/// this from its source axis so text replacements and line wrapping are ignored.
typedef ReaderSourceAnchor = ({
  String before,
  String after,
  bool removeSameTitle,
});

/// Map reading positions to contiguous text once per chapter, even when
/// several bookmarks need to be relocated within the same pair of editions.
class ReaderSourceText {
  ReaderSourceText(
    String title,
    ChapterContent content, {
    this.removeSameTitle = true,
  }) {
    final body = content.readingBody(title, removeSameTitle: removeSameTitle);
    paragraphs = List.unmodifiable(body.blocks.map((b) => b.readerText));
    var source = title.isEmpty ? 0 : title.length + 1;
    var joined = 0;
    for (final (i, paragraph) in paragraphs.indexed) {
      source += body.sourceGapBefore(i);
      _sourceStarts.add(source);
      _joinedStarts.add(joined);
      source += paragraph.length + 1;
      joined += paragraph.length;
    }
    sourceTextLength = source == 0 ? 0 : source - 1;
  }

  final bool removeSameTitle;
  late final List<String> paragraphs;
  late final int sourceTextLength;
  late final String _text = paragraphs.join();
  final _sourceStarts = <int>[];
  final _joinedStarts = <int>[];

  ReaderSourceAnchor? anchorAt(int offset) {
    for (final (i, paragraph) in paragraphs.indexed) {
      final source = _sourceStarts[i];
      if (offset >= source && offset < source + paragraph.length) {
        final index = _joinedStarts[i] + offset - source;
        return (
          before: _text.substring((index - 48).clamp(0, index), index),
          after: _text.substring(
            index,
            (index + 48).clamp(index, _text.length),
          ),
          removeSameTitle: removeSameTitle,
        );
      }
    }
    return null;
  }

  ({int offset, int paragraph})? locate(ReaderSourceAnchor anchor) {
    // sourceTextInRange concatenates blocks without line breaks. Searching on
    // that same axis tolerates a different paragraph split in the new edition.
    final match = _match(_text, anchor);
    if (match == null) return null;
    for (final (i, paragraph) in paragraphs.indexed) {
      final joined = _joinedStarts[i];
      if (match >= joined && match < joined + paragraph.length) {
        return (offset: _sourceStarts[i] + match - joined, paragraph: i);
      }
    }
    return null;
  }

  static int? _match(String text, ReaderSourceAnchor anchor) {
    int? unique(String excerpt) {
      if (excerpt.length < 10) return null;
      final index = text.indexOf(excerpt);
      if (index < 0 || text.indexOf(excerpt, index + 1) >= 0) return null;
      return index;
    }

    // Context disambiguates repeated lines. If the preceding paragraph was
    // edited, allow the visible text alone only when it has a unique match.
    final both = unique(anchor.before + anchor.after);
    return both == null ? unique(anchor.after) : both + anchor.before.length;
  }
}

/// Text-only source preview. Offsets follow ReaderChapterLayout's v2 history
/// coordinates, including the synthetic title, separators and hidden title gap.
class ReaderSourcePreview {
  static ReaderSourceAnchor? anchorAt(
    String title,
    ChapterContent content,
    int offset,
  ) => ReaderSourceText(title, content).anchorAt(offset);

  ReaderSourcePreview(String title, String text, {ReaderSourceAnchor? anchor}) {
    final source = ReaderSourceText(
      title,
      ChapterContent.fromPlainText(text),
      removeSameTitle: anchor?.removeSameTitle ?? true,
    );
    paragraphs = source.paragraphs;
    sourceTextLength = source.sourceTextLength;
    final position = anchor == null ? null : source.locate(anchor);
    matchedParagraph = position?.paragraph;
    textOffset = position?.offset ?? 0;
  }

  late final List<String> paragraphs;
  late final int sourceTextLength;
  late final int? matchedParagraph;
  late final int textOffset;
}
