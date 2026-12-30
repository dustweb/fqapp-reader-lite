import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/legado_book_source.dart';
import 'aggregated_novel_search.dart';
import 'legado_book_service.dart';
import 'legado_source_store.dart';

enum LegadoSwitchSort {
  score('评分优先'),
  chapters('章节最多'),
  speed('响应最快');

  const LegadoSwitchSort(this.label);
  final String label;
}

class LegadoCandidateStats {
  const LegadoCandidateStats({
    required this.chapters,
    required this.latest,
    this.elapsedMs,
  });

  factory LegadoCandidateStats.fromToc(
    Iterable<LegadoChapterItem> toc, {
    int? elapsedMs,
  }) {
    var count = 0;
    var latest = '';
    for (final entry in toc) {
      if (entry.isVolume) continue;
      count++;
      latest = entry.title;
    }
    return LegadoCandidateStats(
      chapters: count,
      latest: latest,
      elapsedMs: elapsedMs,
    );
  }

  final int chapters;
  final String latest;
  // A local directory hit cannot tell us how fast the network is.
  final int? elapsedMs;
}

/// Only book locators are cached. Rules and enabled state always come from
/// the live catalogue, including after a source is removed or updated.
abstract final class LegadoCandidates {
  static const _maxCandidates = 80;
  static const _key = 'legado.switch.candidates.v1';
  static const _ratings = 'legado.switch.ratings.v1.';

  static bool readable(LegadoBookSource source) =>
      source.enabled &&
      source.bookSourceType == 0 &&
      (source.ruleToc?.chapterList.trim().isNotEmpty ?? false) &&
      (source.ruleContent?.content.trim().isNotEmpty ?? false);

  static String _work(LegadoBookItem book) =>
      jsonEncode([novelTitleKey(book.name), novelAuthorKey(book.author)]);

  static bool sameWork(LegadoBookItem a, LegadoBookItem b) =>
      novelTitleKey(a.name).isNotEmpty &&
      novelAuthorKey(a.author).isNotEmpty &&
      _work(a) == _work(b);

  /// Missing authors still need a manual chapter choice. Two known,
  /// different authors are never interchangeable, even if titles match.
  static bool conflicts(LegadoBookItem a, LegadoBookItem b) {
    final first = novelAuthorKey(a.author);
    final second = novelAuthorKey(b.author);
    return novelTitleKey(a.name) != novelTitleKey(b.name) ||
        (first.isNotEmpty && second.isNotEmpty && first != second);
  }

  static String _ratingKey(LegadoBookItem book) {
    final known =
        novelTitleKey(book.name).isNotEmpty &&
        novelAuthorKey(book.author).isNotEmpty;
    return _ratings + (known ? _work(book) : book.scopedBookId);
  }

  static Map<String, int> _readScores(SharedPreferences prefs, String key) {
    try {
      final raw = prefs.get(key);
      if (raw is! String) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return {
          for (final row in decoded.entries)
            if (row.value == 1 || row.value == -1)
              row.key: row.value == 1 ? 1 : -1,
        };
      }
    } on FormatException {
      // A damaged preference must not prevent switching editions.
    }
    return {};
  }

  static Future<Map<String, int>> scores(LegadoBookItem book) async =>
      _readScores(await SharedPreferences.getInstance(), _ratingKey(book));

  static Future<void> rate(
    LegadoBookItem book,
    String sourceId,
    int score,
  ) async {
    RangeError.checkValueInInterval(score, -1, 1, 'score');
    final prefs = await SharedPreferences.getInstance();
    final key = _ratingKey(book);
    final scores = _readScores(prefs, key);
    if (score == 0) {
      scores.remove(sourceId);
    } else {
      scores[sourceId] = score;
    }
    final saved = scores.isEmpty
        ? await prefs.remove(key)
        : await prefs.setString(key, jsonEncode(scores));
    if (!saved) throw StateError('未能保存书源评分');
  }

  /// Keep unconfirmed authors separate. Missing measurements rank below
  /// measured values, and equal ranks preserve the search's original order.
  static List<LegadoBookItem> ranked(
    LegadoBookItem current,
    Iterable<LegadoBookItem> choices, {
    required LegadoSwitchSort order,
    required Map<String, int> scores,
    required Map<String, LegadoCandidateStats> stats,
  }) {
    final rows = [
      for (final (index, book) in choices.indexed)
        (
          book: book,
          index: index,
          uncertain: !sameWork(current, book),
          score: scores[book.sourceUrl] ?? 0,
          info: stats[book.scopedBookId],
        ),
    ];
    rows.sort((a, b) {
      if (a.uncertain != b.uncertain) return a.uncertain ? 1 : -1;
      final rating = b.score.compareTo(a.score);
      final chapters = (b.info?.chapters ?? -1).compareTo(
        a.info?.chapters ?? -1,
      );
      final speed = (a.info?.elapsedMs ?? double.infinity).compareTo(
        b.info?.elapsedMs ?? double.infinity,
      );
      final primary = switch (order) {
        LegadoSwitchSort.score => rating,
        LegadoSwitchSort.chapters => chapters,
        LegadoSwitchSort.speed => speed,
      };
      if (primary != 0) return primary;
      if (rating != 0) return rating;
      if (chapters != 0) return chapters;
      if (speed != 0) return speed;
      return a.index.compareTo(b.index);
    });
    return [for (final row in rows) row.book];
  }

  static Future<List<LegadoBookItem>> load(LegadoBookItem book) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_key);
    if (saved == null) return [];
    try {
      final decoded = jsonDecode(saved);
      if (decoded is! Map) return [];
      final key = _work(book);
      // Existing v1 entries can use the older width and punctuation rules.
      // Restore by saved title and author if the normalized key has changed.
      final rows =
          decoded[key] ??
          decoded.values.whereType<List>().where((items) {
            final row = items.firstOrNull;
            return row is Map &&
                row['name'] is String &&
                row['author'] is String &&
                novelTitleKey(row['name'] as String) ==
                    novelTitleKey(book.name) &&
                novelAuthorKey(row['author'] as String) ==
                    novelAuthorKey(book.author);
          }).firstOrNull;
      if (rows is! List) return [];
      final store = LegadoSourceStore.instance;
      await store.init();
      final result = <LegadoBookItem>[];
      for (final row in rows) {
        if (row is! Map || row['source'] is! String || row['url'] is! String) {
          continue;
        }
        final source = store.findByUrl(row['source'] as String);
        if (source == null || !readable(source)) continue;
        String field(String k) => row[k] is String ? row[k] as String : '';
        final candidate = LegadoBookItem(
          sourceUrl: source.sourceId,
          sourceName: source.bookSourceName,
          bookUrl: field('url'),
          name: field('name'),
          author: field('author'),
          coverUrl: field('cover'),
          lastChapter: field('last'),
          tocUrl: field('toc'),
        );
        if (candidate.bookUrl.isNotEmpty &&
            (candidate.scopedBookId == book.scopedBookId ||
                sameWork(book, candidate))) {
          result.add(candidate);
        }
      }
      return result;
    } on FormatException {
      return [];
    }
  }

  static Future<void> save(
    LegadoBookItem book,
    Iterable<LegadoBookItem> matches, {
    List<LegadoBookItem> previous = const [],
  }) async {
    final fresh = {
      book.scopedBookId: book,
      for (final item in matches)
        if (sameWork(book, item)) item.scopedBookId: item,
    };
    if (fresh.length < 2) return;
    // Keep the previous order on partial refresh, updating duplicates in place.
    // When full, evict only unconfirmed old entries from the tail first.
    final items = {
      book.scopedBookId: book,
      for (final item in previous)
        if (sameWork(book, item)) item.scopedBookId: item,
      ...fresh,
    };
    for (final item in previous.reversed) {
      if (items.length <= _maxCandidates) break;
      final id = item.scopedBookId;
      if (!fresh.containsKey(id)) items.remove(id);
    }
    final prefs = await SharedPreferences.getInstance();
    final map = <String, dynamic>{};
    try {
      final existing = jsonDecode(prefs.getString(_key) ?? '{}');
      if (existing is Map<String, dynamic>) map.addAll(existing);
    } on FormatException {
      // A malformed discovery cache can be rebuilt from search results.
    }
    final key = _work(book);
    map.remove(key);
    map[key] = [
      for (final item in items.values.take(_maxCandidates))
        {
          'source': item.sourceUrl,
          'url': item.bookUrl,
          'name': item.name,
          'author': item.author,
          'cover': item.coverUrl,
          'last': item.lastChapter,
          'toc': item.tocUrl,
        },
    ];
    while (map.length > 40) {
      map.remove(map.keys.first);
    }
    await prefs.setString(_key, jsonEncode(map));
  }
}
