import 'chapter_text_formatter.dart';

/// A short excerpt on either side of the visible position. The reader obtains
/// this from its source axis so text replacements and line wrapping are ignored.
typedef ReaderSourceAnchor = ({
  String before,
  String after,
  bool removeSameTitle,
});

/// Text-only source preview. Offsets follow ReaderChapterLayout's v2 history
/// coordinates, including the synthetic title, separators and hidden title gap.
class ReaderSourcePreview {
  ReaderSourcePreview(String title, String text, {ReaderSourceAnchor? anchor}) {
    final body = ChapterContent.fromPlainText(
      text,
    ).readingBody(title, removeSameTitle: anchor?.removeSameTitle ?? true);
    paragraphs = List.unmodifiable(body.blocks.map((b) => b.readerText));
    // sourceTextInRange concatenates blocks without line breaks. Searching on
    // that same axis tolerates a different paragraph split in the new edition.
    final match = anchor == null ? null : _match(paragraphs.join(), anchor);
    var source = title.isEmpty ? 0 : title.length + 1;
    var joined = 0;
    for (final (i, paragraph) in paragraphs.indexed) {
      source += body.sourceGapBefore(i);
      if (match != null &&
          match >= joined &&
          match < joined + paragraph.length) {
        _matchedParagraph = i;
        _offset = source + match - joined;
      }
      joined += paragraph.length;
      source += paragraph.length + 1;
    }
    sourceTextLength = source == 0 ? 0 : source - 1;
  }

  late final List<String> paragraphs;
  late final int sourceTextLength;
  int? _matchedParagraph;
  int? get matchedParagraph => _matchedParagraph;
  int _offset = 0;
  int get textOffset => _offset;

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
