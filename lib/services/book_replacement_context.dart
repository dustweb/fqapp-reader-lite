import '../models/text_replacement_rule.dart';
import 'legado_source_store.dart';

/// Share the same source identity across reading, chapter lists, export and TTS.
TextReplacementContext bookReplacementContext({
  required String bookId,
  required String bookTitle,
  String bookSource = '',
  String bookAuthor = '',
}) {
  final source = bookId.startsWith('legado:')
      ? LegadoSourceStore.instance.findForBook(bookId)
      : null;
  return TextReplacementContext(
    bookId: bookId,
    bookTitle: bookTitle,
    bookSource: source?.sourceKey ?? bookSource,
    bookSourceName: source?.bookSourceName ?? '',
    bookSourceUrl: source?.bookSourceUrl ?? '',
    bookAuthor: bookAuthor,
  );
}
