import '../services/legado_reader_bridge.dart';
import '../services/legado_source_store.dart';

/// Optional, local-file-only section. Never enumerate arbitrary preferences
/// (a source's session, cookies and JS variables live in separate keys).
class LegadoSourceBackup {
  LegadoSourceBackup._(this.sources, this.books);

  final List<Map<String, dynamic>> sources;
  final Map<String, dynamic> books;

  static Future<LegadoSourceBackup> capture({Set<String>? bookIds}) async {
    final store = LegadoSourceStore.instance;
    await store.init();
    final saved = await LegadoReaderBridge.savedBooksForBackup();
    if (bookIds != null) saved.removeWhere((id, _) => !bookIds.contains(id));
    return LegadoSourceBackup.fromJson({
      'sources': store.exportBackup(),
      'books': saved,
    });
  }

  factory LegadoSourceBackup.fromJson(Object? value) {
    if (value is! Map || value['sources'] is! List || value['books'] is! Map) {
      throw const FormatException('社区书源备份格式无效');
    }
    final rows = value['sources'] as List;
    final books = value['books'] as Map;
    LegadoSourceStore.instance.parseBackup(rows);
    final checked = <String, dynamic>{};
    for (final entry in books.entries) {
      final row = entry.value;
      if (row is! Map<String, dynamic> || row.values.any((v) => v is! String)) {
        throw const FormatException('社区书籍信息格式无效');
      }
      final book = LegadoReaderBridge.parseSavedBook(row);
      if (book == null || book.scopedBookId != entry.key) {
        throw const FormatException('社区书籍信息与书源标识不匹配');
      }
      checked[book.scopedBookId] = {
        for (final key in const [
          'sourceUrl',
          'sourceName',
          'bookUrl',
          'name',
          'author',
          'intro',
          'kind',
          'lastChapter',
          'coverUrl',
          'wordCount',
          'tocUrl',
        ])
          if (row.containsKey(key)) key: row[key],
      };
    }
    return LegadoSourceBackup._(
      List.unmodifiable(rows.cast<Map<String, dynamic>>()),
      Map.unmodifiable(checked),
    );
  }

  Map<String, dynamic> toJson() => {'sources': sources, 'books': books};

  /// A rollback also needs the current book mappings for error recovery.
  /// Check that both local stores are readable before replacing the shelf.
  Future<void> preflightRestore() async {
    final store = LegadoSourceStore.instance;
    await store.init();
    store.validateRestore(sources);
    await LegadoReaderBridge.savedBooksForBackup();
  }

  Future<({int added, int updated})> restore({bool replace = false}) async {
    final store = LegadoSourceStore.instance;
    await store.init();
    final previous = await LegadoReaderBridge.savedBooksForBackup();
    await LegadoReaderBridge.restoreSavedBooks(books, replace: replace);
    try {
      return await store.restoreBackup(sources, replace: replace);
    } catch (_) {
      await LegadoReaderBridge.restoreSavedBooks(previous, replace: true);
      rethrow;
    }
  }
}
