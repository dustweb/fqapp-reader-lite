import 'package:shared_preferences/shared_preferences.dart';

import 'chapter_cache_store.dart';
import 'legado_book_service.dart';
import 'legado_candidates.dart';
import 'legado_reader_bridge.dart';

/// Search candidates expire and may disappear on refresh. Resolve previously
/// opened editions from the existing reader locators, including disabled or
/// deleted sources whose offline copies can still be managed.
class LegadoSwitchEditions {
  const LegadoSwitchEditions({this.books = const {}, this.previous});

  final Map<String, LegadoBookItem> books;
  final String? previous;

  static String _key(String id) => 'legado.switch.previous.v1.$id';

  static Future<String?> previousId(String id) async =>
      (await SharedPreferences.getInstance()).getString(_key(id));

  static Future<void> restorePrevious(
    String from,
    String to,
    String? prior,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _key(to);
    if (prior == from || prefs.getString(key) != from) return;
    final restored = prior == null
        ? await prefs.remove(key)
        : await prefs.setString(key, prior);
    if (!restored) throw StateError('上个书源记录还原失败');
  }

  static Future<LegadoSwitchEditions> load(LegadoBookItem current) async {
    final id = current.scopedBookId;
    final previous = await previousId(id);
    final rows = await LegadoReaderBridge.savedBooksForBackup();
    final books = <String, LegadoBookItem>{};
    for (final entry in rows.entries) {
      if (entry.key == id) continue;
      final book = LegadoReaderBridge.parseSavedBook(entry.value);
      if (book != null &&
          LegadoCandidates.sameWork(current, book) &&
          book.scopedBookId == entry.key) {
        books[entry.key] = book;
      }
    }
    return LegadoSwitchEditions(
      books: books,
      previous: books.containsKey(previous) ? previous : null,
    );
  }

  /// Only the previous ID is additional metadata. Never persist rule payloads
  /// or copy chapter bodies into the preference store.
  static Future<void> rememberPrevious(
    String from,
    String to,
    Future<void> Function() commit,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _key(to);
    final prior = prefs.getString(key);
    if (prior == from) return commit();
    if (!await prefs.setString(key, from)) {
      throw StateError('无法保存上个书源');
    }
    try {
      await commit();
    } catch (_) {
      await restorePrevious(from, to, prior);
      rethrow;
    }
  }

  Future<Map<String, int>> counts(
    String current,
    Iterable<String> candidates,
  ) => ChapterCacheStore.instance.cachedChapterCounts({
    current,
    ...books.keys,
    ...candidates,
  });
}
