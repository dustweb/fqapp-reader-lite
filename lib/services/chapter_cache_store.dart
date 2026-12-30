import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/media_item.dart';
import 'chapter_cache_bytes.dart';
import 'chapter_offline_images.dart';

typedef ChapterIllustrationScope = ({
  ChapterCacheStore cache,
  String bookId,
  String chapterId,
});

/// A snapshot that prevents a read started before a cache clear from writing
/// its result back after deletion completes.
@immutable
class ChapterCacheWriteToken {
  const ChapterCacheWriteToken({
    required this.bookId,
    required this.clearRevision,
    required this.bookRevision,
    this.inventoryRevision = 0,
  });

  final String bookId;
  final int clearRevision;
  final int bookRevision;
  // Only a confirmed removal or a switch preview needs an unchanged edition.
  // A download must still be able to write many chapters under one token.
  final int inventoryRevision;
}

abstract interface class ChapterCache {
  Future<String?> read({required String bookId, required String chapterId});

  /// Writes one chapter of [bookId].
  ///
  /// [pinned] marks a chapter the user asked to download: pinned chapters are
  /// never evicted and do not consume the automatic cache's budget, which is
  /// what lets a whole-book download run past [chapterCapacity] intact.
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  });
  Future<void> saveBook(CachedBook book);
  Future<Set<String>> cachedChapterIds(String bookId);

  /// [bookId] 的缓存目录，只在它确实还有缓存章节时返回；目录本身被清掉时用
  /// 缓存章节重建。null 表示这本书没有可离线阅读的正文。
  ///
  /// 书架点书与详情页兜底只关心一本书，用它比 [books] 便宜。
  Future<CachedBook?> cachedBook(String bookId);

  /// [bookId] 保存过的目录，**不要求正文还在**。
  ///
  /// 漫画没有正文缓存（图片带 per-launch 能力值，不能落盘），所以它只能靠
  /// 目录判断能否跳过详情页续读。[cachedBook] 按「有没有可离线正文」回答，
  /// 对漫画恒为 null，因此单独开这个入口。未保存过目录时返回 null。
  Future<CachedBook?> savedCatalogue(String bookId);

  /// Chapters the automatic cache keeps before evicting the least recently read
  /// ones. Chapters written with `pinned: true` are outside this budget.
  int get chapterCapacity;
}

/// Optional generation fence for asynchronous download/read results. Callers
/// keep the token from before their network or file operation and submit the
/// result only if a cache clear has not advanced that generation.
abstract interface class ChapterCacheWriteFence {
  ChapterCacheWriteToken writeToken(String bookId);

  Future<bool> writeIfCurrent({
    required ChapterCacheWriteToken token,
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  });

  Future<bool> saveBookIfCurrent(
    CachedBook book, {
    required ChapterCacheWriteToken token,
  });
}

abstract interface class ChapterCacheIllustrationWriteFence {
  Future<bool> saveOfflineIllustrationIfCurrent(
    String bookId,
    String chapterId,
    String url,
    Uint8List bytes, {
    required ChapterCacheWriteToken token,
  });
}

class CachedBook {
  final String id;
  final String title;
  final String cover;
  final List<Chapter> chapters;

  CachedBook({
    required this.id,
    required this.title,
    this.cover = '',
    required List<Chapter> chapters,
  }) : chapters = List.unmodifiable(chapters);

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'cover': cover,
    'chapters': [
      for (final chapter in chapters)
        {
          'itemId': chapter.itemId,
          'title': chapter.title,
          'volumeName': chapter.volumeName,
          // Older catalogues restore an empty version; opening paragraph
          // comments resolves it from the online directory on demand.
          'version': chapter.version,
          if (chapter.wordCount != null) 'wordCount': chapter.wordCount,
          if (chapter.tag.isNotEmpty) 'tag': chapter.tag,
        },
    ],
  };

  static bool _hasChapterId(Map value) {
    final id = value['itemId'];
    return id is String && id.isNotEmpty;
  }

  static CachedBook? fromMap(dynamic raw) {
    if (raw is! Map || raw['id'] is! String || raw['chapters'] is! List) {
      return null;
    }
    final chapters = <Chapter>[];
    for (final value in raw['chapters'] as List) {
      if (value is! Map || !_hasChapterId(value)) continue;
      final id = value['itemId'] as String;
      chapters.add(
        Chapter(
          itemId: id,
          title: value['title']?.toString() ?? '',
          volumeName: value['volumeName']?.toString() ?? '',
          version: value['version']?.toString() ?? '',
          wordCount: value['wordCount'] is int && value['wordCount'] >= 0
              ? value['wordCount'] as int
              : null,
          tag: value['tag']?.toString() ?? '',
        ),
      );
    }
    if (chapters.isEmpty) return null;
    return CachedBook(
      id: raw['id'] as String,
      title: raw['title']?.toString() ?? '未知书籍',
      cover: raw['cover']?.toString() ?? '',
      chapters: chapters,
    );
  }
}

@immutable
class ChapterCacheStats {
  final int chapterCount;
  final int byteCount;

  const ChapterCacheStats({
    required this.chapterCount,
    required this.byteCount,
  });
}

class CachedBookSummary {
  final CachedBook book;
  final ChapterCacheStats stats;
  final bool pinned;

  /// IDs from the same scan as [stats], excluding catalogue-only chapters.
  final Set<String>? verifiedChapterIds;

  const CachedBookSummary(
    this.book,
    this.stats, {
    this.pinned = false,
    this.verifiedChapterIds,
  });
}

/// Keep a complete book snapshot and, for long catalogues, a small progress
/// record in the same box. Legacy snapshots can still be read on their own.
/// Stores using the same open Hive box must see each other's writes.
class _ChapterCatalog {
  _ChapterCatalog(this.box);

  // Small directories are cheap to rewrite and need only one Hive read.
  static const _splitAt = 64;
  static String _progressKey(String key) => 'meta:${key.substring(5)}';
  static String _revisionKey(String key) => 'rev:${key.substring(5)}';
  static const _progressFields = [
    'cachedChapterCount',
    'cachedByteCount',
    'offlineImageByteCount',
    'pinned',
    'cachedAt',
    'lastAccessedAt',
  ];

  final LazyBox<dynamic> box;
  final _summaries = <String, Map<String, dynamic>>{};
  // Keep only the last lookup per book. A shelf refresh revisits many books
  // while typically only one reading position has changed.
  final _positions = <String, ({String id, int total, int? index})>{};
  String? _recentKey;
  Map? _recent;

  Iterable<dynamic> get keys => box.keys;

  int _chapterCount(Map record) {
    final chapters = record['chapters'];
    if (chapters is! List || record['id'] is! String) return 0;
    var count = 0;
    for (final row in chapters) {
      if (row is Map && CachedBook._hasChapterId(row)) count++;
    }
    return count;
  }

  // Count only valid rows, just like CachedBook.fromMap. A shelf lookup
  // must not replace the recent record used by a running download.
  Future<({int total, int? sourceIndex})> shelfInfo(
    String key,
    String? chapterId,
  ) async {
    if (chapterId == null || chapterId.isEmpty) {
      final info = await summary(key);
      return (total: info?['catalogueCount'] as int? ?? 0, sourceIndex: null);
    }
    final previous = _positions[key];
    if (previous != null && previous.id == chapterId) {
      return (total: previous.total, sourceIndex: previous.index);
    }
    final raw = key == _recentKey ? _recent : await box.get(key);
    if (raw is! Map || raw['id'] is! String || raw['chapters'] is! List) {
      return (total: 0, sourceIndex: null);
    }
    final knownCount = _summaries[key]?['catalogueCount'] as int?;
    int? position;
    var count = 0;
    for (final row in raw['chapters'] as List) {
      if (row is! Map || !CachedBook._hasChapterId(row)) continue;
      if (position == null && row['itemId'] == chapterId) {
        position = count;
        if (knownCount != null) break;
      }
      count++;
    }
    if (knownCount == null && !box.containsKey(_progressKey(key))) {
      _summaries[key] = _summaryOf(raw, count);
    }
    final total = knownCount ?? count;
    _positions[key] = (id: chapterId, total: total, index: position);
    return (total: total, sourceIndex: position);
  }

  Map<String, dynamic> _summaryOf(Map record, int count) {
    return {
      if (count > 0) 'id': record['id'],
      'catalogueCount': count,
      for (final field in _progressFields) field: record[field],
    };
  }

  void _remember(String key, Map record, Map<String, dynamic> summary) {
    _recentKey = key;
    _recent = record;
    _summaries[key] = summary;
  }

  Future<dynamic> read(String key) async {
    if (_recentKey == key) return _recent;
    final raw = await box.get(key);
    if (raw is! Map) return raw;
    final progress = await _progress(key);
    final record = progress != null && _matchesSnapshot(raw, progress)
        ? {
            ...raw,
            for (final field in _progressFields) field: progress[field],
            'cachedChapterIds': progress['cachedChapterIds'],
          }
        : raw;
    _remember(key, record, _summaryOf(record, _chapterCount(record)));
    return record;
  }

  Future<Map?> _progress(String key) async {
    final progressKey = _progressKey(key);
    if (!box.containsKey(progressKey)) return null;
    final raw = await box.get(progressKey);
    if (raw is! Map ||
        raw['id'] != key.substring(5) ||
        raw.containsKey('chapters')) {
      return null;
    }
    final ids = raw['cachedChapterIds'];
    if (ids is! List ||
        ids.length != raw['cachedChapterCount'] ||
        ids.any((id) => id is! String || id.isEmpty) ||
        (raw['pinned'] != null && raw['pinned'] is! bool)) {
      return null;
    }
    for (final field in const [
      'catalogueRevision',
      'catalogueCount',
      'cachedChapterCount',
      'cachedByteCount',
    ]) {
      final value = raw[field];
      if (value is! int || value < 0) return null;
    }
    final images = raw['offlineImageByteCount'];
    if (images != null && (images is! int || images < 0)) return null;
    return raw;
  }

  // A legacy book has revision zero until its directory is refreshed.
  bool _matchesSnapshot(Map book, Map progress) =>
      book['id'] == progress['id'] &&
      (book['catalogueRevision'] ?? 0) == progress['catalogueRevision'];

  // A budget or shelf scan must not evict the active download's directory.
  Future<Map<String, dynamic>?> summary(String key) async {
    final cached = _summaries[key];
    if (cached != null) return cached;
    if (!box.containsKey(key)) return null;
    final progress = await _progress(key);
    if (progress != null) {
      final revision = await box.get(_revisionKey(key), defaultValue: 0);
      if (revision == progress['catalogueRevision']) {
        return _summaries[key] = _summaryOf(
          progress,
          progress['catalogueCount'] as int,
        );
      }
    }
    final raw = await box.get(key);
    if (raw is! Map) return null;
    final latest = progress != null && _matchesSnapshot(raw, progress)
        ? progress
        : raw;
    return _summaries[key] = _summaryOf(latest, _chapterCount(raw));
  }

  int sortKey(String key) {
    final raw = _summaries[key];
    final value = raw?['lastAccessedAt'] ?? raw?['cachedAt'];
    return value is num && value.isFinite ? value.toInt() : 0;
  }

  Future<void> put(String key, Map record, {String? sizeKey}) async {
    final chapters = record['chapters'];
    // Progress updates copy the outer map but reuse the immutable row list.
    // Refreshes and word-count changes replace the list.
    final sameRows =
        key == _recentKey && identical(chapters, _recent?['chapters']);
    final count = sameRows
        ? _summaries[key]!['catalogueCount'] as int
        : _chapterCount(record);
    final summary = _summaryOf(record, count);
    final progressKey = _progressKey(key);
    final split =
        (chapters is List && chapters.length >= _splitAt) ||
        box.containsKey(progressKey);
    // Hive recovers complete frames in order. Write the revision before
    // changing the snapshot so an interrupted refresh forces a cold summary
    // to check which version of the book actually reached disk.
    if (split && !sameRows) {
      final previous = key == _recentKey
          ? (_recent?['catalogueRevision'])
          : null;
      record['catalogueRevision'] = previous is int ? previous + 1 : 1;
    }
    final writes = <String, dynamic>{
      if (split && !sameRows) _revisionKey(key): record['catalogueRevision'],
      if (!split || !sameRows) key: record,
      if (split)
        progressKey: {
          ...summary,
          'id': record['id'],
          'catalogueRevision': record['catalogueRevision'] ?? 0,
          'cachedChapterIds': record['cachedChapterIds'],
        },
      ?sizeKey: record['cachedByteCount'],
    };
    if (writes.length == 1) {
      await box.put(writes.keys.single, writes.values.single);
    } else {
      await box.putAll(writes);
    }
    if (!sameRows) _positions.remove(key);
    _remember(key, record, summary);
  }

  Future<void> deleteAll(Iterable<dynamic> keys) async {
    await box.deleteAll([
      ...keys,
      for (final key in keys)
        if (key is String && key.startsWith('book:')) ...[
          _progressKey(key),
          _revisionKey(key),
        ],
    ]);
    for (final key in keys) {
      _summaries.remove(key);
      _positions.remove(key);
      if (key == _recentKey) {
        _recentKey = null;
        _recent = null;
      }
    }
  }

  Future<void> clear() async {
    await box.clear();
    _summaries.clear();
    _positions.clear();
    _recentKey = null;
    _recent = null;
  }
}

/// Load chapter bodies and per-book directories on demand.
class ChapterCacheStore
    implements
        ChapterCache,
        ChapterCacheWriteFence,
        ChapterCacheIllustrationWriteFence {
  ChapterCacheStore({
    HiveInterface? hive,
    this.maxEntries = 500,
    this.maxBytes = 80 * 1024 * 1024,
    this.maxOfflineImageBytes = ChapterOfflineImages.defaultMaxTotalBytes,
    this.catalogTtl = const Duration(days: 30),
  }) : _hive = hive ?? Hive;

  static final ChapterCacheStore instance = ChapterCacheStore();
  static const _boxName = 'chapter_cache_v1';
  static const _catalogBoxName = 'chapter_cache_catalog_v1';

  final HiveInterface _hive;

  /// Chapters the automatic cache keeps before evicting the least recently read
  /// ones. What the user downloads is pinned and lives outside this budget, so
  /// a whole-book download is never truncated by it.
  final int maxEntries;

  /// The byte budget that goes with [maxEntries]; pinned downloads are outside
  /// it as well.
  final int maxBytes;

  /// Total byte budget across all offline chapter illustrations.
  final int maxOfflineImageBytes;

  @override
  int get chapterCapacity => maxEntries;

  /// Detached (catalogue-only) records untouched for this long are dropped.
  final Duration catalogTtl;
  final ValueNotifier<int> changes = ValueNotifier(0);
  final offlineImageChanges =
      ValueNotifier<({String? bookId, String? chapterId, String? url})?>(null);

  Future<LazyBox<dynamic>>? _opening;
  static final _catalogs = Expando<_ChapterCatalog>();
  Future<LazyBox<dynamic>>? _catalogOpening;
  bool _catalogMigrated = false;
  Future<void> _writes = Future<void>.value();
  int _clearRevision = 0;
  bool _clearingAll = false;
  final Set<String> _clearingBooks = {};
  int _clearAllOperations = 0;
  final Map<String, int> _bookClearOperations = {};
  final Map<String, int> _bookClearRevisions = {};
  final Map<String, int> _inventoryRevisions = {};
  final Map<String, int> _accessTimes = {};
  // Only retain eviction metadata, never chapter text. Once the automatic
  // cache is full, each newly fetched chapter would otherwise re-read up to
  // maxEntries bodies from disk. The metadata lives with the open box.
  bool _budgetChecked = false;
  // A damaged value retains a valid Hive key. Ignore it in subsequent
  // coverage checks until it is rewritten, removed, or the box is reopened.
  final _invalidChapterKeys = <String>{};
  final _trimMetadata = <String, ({int bytes, int accessedAt})>{};
  final Map<String, Map<String, int>> _pendingWordCounts = {};
  final Map<String, Future<void>> _wordCountFlushes = {};
  final _byteCounter = ChapterCacheByteCounter();
  late final _offlineImages = ChapterOfflineImages(_hive);
  int _lastAccessTime = 0;

  /// Number of texts encoded to measure their size, so a regression test can
  /// assert that a reopened cache reuses the persisted measurement instead of
  /// re-encoding every chapter.
  @visibleForTesting
  int get textEncodes => _byteCounter.encodes;

  @visibleForTesting
  Future<void> drainWritesForTesting() async {
    Future<void> pending;
    do {
      await Future.wait(_wordCountFlushes.values.toList());
      pending = _writes;
      await pending;
    } while (!identical(pending, _writes) || _wordCountFlushes.isNotEmpty);
    _writes = Future<void>.value();
    _opening = null;
    _catalogOpening = null;
    _catalogMigrated = false;
  }

  /// Drains pending writes, waits for any in-flight box opens and closes
  /// them. A background open (e.g. the shelf's unawaited cache scan) that
  /// finishes after `Hive.close()` would otherwise keep the `.lock` file
  /// handle until the process exits, so Windows cannot delete the temp dir.
  @visibleForTesting
  Future<void> closeForTesting() async {
    const limit = Duration(seconds: 10);
    Future<void> pending;
    do {
      await Future.wait(
        _wordCountFlushes.values.toList(),
      ).timeout(limit, onTimeout: () => throw StateError('stuck: flushes'));
      pending = _writes;
      await pending.timeout(
        limit,
        onTimeout: () => throw StateError('stuck: writes'),
      );
    } while (!identical(pending, _writes) || _wordCountFlushes.isNotEmpty);
    for (final (name, opening) in [
      ('opening', _opening),
      ('catalog', _catalogOpening),
    ]) {
      if (opening == null) continue;
      try {
        final box = await opening.timeout(
          limit,
          onTimeout: () => throw StateError('stuck: $name'),
        );
        if (box.isOpen) await box.close();
      } catch (_) {}
    }
    // Both closers are test-only; this call is the intended test path.
    // ignore: invalid_use_of_visible_for_testing_member
    await _offlineImages.closeForTesting();
    await drainWritesForTesting();
  }

  Future<LazyBox<dynamic>> _box() async {
    // Legacy catalogue migration temporarily owns the body box.
    await _catalogBox();
    if (_opening == null) {
      _trimMetadata.clear();
      _invalidChapterKeys.clear();
      _budgetChecked = false;
    }
    final box = await (_opening ??= _hive.openLazyBox<dynamic>(
      _boxName,
      compactionStrategy: (entries, deleted) =>
          deleted >= 50 && deleted > entries ~/ 2,
    ));
    if (box.isOpen) return box;
    _opening = null;
    return _box();
  }

  Future<_ChapterCatalog> _catalogBox() async {
    final box = await (_catalogOpening ??= _hive.openLazyBox<dynamic>(
      _catalogBoxName,
      compactionStrategy: (entries, deleted) =>
          deleted >= 50 && deleted > entries ~/ 2,
    ));
    if (!box.isOpen) {
      _catalogOpening = null;
      return _catalogBox();
    }
    if (!_catalogMigrated) {
      _catalogMigrated = true;
      try {
        await _migrateLegacyCatalogue(box);
      } catch (_) {
        _catalogMigrated = false;
        rethrow;
      }
    }
    return _catalogs[box] ??= _ChapterCatalog(box);
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final operation = _writes.then((_) => action());
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _) {
        _opening = null;
      },
    );
    return operation;
  }

  Future<T> _serialize<T>(Future<T> Function(LazyBox<dynamic>) action) =>
      _enqueue(() async => action(await _box()));

  Future<T> _serializeCatalog<T>(Future<T> Function(_ChapterCatalog) action) =>
      _enqueue(() async => action(await _catalogBox()));

  String _key(String bookId, String chapterId) =>
      'chapter:${jsonEncode([bookId, chapterId])}';

  List<String>? _chapterKeyParts(dynamic key) {
    if (key is! String || !key.startsWith('chapter:')) return null;
    try {
      final parts = jsonDecode(key.substring('chapter:'.length));
      if (parts is! List || parts.length < 2) return null;
      final bookId = parts[0];
      final chapterId = parts[1];
      if (bookId is! String || chapterId is! String) return null;
      return [bookId, chapterId];
    } catch (_) {
      return null;
    }
  }

  bool _isChapter(dynamic value) =>
      value is Map &&
      value['bookId'] is String &&
      (value['bookId'] as String).isNotEmpty &&
      value['chapterId'] is String &&
      (value['chapterId'] as String).isNotEmpty &&
      value['text'] is String &&
      (value['text'] as String).trim().isNotEmpty;

  bool _matchesChapter(dynamic raw, String bookId, String chapterId) =>
      _isChapter(raw) &&
      raw['bookId'] == bookId &&
      raw['chapterId'] == chapterId;

  int _bytes(Map entry) => _byteCounter.bytesOf(entry);

  int _accessedAt(Map entry) {
    final value = entry['accessedAt'];
    return value is num && value.isFinite && value >= 0 ? value.toInt() : 0;
  }

  int _touch(String key) {
    final now = DateTime.now().microsecondsSinceEpoch;
    // Several accesses can share a clock tick, especially on Windows.
    _lastAccessTime = now > _lastAccessTime ? now : _lastAccessTime + 1;
    return _accessTimes[key] = _lastAccessTime;
  }

  Map<String, dynamic> _map(dynamic raw) => <String, dynamic>{
    for (final item in (raw as Map).entries)
      if (item.key is String) item.key as String: item.value,
  };

  List<String> _cachedIds(Map record) => [
    for (final id in (record['cachedChapterIds'] as List? ?? const []))
      if (id is String && id.isNotEmpty) id,
  ];

  ChapterCacheStats _statsOf(Map record) => ChapterCacheStats(
    chapterCount: (record['cachedChapterCount'] as num?)?.toInt() ?? 0,
    // 只算正文；离线插图字节由 offlineIllustrationBytes 单独提供。
    byteCount: (record['cachedByteCount'] as num?)?.toInt() ?? 0,
  );

  @override
  Future<String?> read({required String bookId, required String chapterId}) =>
      _serialize((box) async {
        final key = _key(bookId, chapterId);
        final raw = await box.get(key);
        if (!_matchesChapter(raw, bookId, chapterId)) {
          return null;
        }
        final entry = _map(raw);
        final now = _touch(key);
        final lastSaved = _accessedAt(entry);
        if (now - lastSaved >= const Duration(hours: 1).inMicroseconds) {
          entry['accessedAt'] = now;
          try {
            await box.put(key, entry);
          } catch (_) {
            // Cached text is still readable if an access-time write fails.
          }
        }
        return entry['text'] as String;
      });

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) => _serialize((box) async {
    await _writeChapter(
      box,
      bookId: bookId,
      chapterId: chapterId,
      title: title,
      text: text,
      pinned: pinned,
    );
  });

  @override
  ChapterCacheWriteToken writeToken(String bookId) => ChapterCacheWriteToken(
    bookId: bookId,
    clearRevision: _clearRevision,
    bookRevision: _bookClearRevisions[bookId] ?? 0,
    inventoryRevision: _inventoryRevisions[bookId] ?? 0,
  );

  void _inventoryChanged(String bookId) {
    _inventoryRevisions[bookId] = (_inventoryRevisions[bookId] ?? 0) + 1;
  }

  bool _sameInventory(ChapterCacheWriteToken token) =>
      _isWriteTokenCurrent(token) &&
      token.inventoryRevision == (_inventoryRevisions[token.bookId] ?? 0);

  /// A switch can outlive the preview write while moving marks and history.
  /// Normal downloads may continue, but an explicit clear cancels the swap.
  bool wasClearedSince(ChapterCacheWriteToken token) =>
      !_isWriteTokenCurrent(token);

  bool _isWriteTokenCurrent(ChapterCacheWriteToken token) =>
      !_clearingAll &&
      !_clearingBooks.contains(token.bookId) &&
      token.clearRevision == _clearRevision &&
      token.bookRevision == (_bookClearRevisions[token.bookId] ?? 0);

  @override
  Future<bool> writeIfCurrent({
    required ChapterCacheWriteToken token,
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) => _serialize((box) async {
    if (token.bookId != bookId || !_isWriteTokenCurrent(token)) return false;
    return _writeChapter(
      box,
      bookId: bookId,
      chapterId: chapterId,
      title: title,
      text: text,
      pinned: pinned,
      token: token,
    );
  });

  /// A switch preview must not replace a newer offline copy. Commit the
  /// directory with the chapter's counts, after the body write succeeds.
  Future<bool> savePreviewIfCurrent({
    required ChapterCacheWriteToken token,
    required CachedBook book,
    required String chapterId,
    required String text,
  }) => _serialize((box) async {
    if (token.bookId != book.id || !_sameInventory(token)) return false;
    final chapter = book.chapters
        .where((c) => c.itemId == chapterId)
        .singleOrNull;
    if (chapter == null) return false;
    final saved = await _writeChapter(
      box,
      bookId: book.id,
      chapterId: chapterId,
      title: chapter.title,
      text: text,
      pinned: false,
      token: token,
      catalogue: book,
    );
    return saved &&
        _isWriteTokenCurrent(token) &&
        box.containsKey(_key(book.id, chapterId));
  });

  /// Commit fresh pinned chapters with a single catalogue update. Check for
  /// intervening reader writes inside the queue. On a collision the caller
  /// must re-read and merge each chapter through the normal single-write path.
  Future<bool> tryWriteNewDownloads({
    required ChapterCacheWriteToken token,
    required List<({Chapter chapter, String text})> entries,
    required bool Function() isActive,
  }) => _serialize((box) async {
    final bookId = token.bookId;
    final catalog = await _catalogBox();
    if (!isActive() || bookId.isEmpty || entries.isEmpty) return false;
    if (!_isWriteTokenCurrent(token)) throw StateError('缓存已清理，下载已停止');
    final raw = await catalog.read('book:$bookId');
    if (!isActive()) return false;
    if (!_isWriteTokenCurrent(token)) throw StateError('缓存已清理，下载已停止');
    if (raw is! Map) return false;
    final chapters = raw['chapters'];
    if (chapters is! List || chapters.isEmpty) return false;
    final record = _map(raw);
    final ids = _cachedIds(record).toSet();
    final bodies = <String, Map<String, dynamic>>{};
    var bytes = _statsOf(record).byteCount;
    for (final (:chapter, :text) in entries) {
      final id = chapter.itemId;
      final key = _key(bookId, id);
      if (id.isEmpty ||
          text.trim().isEmpty ||
          box.containsKey(key) ||
          !ids.add(id)) {
        return false;
      }
      final size = utf8.encode(text).length;
      if (size > maxBytes) return false;
      bytes += size;
      bodies[key] = {
        'bookId': bookId,
        'chapterId': id,
        'title': chapter.title,
        'text': text,
        'bytes': size,
        'accessedAt': DateTime.now().microsecondsSinceEpoch,
        'pinned': true,
      };
    }
    await box.putAll(bodies);
    // A pause invalidates the job without changing the cache clear token.
    // The queue still gives us exclusive ownership of these new keys.
    if (!isActive()) {
      await box.deleteAll(bodies.keys);
      return false;
    }
    try {
      if (!_isWriteTokenCurrent(token)) throw StateError('缓存已清理，下载已停止');
      record['cachedChapterIds'] = ids.toList();
      record['cachedChapterCount'] = ids.length;
      record['cachedByteCount'] = bytes;
      record['pinned'] = true;
      record['lastAccessedAt'] = DateTime.now().millisecondsSinceEpoch;
      await _storeCounts(catalog, bookId, record);
    } catch (_) {
      // All keys were absent and the queue still excludes other writers.
      await box.deleteAll(bodies.keys);
      rethrow;
    }
    _invalidChapterKeys.removeAll(bodies.keys);
    _inventoryChanged(bookId);
    changes.value++;
    return true;
  });

  Future<bool> _writeChapter(
    LazyBox<dynamic> box, {
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    required bool pinned,
    ChapterCacheWriteToken? token,
    CachedBook? catalogue,
  }) async {
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    if (bookId.isEmpty || chapterId.isEmpty || text.trim().isEmpty) {
      return false;
    }
    final bytes = utf8.encode(text).length;
    if (bytes > maxBytes) throw StateError('该章节超过缓存容量上限');
    final key = _key(bookId, chapterId);
    if (!pinned && !_budgetChecked) {
      await _repairAutomaticBudget(box);
      if (token != null && !_isWriteTokenCurrent(token)) return false;
    }
    final hadPrevious = box.containsKey(key);
    final previous = await box.get(key);
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    // Verification omits mismatched records. A replacement must neither
    // subtract their bytes from another chapter nor inherit a foreign pin.
    final previousValid = _matchesChapter(previous, bookId, chapterId);
    final previousBytes = previousValid ? _bytes(previous as Map) : 0;
    final wasPinned = previousValid && _isPinned(previous as Map);
    final keepPinned = pinned || wasPinned;
    if (catalogue != null && !keepPinned && maxEntries <= 0) return false;
    // Replacing a value leaves the key count unchanged. Invalidate the
    // independent size check before touching the body, including a promotion
    // of an automatic chapter to a manual download.
    if (previousValid && !wasPinned && (previousBytes != bytes || keepPinned)) {
      final catalog = await _catalogBox();
      await catalog.box.put('size:$bookId', -1);
      _budgetChecked = false;
      if (token != null && !_isWriteTokenCurrent(token)) return false;
    }
    _trimMetadata.remove(key);
    final previousAccessTime = _accessTimes[key];
    final accessedAt = _touch(key);
    try {
      await box.put(key, {
        'bookId': bookId,
        'chapterId': chapterId,
        'title': title,
        'text': text,
        'bytes': bytes,
        'accessedAt': accessedAt,
        if (keepPinned) 'pinned': true,
      });
    } catch (_) {
      _restoreAccessTime(key, previousAccessTime);
      rethrow;
    }
    _invalidChapterKeys.remove(key);
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    try {
      await _updateCatalogueAfterWrite(
        bookId: bookId,
        chapterId: chapterId,
        title: title,
        bytes: bytes,
        previousBytes: previousValid ? previousBytes : null,
        pinned: keepPinned,
        catalogue: catalogue,
      );
    } catch (error, stackTrace) {
      try {
        if (hadPrevious) {
          await box.put(key, previous);
        } else {
          await box.delete(key);
        }
      } catch (rollbackError) {
        _restoreAccessTime(key, previousAccessTime);
        Error.throwWithStackTrace(
          StateError('章节目录写入失败: $error；恢复旧章节缓存也失败: $rollbackError'),
          stackTrace,
        );
      }
      _restoreAccessTime(key, previousAccessTime);
      Error.throwWithStackTrace(error, stackTrace);
    }
    _inventoryChanged(bookId);
    // A pinned write does not consume the automatic budget, so it cannot make
    // an unpinned chapter overflow. Skipping trim here avoids scanning a
    // whole-book cache once per downloaded chapter.
    if (!keepPinned) {
      try {
        await _trim(box, keepBook: bookId);
      } catch (_) {
        // The chapter and its catalogue entry are already committed. A cache
        // maintenance failure must not make the caller report this write as a
        // failed refresh after replacing the readable body.
      }
    }
    changes.value++;
    return true;
  }

  void _restoreAccessTime(String key, int? previous) {
    if (previous == null) {
      _accessTimes.remove(key);
    } else {
      _accessTimes[key] = previous;
    }
  }

  @override
  Future<void> saveBook(CachedBook book) => _serializeCatalog((box) async {
    await _saveBook(box, book);
  });

  @override
  Future<bool> saveBookIfCurrent(
    CachedBook book, {
    required ChapterCacheWriteToken token,
  }) => _serializeCatalog((box) async {
    if (token.bookId != book.id || !_isWriteTokenCurrent(token)) return false;
    await _saveBook(box, book);
    return true;
  });

  Future<void> _saveBook(_ChapterCatalog box, CachedBook book) async {
    if (book.id.isEmpty || book.chapters.isEmpty) return;
    final previous = await box.read('book:${book.id}');
    final record = _bookRecord(book, previous);
    await box.put('book:${book.id}', record);
    _inventoryChanged(book.id);
    // Refreshing an attached directory cannot add a detached entry.
    // A cold sweep here would decode every other book ahead of the first
    // queued chapter read. New/detached catalogues and eviction still sweep.
    final count = record['cachedChapterCount'];
    if (count is! num || count <= 0) {
      await _sweepCatalogues(box, keepBook: book.id);
    }
  }

  Map<String, dynamic> _bookRecord(CachedBook book, dynamic previous) {
    final record = book.toMap();
    if (previous is Map) {
      final old = CachedBook.fromMap(previous);
      final counts = {
        for (final chapter in old?.chapters ?? <Chapter>[])
          chapter.itemId: chapter.wordCount,
      };
      for (final row in record['chapters'] as List) {
        final count = counts[row['itemId']];
        if (row['wordCount'] == null && count != null) row['wordCount'] = count;
      }
      for (final field in const [
        'cachedChapterIds',
        'cachedChapterCount',
        'cachedByteCount',
        'offlineImageByteCount',
        'pinned',
        'lastAccessedAt',
      ]) {
        if (previous.containsKey(field)) record[field] = previous[field];
      }
    }
    record['cachedAt'] = DateTime.now().millisecondsSinceEpoch;
    record.putIfAbsent('cachedChapterIds', () => <String>[]);
    record.putIfAbsent('cachedChapterCount', () => 0);
    record.putIfAbsent('cachedByteCount', () => 0);
    return record;
  }

  /// Batches concurrent word-count backfills per book into one catalogue write
  /// and skips writing when no chapter row actually changed.
  Future<void> rememberWordCount(String bookId, String chapterId, int count) {
    if (bookId.isEmpty || chapterId.isEmpty || count < 0) {
      return Future<void>.value();
    }
    (_pendingWordCounts[bookId] ??= {})[chapterId] = count;
    return _wordCountFlushes[bookId] ??= Future<void>.microtask(
      () => _flushWordCounts(bookId),
    );
  }

  Future<void> _flushWordCounts(String bookId) =>
      _serializeCatalog((box) async {
        _wordCountFlushes.remove(bookId);
        final pending = _pendingWordCounts.remove(bookId);
        if (pending == null || pending.isEmpty) return;
        final key = 'book:$bookId';
        final raw = await box.read(key);
        if (raw is! Map || raw['chapters'] is! List) return;
        final chapters = <Map<String, dynamic>>[];
        var changed = false;
        for (final row in raw['chapters'] as List) {
          if (row is! Map) continue;
          final itemId = row['itemId'];
          final count = itemId is String ? pending[itemId] : null;
          if (count != null && row['wordCount'] == null) {
            chapters.add({..._map(row), 'wordCount': count});
            changed = true;
          } else {
            chapters.add(_map(row));
          }
        }
        if (!changed) return;
        final record = _map(raw);
        record['chapters'] = chapters;
        await box.put(key, record);
      });

  Future<void> _updateCatalogueAfterWrite({
    required String bookId,
    required String chapterId,
    required String title,
    required int bytes,
    required int? previousBytes,
    required bool pinned,
    CachedBook? catalogue,
  }) async {
    final box = await _catalogBox();
    final raw = await box.read('book:$bookId');
    final record = catalogue != null
        ? _bookRecord(catalogue, raw)
        : raw is Map
        ? _map(raw)
        : <String, dynamic>{
            'id': bookId,
            'title': bookId,
            'cover': '',
            'chapters': <dynamic>[],
          };
    final ids = _cachedIds(record).toSet();
    final added = ids.add(chapterId);
    record['cachedChapterIds'] = ids.toList();
    record['cachedChapterCount'] = ids.length;
    final oldBytes = (record['cachedByteCount'] as num?)?.toInt() ?? 0;
    record['cachedByteCount'] =
        oldBytes + bytes - (added ? 0 : previousBytes ?? 0);
    record['pinned'] = record['pinned'] == true || pinned;
    record['lastAccessedAt'] = DateTime.now().millisecondsSinceEpoch;
    final chapters = record['chapters'];
    if (chapters is! List || chapters.isEmpty) {
      record['chapters'] = [
        {'itemId': chapterId, 'title': title, 'volumeName': '', 'version': ''},
      ];
    }
    await _storeCounts(box, bookId, record);
  }

  // Only automatic chapters spend this budget. Commit their independent
  // byte count alongside the catalogue, never in the chapter payload.
  Future<void> _storeCounts(
    _ChapterCatalog catalog,
    String id,
    Map<String, dynamic> record,
  ) async {
    if (record['pinned'] == true || record['cachedChapterCount'] == 0) {
      if (catalog.box.containsKey('size:$id')) {
        await catalog.box.delete('size:$id');
      }
      await catalog.put('book:$id', record);
      return;
    }
    await catalog.put('book:$id', record, sizeKey: 'size:$id');
  }

  // Defer checking old catalogues until an automatic write needs the budget.
  // Never decode an unrelated whole-book download on a cold read.
  Future<void> _repairAutomaticBudget(LazyBox<dynamic> data) async {
    final catalog = await _catalogBox();
    final suspect = <String>{};
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = await catalog.summary(key);
      if (raw == null ||
          raw['pinned'] == true ||
          raw['cachedChapterCount'] == 0) {
        continue;
      }
      final id = key.substring('book:'.length);
      final size = await catalog.box.get('size:$id');
      if (size is! int || size < 0 || size != raw['cachedByteCount']) {
        suspect.add(id);
      }
    }
    if (suspect.isNotEmpty) {
      await _rebuildCatalogueFromData(catalog, data, only: suspect);
    }
    _budgetChecked = true;
  }

  @override
  Future<Set<String>> cachedChapterIds(String bookId) =>
      _serializeCatalog((box) async {
        await _ensureCatalogueCoverage(box);
        final record = await box.read('book:$bookId');
        return record is Map ? _cachedIds(record).toSet() : <String>{};
      });

  /// The switch list needs only counts for the displayed editions. Do not
  /// decode every directory or enumerate the entire offline library per row.
  Future<Map<String, int>> cachedChapterCounts(Iterable<String> bookIds) {
    final ids = bookIds.toSet();
    return _serializeCatalog((box) async {
      await _ensureCatalogueCoverage(box);
      final counts = <String, int>{};
      for (final id in ids) {
        final raw = await box.summary('book:$id');
        counts[id] = raw == null ? 0 : _statsOf(raw).chapterCount;
      }
      return counts;
    });
  }

  Future<ChapterCacheStats> stats({String? bookId}) =>
      _serializeCatalog((box) async {
        await _ensureCatalogueCoverage(box);
        var chapters = 0;
        var bytes = 0;
        for (final key in box.keys) {
          if (key is! String || !key.startsWith('book:')) continue;
          if (bookId != null && key.substring('book:'.length) != bookId) {
            continue;
          }
          final raw = await box.summary(key);
          if (raw == null) continue;
          chapters += (raw['cachedChapterCount'] as num?)?.toInt() ?? 0;
          // 只算正文；离线插图字节由 offlineIllustrationBytes 单独提供，
          // 缓存页会把两者相加显示，这里再加会重复计算。
          bytes += (raw['cachedByteCount'] as num?)?.toInt() ?? 0;
        }
        return ChapterCacheStats(chapterCount: chapters, byteCount: bytes);
      });

  /// Shelf filtering needs IDs, not a sorted copy of every chapter.
  Future<Set<String>> cachedBookIds() => _serializeCatalog((box) async {
    await _ensureCatalogueCoverage(box);
    final ids = <String>{};
    for (final key in box.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = await box.summary(key);
      if (raw == null || _statsOf(raw).chapterCount <= 0) continue;
      final id = raw['id'];
      if (id is String) ids.add(id);
    }
    return ids;
  });

  Future<List<CachedBookSummary>> books() => _serializeCatalog((box) async {
    await _ensureCatalogueCoverage(box);
    final books = <CachedBookSummary>[];
    for (final key in box.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = await box.read(key);
      if (raw is! Map) continue;
      final stats = _statsOf(raw);
      if (stats.chapterCount <= 0) continue;
      final book = CachedBook.fromMap(raw);
      if (book == null) continue;
      books.add(CachedBookSummary(book, stats, pinned: raw['pinned'] == true));
    }
    books.sort(
      (a, b) => box
          .sortKey('book:${b.book.id}')
          .compareTo(box.sortKey('book:${a.book.id}')),
    );
    return books;
  });

  /// Recheck a book from [verifiedBooks] without enumerating other books or
  /// their chapter keys. A stale inventory needs the full reconciliation again.
  Future<({CachedBook book, int index})?> verifiedBookStart(
    String bookId, {
    required Set<String> expectedIds,
    required bool reversed,
  }) {
    if (bookId.isEmpty || expectedIds.isEmpty) return Future.value(null);
    final token = writeToken(bookId);
    return _serialize((data) async {
      if (!_isWriteTokenCurrent(token)) return null;
      final catalog = await _catalogBox();
      final raw = await catalog.read('book:$bookId');
      if (raw is! Map ||
          raw['id'] != bookId ||
          raw['cachedChapterCount'] != expectedIds.length) {
        return null;
      }
      final ids = raw['cachedChapterIds'];
      if (ids is! List || ids.length != expectedIds.length) return null;
      final unlisted = ids.toSet();
      if (!setEquals(unlisted, expectedIds)) return null;
      final book = CachedBook.fromMap(raw);
      if (book == null) return null;
      // A refreshed catalogue can drop a downloaded chapter. The full scan
      // restores such chapters from their bodies before choosing the start.
      unlisted.removeAll(book.chapters.map((chapter) => chapter.itemId));
      if (unlisted.isNotEmpty) return null;
      bool available(Chapter chapter) => expectedIds.contains(chapter.itemId);
      final index = reversed
          ? book.chapters.lastIndexWhere(available)
          : book.chapters.indexWhere(available);
      final chapterId = book.chapters[index].itemId;
      final body = await data.get(_key(bookId, chapterId));
      if (!_matchesChapter(body, bookId, chapterId) ||
          !_isWriteTokenCurrent(token)) {
        return null;
      }
      return (book: book, index: index);
    });
  }

  /// Reconcile the catalogue against stored bodies without loading the whole
  /// chapter box into memory. Only the aggregate tab pays for this scan.
  Future<List<CachedBookSummary>> verifiedBooks() => _serializeCatalog((
    catalog,
  ) async {
    final alreadyOpen = _hive.isBoxOpen(_boxName);
    final data = alreadyOpen
        ? _hive.lazyBox<dynamic>(_boxName)
        : await _hive.openLazyBox<dynamic>(_boxName);
    try {
      _invalidChapterKeys.clear();
      final chapters = <String, List<Chapter>>{};
      final sizes = <String, int>{};
      for (final key in data.keys.toList()) {
        final parts = _chapterKeyParts(key);
        if (parts == null) continue;
        final raw = await data.get(key);
        if (!_matchesChapter(raw, parts[0], parts[1])) {
          _invalidChapterKeys.add(key as String);
          continue;
        }
        (chapters[parts[0]] ??= []).add(
          Chapter(
            itemId: parts[1],
            title: raw['title']?.toString() ?? '',
            volumeName: '',
          ),
        );
        sizes[parts[0]] =
            (sizes[parts[0]] ?? 0) + utf8.encode(raw['text'] as String).length;
      }
      final ids = {
        ...chapters.keys,
        for (final key in catalog.keys)
          if (key is String && key.startsWith('book:'))
            key.substring('book:'.length),
      };
      final result = <CachedBookSummary>[];
      for (final id in ids) {
        final raw = await catalog.read('book:$id');
        final record = raw is Map ? _map(raw) : <String, dynamic>{};
        final bodies = chapters[id] ?? const <Chapter>[];
        final saved = CachedBook.fromMap(record);
        final known =
            saved?.chapters.map((c) => c.itemId).toSet() ?? <String>{};
        final book = CachedBook(
          id: id,
          title: saved?.title ?? id,
          cover: saved?.cover ?? '',
          chapters: [
            ...?saved?.chapters,
            ...bodies.where((c) => !known.contains(c.itemId)),
          ],
        );
        record.addAll(book.toMap());
        record['cachedChapterIds'] = [for (final c in bodies) c.itemId];
        record['cachedChapterCount'] = bodies.length;
        record['cachedByteCount'] = sizes[id] ?? 0;
        record['offlineImageByteCount'] = await _offlineImages.byteCountForBook(
          id,
        );
        // Keep catalogue-only records: manga navigation also owns them.
        await _storeCounts(catalog, id, record);
        if (bodies.isNotEmpty) {
          result.add(
            CachedBookSummary(
              book,
              _statsOf(record),
              pinned: record['pinned'] == true,
              verifiedChapterIds: {
                for (final chapter in bodies) chapter.itemId,
              },
            ),
          );
        }
      }
      await catalog.box.flush();
      return result;
    } finally {
      if (!alreadyOpen) await data.close();
    }
  });

  @override
  Future<CachedBook?> cachedBook(String bookId) =>
      _serializeCatalog((box) async {
        if (bookId.isEmpty) return null;
        await _ensureCatalogueCoverage(box);
        final raw = await box.read('book:$bookId');
        if (raw is! Map || _statsOf(raw).chapterCount <= 0) return null;
        return CachedBook.fromMap(raw);
      });

  @override
  Future<CachedBook?> savedCatalogue(String bookId) =>
      _serializeCatalog((box) async {
        if (bookId.isEmpty) return null;
        return CachedBook.fromMap(await box.read('book:$bookId'));
      });

  /// Directory length and optional reading position, independent of how
  /// many chapter bodies are currently cached.
  Future<({int total, int? sourceIndex})> shelfCatalogueInfo(
    String bookId,
    String? chapterId,
  ) => _serializeCatalog((box) => box.shelfInfo('book:$bookId', chapterId));

  Future<Uint8List?> offlineIllustration(
    String bookId,
    String chapterId,
    String url,
  ) => _offlineImages.read(bookId, chapterId, url);

  Future<Map<String, int>> offlineIllustrationBytes(Iterable<String> bookIds) {
    final ids = bookIds.toList(growable: false);
    if (ids.isEmpty) return Future<Map<String, int>>.value(const {});
    return _enqueue(() => _offlineImages.byteCountsByBook(ids));
  }

  Future<bool> hasOfflineIllustrations(
    String bookId,
    String chapterId,
    Iterable<String> urls,
  ) => _offlineImages.containsAll(bookId, chapterId, urls);

  Future<int> _totalOfflineImageBytes(_ChapterCatalog catalog) async {
    var total = 0;
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = await catalog.summary(key);
      if (raw != null) {
        total += (raw['offlineImageByteCount'] as num?)?.toInt() ?? 0;
      }
    }
    return total;
  }

  Future<void> _adjustOfflineImageBytes(
    _ChapterCatalog catalog,
    String bookId,
    int delta,
  ) async {
    if (delta == 0) return;
    final key = 'book:$bookId';
    final raw = await catalog.read(key);
    if (raw is! Map) return;
    final record = _map(raw);
    final current = (record['offlineImageByteCount'] as num?)?.toInt() ?? 0;
    final next = current + delta;
    record['offlineImageByteCount'] = next < 0 ? 0 : next;
    await catalog.put(key, record);
  }

  Future<bool> saveOfflineIllustration(
    String bookId,
    String chapterId,
    String url,
    Uint8List bytes,
  ) => _serialize((box) async {
    return _saveOfflineIllustration(
      box,
      bookId: bookId,
      chapterId: chapterId,
      url: url,
      bytes: bytes,
    );
  });

  @override
  Future<bool> saveOfflineIllustrationIfCurrent(
    String bookId,
    String chapterId,
    String url,
    Uint8List bytes, {
    required ChapterCacheWriteToken token,
  }) => _serialize((box) async {
    if (token.bookId != bookId || !_isWriteTokenCurrent(token)) return false;
    return _saveOfflineIllustration(
      box,
      bookId: bookId,
      chapterId: chapterId,
      url: url,
      bytes: bytes,
      token: token,
    );
  });

  Future<bool> _saveOfflineIllustration(
    LazyBox<dynamic> box, {
    required String bookId,
    required String chapterId,
    required String url,
    required Uint8List bytes,
    ChapterCacheWriteToken? token,
  }) async {
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    final chapter = await box.get(_key(bookId, chapterId));
    // A clear made during the image transfer must not leave an orphan.
    if (!_isChapter(chapter) || !_isPinned(chapter as Map)) return false;
    final catalog = await _catalogBox();
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    final total = await _totalOfflineImageBytes(catalog);
    if (total + bytes.length > maxOfflineImageBytes) {
      final existing =
          (await _offlineImages.read(bookId, chapterId, url))?.length ?? 0;
      if (total + bytes.length - existing > maxOfflineImageBytes) {
        return false;
      }
    }
    final delta = await _offlineImages.write(bookId, chapterId, url, bytes);
    _inventoryChanged(bookId);
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    await _adjustOfflineImageBytes(catalog, bookId, delta);
    offlineImageChanges.value = (
      bookId: bookId,
      chapterId: chapterId,
      url: url,
    );
    return true;
  }

  Future<bool> removeOfflineIllustration(
    String bookId,
    String chapterId,
    String url,
  ) => _enqueue(() async {
    final removed = await _offlineImages.remove(bookId, chapterId, url);
    if (removed <= 0) return false;
    _inventoryChanged(bookId);
    final catalog = await _catalogBox();
    await _adjustOfflineImageBytes(catalog, bookId, -removed);
    return true;
  });

  Future<void> clear({String? bookId}) {
    _beginClear(bookId);
    return _enqueue(() => _clearNow(bookId));
  }

  /// Check and clear inside one queue entry. A stale dialog must not cancel
  /// a new download, even when the replacement contains as many chapters.
  Future<bool> clearEditionIfUnchanged({
    required ChapterCacheWriteToken token,
    required int expectedCount,
    required bool Function() isCurrent,
  }) => _enqueue(() async {
    final id = token.bookId;
    if (id.isEmpty || expectedCount <= 0 || !_sameInventory(token)) {
      return false;
    }
    final catalog = await _catalogBox();
    await _ensureCatalogueCoverage(catalog);
    final raw = await catalog.summary('book:$id');
    if (raw == null ||
        _statsOf(raw).chapterCount != expectedCount ||
        !_sameInventory(token) ||
        !isCurrent()) {
      return false;
    }
    _beginClear(id);
    await _clearNow(id);
    return true;
  });

  void _beginClear(String? bookId) {
    if (bookId == null) {
      _clearAllOperations++;
      _clearingAll = true;
      _clearRevision++;
      _bookClearRevisions.clear();
    } else {
      _bookClearOperations.update(
        bookId,
        (operations) => operations + 1,
        ifAbsent: () => 1,
      );
      _clearingBooks.add(bookId);
      _bookClearRevisions.update(
        bookId,
        (revision) => revision + 1,
        ifAbsent: () => 1,
      );
    }
  }

  Future<void> _clearNow(String? bookId) async {
    try {
      final box = await _box();
      final catalog = await _catalogBox();
      _trimMetadata.clear();
      await _offlineImages.clear(bookId: bookId);
      offlineImageChanges.value = (bookId: bookId, chapterId: null, url: null);
      if (bookId == null) {
        await box.clear();
        await catalog.clear();
        _invalidChapterKeys.clear();
        _accessTimes.clear();
        _pendingWordCounts.clear();
        _inventoryRevisions.clear();
      } else {
        await box.deleteAll([
          'book:$bookId',
          for (final key in box.keys)
            if ((_chapterKeyParts(key)?.first ?? '') == bookId) key,
        ]);
        await catalog.deleteAll(['book:$bookId', 'size:$bookId']);
        _invalidChapterKeys.removeWhere(
          (key) => _chapterKeyParts(key)?.first == bookId,
        );
        _pendingWordCounts.remove(bookId);
        _inventoryRevisions.remove(bookId);
        _accessTimes.removeWhere((key, _) {
          final parts = _chapterKeyParts(key);
          return key == 'book:$bookId' || (parts != null && parts[0] == bookId);
        });
      }
      await box.compact();
      await catalog.box.compact();
      changes.value++;
    } finally {
      // Also invalidate work that captured a token while deletion was
      // pending. A fresh user initiated download can start after clear ends.
      if (bookId == null) {
        _clearRevision++;
        _clearAllOperations--;
        _clearingAll = _clearAllOperations > 0;
      } else {
        _bookClearRevisions.update(
          bookId,
          (revision) => revision + 1,
          ifAbsent: () => 1,
        );
        final operations = (_bookClearOperations[bookId] ?? 1) - 1;
        if (operations <= 0) {
          _bookClearOperations.remove(bookId);
          _clearingBooks.remove(bookId);
        } else {
          _bookClearOperations[bookId] = operations;
        }
      }
    }
  }

  /// A chapter the user asked to download, as opposed to one the reader cached
  /// on the way past: it is the user's own copy and the LRU pass leaves it be.
  bool _isPinned(Map entry) => entry['pinned'] == true;

  Future<void> _trim(LazyBox<dynamic> box, {required String keepBook}) async {
    final catalog = await _catalogBox();
    final pinnedBooks = <String>{};
    var complete = true;
    var indexed = 0;
    var automaticCount = 0;
    var automaticBytes = 0;
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = await catalog.summary(key);
      if (raw == null) continue;
      final count = raw['cachedChapterCount'];
      final bytes = raw['cachedByteCount'];
      if (count is! int || count < 0 || bytes is! int || bytes < count) {
        complete = false;
      } else {
        indexed += count;
        if (raw['pinned'] != true) {
          automaticCount += count;
          automaticBytes += bytes;
        }
      }
      if (raw['pinned'] == true) {
        pinnedBooks.add(key.substring('book:'.length));
      }
    }

    // Reading a new chapter writes it before the reader displays it. A lazy
    // get is disk I/O, so avoid a full eviction pass while under budget.
    // Old mixed boxes or incomplete catalogues still take the exact path.
    if (complete &&
        indexed + _invalidChapterKeys.length == box.length &&
        automaticCount <= maxEntries &&
        automaticBytes <= maxBytes) {
      await _sweepCatalogues(catalog, keepBook: keepBook);
      return;
    }

    final entries =
        <({String key, String bookId, int bytes, int accessedAt})>[];
    var totalBytes = 0;
    var scanned = 0;
    for (final key in box.keys) {
      // A large pinned download has no asynchronous gets to yield to the UI.
      if (++scanned % 256 == 0) await Future<void>.delayed(Duration.zero);
      final parts = _chapterKeyParts(key);
      if (parts == null ||
          pinnedBooks.contains(parts[0]) ||
          _invalidChapterKeys.contains(key)) {
        continue;
      }
      var meta = _trimMetadata[key];
      if (meta == null) {
        final raw = await box.get(key);
        if (!_matchesChapter(raw, parts[0], parts[1])) {
          _invalidChapterKeys.add(key as String);
          continue;
        }
        if (_isPinned(raw as Map)) continue;
        meta = (bytes: _bytes(raw), accessedAt: _accessedAt(raw));
        _trimMetadata[key as String] = meta;
      }
      totalBytes += meta.bytes;
      entries.add((
        key: key as String,
        bookId: parts[0],
        bytes: meta.bytes,
        accessedAt: _accessTimes[key] ?? meta.accessedAt,
      ));
    }
    entries.sort((a, b) => a.accessedAt.compareTo(b.accessedAt));
    final removed =
        <({String key, String bookId, int bytes, int accessedAt})>[];
    var remaining = entries.length;
    for (final entry in entries) {
      if (remaining <= maxEntries && totalBytes <= maxBytes) break;
      removed.add(entry);
      remaining--;
      totalBytes -= entry.bytes;
    }
    if (removed.isNotEmpty) {
      await box.deleteAll([for (final entry in removed) entry.key]);
      for (final entry in removed) {
        _accessTimes.remove(entry.key);
        _trimMetadata.remove(entry.key);
        _inventoryChanged(entry.bookId);
      }
      await _removeFromCatalogue(removed);
    }
    await _sweepCatalogues(await _catalogBox(), keepBook: keepBook);
  }

  Future<void> _removeFromCatalogue(
    List<({String key, String bookId, int bytes, int accessedAt})> removed,
  ) async {
    final box = await _catalogBox();
    final byBook = <String, List<({String chapterId, int bytes})>>{};
    for (final entry in removed) {
      final parts = _chapterKeyParts(entry.key);
      if (parts == null) continue;
      (byBook[parts[0]] ??= []).add((chapterId: parts[1], bytes: entry.bytes));
    }
    for (final item in byBook.entries) {
      final raw = await box.read('book:${item.key}');
      if (raw is! Map) continue;
      final record = _map(raw);
      final ids = _cachedIds(record).toSet();
      var removedBytes = 0;
      for (final chapter in item.value) {
        ids.remove(chapter.chapterId);
        removedBytes += chapter.bytes;
      }
      record['cachedChapterIds'] = ids.toList();
      record['cachedChapterCount'] = ids.length;
      record['cachedByteCount'] =
          ((record['cachedByteCount'] as num?)?.toInt() ?? 0) - removedBytes;
      await _storeCounts(box, item.key, record);
    }
  }

  /// Drops catalogue records whose book has no cached chapters. A detached
  /// catalogue younger than [catalogTtl] may belong to a download still in
  /// progress, so it is kept; the rest age out, and the survivors are capped at
  /// [maxEntries] so browsing books online cannot grow Hive without bound.
  Future<void> _sweepCatalogues(_ChapterCatalog box, {String? keepBook}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final ttl = catalogTtl.inMilliseconds;
    final detached = <({dynamic key, int cachedAt})>[];
    for (final key in box.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = await box.summary(key);
      if (raw != null &&
          ((raw['cachedChapterCount'] as num?)?.toInt() ?? 0) > 0) {
        continue;
      }
      detached.add((
        key: key,
        cachedAt:
            raw != null &&
                raw['cachedAt'] is num &&
                (raw['cachedAt'] as num).isFinite
            ? (raw['cachedAt'] as num).toInt()
            : 0,
      ));
    }
    if (detached.isEmpty) return;
    detached.sort((a, b) => a.cachedAt.compareTo(b.cachedAt));
    final keepKey = keepBook == null ? null : 'book:$keepBook';
    final doomed = <dynamic>{};
    var living = detached.length;
    for (final entry in detached) {
      if (entry.key != keepKey && now - entry.cachedAt >= ttl) {
        doomed.add(entry.key);
        living--;
      }
    }
    for (final entry in detached) {
      if (living <= maxEntries) break;
      if (entry.key == keepKey || doomed.contains(entry.key)) continue;
      doomed.add(entry.key);
      living--;
    }
    if (doomed.isEmpty) return;
    await box.deleteAll(doomed);
  }

  /// Reconciles debris left by old versions or by tests that write the
  /// chapter box directly. Production writes keep the catalogue exact; this
  /// pass only runs when the chapter box is already open (so it can never be
  /// the thing that opens a 200 MB box on the UI isolate).
  Future<void> _ensureCatalogueCoverage(_ChapterCatalog catalog) async {
    final data = _hive.isBoxOpen(_boxName)
        ? _hive.lazyBox<dynamic>(_boxName)
        : null;
    if (data == null) return;

    var catalogCount = 0;
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = await catalog.summary(key);
      if (raw != null) {
        catalogCount += (raw['cachedChapterCount'] as num?)?.toInt() ?? 0;
      }
    }
    var dataCount = 0;
    for (final key in data.keys) {
      if (!_invalidChapterKeys.contains(key) && _chapterKeyParts(key) != null) {
        dataCount++;
      }
    }
    if (catalogCount == dataCount) return;
    await _rebuildCatalogueFromData(catalog, data);
  }

  Future<void> _rebuildCatalogueFromData(
    _ChapterCatalog catalog,
    LazyBox<dynamic> data, {
    Set<String>? only,
  }) async {
    // Track IDs, not every book's chapter list, while reconciling bodies.
    final counts = <String, int>{};
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final id = key.substring('book:'.length);
      if (only != null && !only.contains(id)) continue;
      if (await catalog.summary(key) != null) counts[id] = 0;
    }
    final bytes = <String, int>{};
    final pinned = <String>{};
    final chapters = <String, List<Map<String, dynamic>>>{};
    var scanned = 0;
    for (final key in data.keys) {
      if (++scanned % 256 == 0) await Future<void>.delayed(Duration.zero);
      final parts = _chapterKeyParts(key);
      if (parts == null || (only != null && !only.contains(parts[0]))) continue;
      final raw = await data.get(key);
      if (!_matchesChapter(raw, parts[0], parts[1])) {
        _invalidChapterKeys.add(key as String);
        continue;
      }
      _invalidChapterKeys.remove(key);
      final bookId = parts[0];
      counts[bookId] = (counts[bookId] ?? 0) + 1;
      bytes[bookId] = (bytes[bookId] ?? 0) + _bytes(raw as Map);
      if (_isPinned(raw)) pinned.add(bookId);
      (chapters[bookId] ??= <Map<String, dynamic>>[]).add({
        'itemId': parts[1],
        'title': raw['title']?.toString() ?? '',
        'volumeName': '',
        'version': '',
      });
    }

    for (final item in counts.entries) {
      final key = 'book:${item.key}';
      final saved = await catalog.read(key);
      final record = saved is Map
          ? _map(saved)
          : <String, dynamic>{
              'id': item.key,
              'title': item.key,
              'cover': '',
              'chapters': <dynamic>[],
              'cachedAt': DateTime.now().millisecondsSinceEpoch,
            };
      record['cachedChapterIds'] = [
        for (final chapter in chapters[item.key] ?? const []) chapter['itemId'],
      ];
      record['cachedChapterCount'] = item.value;
      record['cachedByteCount'] = bytes[item.key] ?? 0;
      if (pinned.contains(item.key)) record['pinned'] = true;
      if (record['chapters'] is! List || (record['chapters'] as List).isEmpty) {
        record['chapters'] = chapters[item.key] ?? <Map<String, dynamic>>[];
      }
      await _storeCounts(catalog, item.key, record);
    }
  }

  /// Copies old `book:` records from the monolithic v1 box into the new
  /// catalogue box. The old box is opened lazily, so only the small book
  /// records are read here; chapter values are read to compute the
  /// per-book byte totals and are never kept in memory after the pass.
  Future<void> _migrateLegacyCatalogue(LazyBox<dynamic> catalog) async {
    final exists = await _hive.boxExists(_boxName);
    if (!exists) return;
    if (catalog.isNotEmpty) return;

    final old = await _hive.openLazyBox<dynamic>(_boxName);
    try {
      final keys = old.keys.toList();
      final bookKeys = <String>[];
      final chapterKeys = <dynamic>[];
      for (final key in keys) {
        if (key is! String) continue;
        if (key.startsWith('book:')) {
          bookKeys.add(key);
        } else if (key.startsWith('chapter:')) {
          chapterKeys.add(key);
        }
      }

      final counts = <String, int>{};
      final bytes = <String, int>{};
      final pinned = <String>{};
      final chapters = <String, List<Map<String, dynamic>>>{};
      for (final key in chapterKeys) {
        final parts = _chapterKeyParts(key);
        final raw = await old.get(key);
        if (parts == null || !_isChapter(raw)) continue;
        final bookId = parts[0];
        counts[bookId] = (counts[bookId] ?? 0) + 1;
        bytes[bookId] = (bytes[bookId] ?? 0) + _bytes(raw as Map);
        if (_isPinned(raw)) pinned.add(bookId);
        (chapters[bookId] ??= <Map<String, dynamic>>[]).add({
          'itemId': parts[1],
          'title': raw['title']?.toString() ?? '',
          'volumeName': '',
          'version': '',
        });
      }

      final records = <String, dynamic>{};
      for (final key in bookKeys) {
        final raw = await old.get(key);
        if (raw is! Map) continue;
        final bookId = key.substring('book:'.length);
        final record = _map(raw);
        record['cachedChapterIds'] = [
          for (final chapter in chapters[bookId] ?? const []) chapter['itemId'],
        ];
        record['cachedChapterCount'] = counts[bookId] ?? 0;
        record['cachedByteCount'] = bytes[bookId] ?? 0;
        if (pinned.contains(bookId)) record['pinned'] = true;
        if (record['chapters'] is! List ||
            (record['chapters'] as List).isEmpty) {
          record['chapters'] = chapters[bookId] ?? <Map<String, dynamic>>[];
        }
        records[key] = record;
      }
      for (final item in chapters.entries) {
        final key = 'book:${item.key}';
        if (records.containsKey(key)) continue;
        records[key] = {
          'id': item.key,
          'title': item.key,
          'cover': '',
          'chapters': item.value,
          'cachedChapterIds': [
            for (final chapter in item.value) chapter['itemId'],
          ],
          'cachedChapterCount': counts[item.key] ?? 0,
          'cachedByteCount': bytes[item.key] ?? 0,
          'cachedAt': DateTime.now().millisecondsSinceEpoch,
        };
      }
      if (records.isNotEmpty) await catalog.putAll(records);
    } finally {
      await old.close();
    }
  }
}

String formatCacheBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kib = bytes / 1024;
  if (kib < 1024) return '${kib.toStringAsFixed(kib < 10 ? 1 : 0)} KB';
  final mib = kib / 1024;
  return '${mib.toStringAsFixed(mib < 10 ? 1 : 0)} MB';
}
