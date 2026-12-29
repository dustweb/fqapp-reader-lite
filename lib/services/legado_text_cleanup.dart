import 'chapter_text_formatter.dart';

// Avoid HTML parsing for ordinary search results and literal tags like <NPC>.
final _introMarkup = RegExp(
  r'</[a-z]|<(?:p|br|hr|div|span|img|li|h[1-6]|script|style)\b'
  r'|<!--|&(?:#\d+|#x[\da-f]+|[a-z][a-z\d]+);',
  caseSensitive: false,
);

/// Search, exploration and book details can return the same HTML fragment.
String cleanLegadoIntro(String raw) {
  return _introMarkup.hasMatch(raw)
      ? normalizeChapterText(raw)
      : splitChapterParagraphs(raw).join('\n');
}

/// Source rules own content changes. User replacements run later on the
/// original cached paragraphs, so disabling them can restore the full text.
List<String> cleanLegadoParagraphs(String text) =>
    splitChapterParagraphs(text, preserveBom: true);
