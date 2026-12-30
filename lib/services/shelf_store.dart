import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as path;

import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import '../models/shuqi_book.dart';
import 'cover_url_expiry.dart';

/// One 加入书架 record.
class ShelfRecord {
  static const editableFields = <String>{
    'title',
    'author',
    'cover',
    'intro',
    'categories',
    'note',
  };

  final MediaItem item;
  final DateTime addedAt;

  /// Epoch milliseconds when the book was pinned to the top of the shelf.
  /// Null (or <= 0) means unpinned.
  final int? pinnedAt;

  /// Optional user note attached to this bookshelf entry.
  final String note;

  /// Metadata fields explicitly edited by the user; prevents upstream syncs
  /// (e.g. Fanqie enrichment) from silently overwriting custom edits.
  final Set<String> editedFields;

  const ShelfRecord({
    required this.item,
    required this.addedAt,
    this.pinnedAt,
    this.note = '',
    this.editedFields = const <String>{},
  });

  bool get pinned => pinnedAt != null && pinnedAt! > 0;

  ShelfRecord copyWith({
    MediaItem? item,
    DateTime? addedAt,
    Object? pinnedAt = _shelfRecordSentinel,
    String? note,
    Set<String>? editedFields,
  }) => ShelfRecord(
    item: item ?? this.item,
    addedAt: addedAt ?? this.addedAt,
    pinnedAt: identical(pinnedAt, _shelfRecordSentinel)
        ? this.pinnedAt
        : pinnedAt as int?,
    note: note ?? this.note,
    editedFields: editedFields ?? this.editedFields,
  );
}

const Object _shelfRecordSentinel = Object();

/// The device-local 加入书架 collection.
///
/// The official client keeps this on the account: the shelf's 书架 tab lists
/// the favourites that sync across devices, and short dramas reach it through
/// 追剧. The backend has no favourites endpoint and this app has no login, so the
/// shelf is a Hive box next to the reading history instead. Records carry the
/// same fields the history does, so one set of cards renders both.
///
/// Note: 官方把「加入书架 / 追剧」存在账号上，这里退化为本地集合；理由与被否掉的
/// 方案见 .agents/notes/implemented/feature/2026-09-20-official-bookshelf.md
class ShelfStore {
  ShelfStore._();

  static final ShelfStore instance = ShelfStore._();

  static const boxName = 'shelf';

  Box<dynamic>? _box;
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  /// Bumps on every write; the shelf page rebuilds from it.
  ValueListenable<int> get listenable => _revision;

  bool get isReady => _openBox != null;

  /// The box, but only while it is usable. A closed box (Hive.close() between
  /// test cases, a failed reopen) reads as "no local shelf" instead of throwing
  /// out of every card on the page.
  Box<dynamic>? get _openBox {
    final box = _box;
    return box != null && box.isOpen ? box : null;
  }

  /// The stable key of one shelf entry. The series id wins over the item id for
  /// the same reason the detail page prefers it: a short drama can be opened
  /// from a single episode and must still land on the series.
  ///
  /// The source is part of the identity: a 书旗 book shares numeric ids with
  /// 番茄 books, and without the prefix one would look like the other. The
  /// fanqie prefix is omitted so every existing record keeps its exact key.
  static String keyFor(String kind, String id, {String source = 'fanqie'}) =>
      ShelfIdentity.storageKeyFor(kind, id, source: source);

  static String keyOf(MediaItem item) => ShelfIdentity.storageKeyOf(item);

  /// The source-qualified identity without the `shelf_v1:` storage prefix.
  static String contentKeyOf(MediaItem item) =>
      ShelfIdentity.contentKeyOf(item);

  Future<void> init() async {
    if (_openBox != null) return;
    final box = await Hive.openBox<dynamic>(boxName);
    await _migrateShuqiReaderEntries(box);
    await _migrateDottedPluginEntries(box);
    _box = box;
    _revision.value++;
  }

  Future<void> _migrateDottedPluginEntries(Box<dynamic> box) async {
    final additions = <String, dynamic>{};
    final oldKeys = <dynamic>[];
    for (final key in box.keys.toList(growable: false)) {
      final rawValue = box.get(key);
      if (key is! String || rawValue is! Map) continue;
      final raw = Map<dynamic, dynamic>.from(rawValue);
      final source = raw['source'];
      final kind = raw['kind'];
      final id = raw['id'];
      if (source is! String ||
          !source.contains('.') ||
          !ShelfIdentity.isValidSource(source) ||
          kind is! String ||
          !ShelfIdentity.kinds.contains(kind) ||
          id is! String ||
          id.isEmpty) {
        continue;
      }

      final seriesId = raw['seriesId'];
      final contentId = seriesId is String && seriesId.isNotEmpty
          ? seriesId
          : id;
      // Before dotted plugin IDs were accepted, these records were physically
      // stored as Fanqie keys. Move only records whose old key proves that exact
      // normalization path; unrelated or malformed records stay untouched.
      if (key != keyFor(kind, contentId)) continue;
      final target = keyFor(kind, contentId, source: source);
      if (target == key) continue;

      if (box.containsKey(target)) {
        final canonicalValue = box.get(target);
        if (canonicalValue is! Map ||
            !_sameShelfIdentity(
              canonicalValue,
              target,
              source: source,
              kind: kind,
              contentId: contentId,
            )) {
          // A conflicting physical record is ambiguous. Keep both originals;
          // never delete or merge data solely because a key collides.
          continue;
        }
        additions[target] = _mergePluginShelfRecords(
          raw,
          Map<dynamic, dynamic>.from(canonicalValue),
          source,
        );
      } else {
        additions[target] = raw;
      }
      oldKeys.add(key);
    }

    if (oldKeys.isEmpty) return;
    if (additions.isNotEmpty) await box.putAll(additions);
    // Flush the source-qualified copy before deleting any old physical key.
    await box.flush();
    await box.deleteAll(oldKeys);
    await box.flush();
  }

  bool _sameShelfIdentity(
    Map<dynamic, dynamic> raw,
    String storageKey, {
    required String source,
    required String kind,
    required String contentId,
  }) {
    final item = _itemFrom(raw, storageKey: storageKey);
    if (item == null) return false;
    final itemContentId = item.seriesId?.isNotEmpty == true
        ? item.seriesId!
        : item.id;
    return item.source == source &&
        item.kind == kind &&
        itemContentId == contentId;
  }

  Map<dynamic, dynamic> _mergePluginShelfRecords(
    Map<dynamic, dynamic> legacy,
    Map<dynamic, dynamic> canonical,
    String source,
  ) {
    final merged = <dynamic, dynamic>{...legacy, ...canonical};
    final legacyEdited = _editedFields(legacy);
    final canonicalEdited = _editedFields(canonical);
    final allEdited = <String>{...legacyEdited, ...canonicalEdited};
    for (final field in legacyEdited.difference(canonicalEdited)) {
      if (legacy.containsKey(field)) {
        merged[field] = legacy[field];
      } else {
        merged.remove(field);
      }
    }

    final oldNote = legacy['note'];
    final newNote = canonical['note'];
    if (!canonicalEdited.contains('note') &&
        oldNote is String &&
        oldNote.isNotEmpty) {
      if (newNote is! String || newNote.isEmpty) {
        merged['note'] = oldNote;
      } else if (newNote != oldNote) {
        merged['note'] = '$oldNote\n$newNote';
      }
    }

    final legacyPin = _pinnedAt(legacy);
    final canonicalPin = _pinnedAt(canonical);
    final pins = [?legacyPin, ?canonicalPin];
    if (pins.isEmpty) {
      merged.remove('pinnedAt');
    } else {
      merged['pinnedAt'] = pins.reduce((a, b) => a < b ? a : b);
    }

    final addedAt = [
      if (_addedAt(legacy).millisecondsSinceEpoch > 0)
        _addedAt(legacy).millisecondsSinceEpoch,
      if (_addedAt(canonical).millisecondsSinceEpoch > 0)
        _addedAt(canonical).millisecondsSinceEpoch,
    ];
    if (addedAt.isNotEmpty) {
      merged['addedAt'] = addedAt.reduce((a, b) => a < b ? a : b);
    }
    if (allEdited.isNotEmpty) {
      merged['editedFields'] = allEdited.toList()..sort();
    } else {
      merged.remove('editedFields');
    }
    merged['source'] = source;
    return merged;
  }

  Future<void> _migrateShuqiReaderEntries(Box<dynamic> box) async {
    final readerId = RegExp(r'^shuqi:([0-9]+)$');
    final additions = <String, dynamic>{};
    final oldKeys = <String>[];
    for (final key in box.keys) {
      final raw = box.get(key);
      if (key is! String || raw is! Map || raw['kind'] != 'book') continue;
      final id = raw['id'];
      if (id is! String || key != keyFor('book', id)) continue;
      final bookId = readerId.firstMatch(id)?.group(1);
      if (bookId == null || !ShelfIdentity.isValidContentId(bookId)) continue;
      if ((raw['source'] != null && raw['source'] != ShelfIdentity.fanqie) ||
          raw['seriesId'] != null ||
          raw['episodeId'] != null) {
        continue;
      }
      final target = keyFor('book', bookId, source: shuqiSourceId);
      if (box.containsKey(target)) {
        final existing = box.get(target);
        final item = existing is Map
            ? _itemFrom(existing, storageKey: target)
            : null;
        if (item == null ||
            item.id != bookId ||
            item.kind != 'book' ||
            !isShuqiItem(item) ||
            item.seriesId != null ||
            item.episodeId != null) {
          continue;
        }
      } else {
        additions[target] = {...raw, 'id': bookId, 'source': shuqiSourceId};
      }
      oldKeys.add(key);
    }
    if (oldKeys.isNotEmpty) {
      // Older readers saved their session ID as a fanqie shelf entry (#270).
      // Keep addedAt and any canonical record; flush before removing old keys
      // so an interrupted migration can retry without losing the book.
      if (additions.isNotEmpty) await box.putAll(additions);
      await box.flush();
      await box.deleteAll(oldKeys);
    }
    await box.flush();
  }

  bool contains(String kind, String id, {String source = 'fanqie'}) {
    final value = _openBox?.get(keyFor(kind, id, source: source));
    return value is Map;
  }

  bool containsItem(MediaItem item) => _openBox?.get(keyOf(item)) is Map;

  /// Read just the edited cover from the in-memory shelf for search/detail.
  /// An empty edit clears the override. Use the source-qualified key.
  String? editedCoverOf(MediaItem item) => editedCoverOfKey(keyOf(item));

  String? editedCoverOfKey(String storageKey) {
    final raw = _openBox?.get(storageKey);
    if (raw is! Map || !_editedFields(raw).contains('cover')) return null;
    final path = raw['cover'];
    if (path is! String || path.trim().isEmpty) return null;
    return path.trim();
  }

  ShelfRecord? recordOfKey(String storageKey) {
    final raw = _openBox?.get(storageKey);
    if (raw is! Map) return null;
    return _recordFrom(raw, storageKey: storageKey);
  }

  ShelfRecord? recordOf(MediaItem item) => recordOfKey(keyOf(item));

  /// Ignore unreadable entries just as [records] does, without sorting a shelf.
  bool get hasRecords {
    final box = _openBox;
    if (box == null) return false;
    return box.keys.any((key) {
      final raw = box.get(key);
      return raw is Map && _recordFrom(raw, storageKey: key.toString()) != null;
    });
  }

  /// Newest first. Callers that need the official ordering (置顶 → 最近阅读)
  /// sort further; this is only the storage order.
  List<ShelfRecord> records() {
    final box = _openBox;
    if (box == null) return const [];
    final records = <ShelfRecord>[];
    for (final key in box.keys) {
      final raw = box.get(key);
      if (raw is! Map) continue;
      final record = _recordFrom(raw, storageKey: key.toString());
      if (record == null) continue;
      records.add(record);
    }
    records.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return records;
  }

  /// Toggles pin state for [item]. Returns `true` when pinned afterwards.
  Future<bool> togglePin(MediaItem item) async {
    final box = _openBox;
    if (box == null) return false;
    final key = keyOf(item);
    final current = recordOfKey(key);
    if (current == null) return false;
    final nextPinnedAt = current.pinned
        ? null
        : DateTime.now().millisecondsSinceEpoch;
    final updated = current.copyWith(pinnedAt: nextPinnedAt);
    await box.put(key, _recordOfRecord(updated));
    _revision.value++;
    return updated.pinned;
  }

  /// Sets pin state for all matching shelf [storageKeys] in one batch.
  Future<void> setPinnedKeys(
    Iterable<String> storageKeys, {
    required bool pinned,
  }) async {
    final box = _openBox;
    if (box == null) return;
    final base = DateTime.now().millisecondsSinceEpoch;
    final writes = <String, dynamic>{};
    var offset = 0;
    for (final key in storageKeys) {
      final current = recordOfKey(key);
      if (current == null) continue;
      if (current.pinned == pinned) continue;
      final next = current.copyWith(pinnedAt: pinned ? base + offset++ : null);
      writes[key] = _recordOfRecord(next);
    }
    if (writes.isEmpty) return;
    await box.putAll(writes);
    _revision.value++;
  }

  /// With an editor's [original] snapshot, apply only the user's changes to
  /// the current record. Recheck after any asynchronous cover processing.
  Future<void> updateRecord(ShelfRecord record, {ShelfRecord? original}) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final key = keyOf(record.item);
    final next = _recordOfRecord(record);
    if (original == null) {
      await box.put(key, next);
    } else {
      final current = box.get(key);
      if (current is! Map ||
          key != keyOf(original.item) ||
          _addedAt(current).millisecondsSinceEpoch !=
              original.addedAt.millisecondsSinceEpoch) {
        throw const FormatException('书架记录已移除或替换，请重新打开后编辑');
      }
      final merged = Map<String, dynamic>.from(current);
      final before = _recordOfRecord(original);
      final edited = {..._editedFields(current)};
      for (final field in [...ShelfRecord.editableFields, 'pinnedAt']) {
        final unchanged = field == 'categories'
            ? listEquals(original.item.categories, record.item.categories)
            : before[field] == next[field];
        final manual = record.editedFields.contains(field);
        if (unchanged && manual == original.editedFields.contains(field)) {
          continue;
        }
        if (next.containsKey(field)) {
          merged[field] = next[field];
        } else {
          merged.remove(field);
        }
        if (manual) {
          edited.add(field);
        } else {
          edited.remove(field);
        }
      }
      if (edited.isEmpty) {
        merged.remove('editedFields');
      } else {
        merged['editedFields'] = edited.toList()..sort();
      }
      await box.put(key, merged);
    }
    _revision.value++;
  }

  static Map<String, dynamic> _sourceReplacement(
    ShelfRecord old,
    MediaItem target,
  ) {
    final keep = old.editedFields.contains;
    final updated = old.copyWith(
      item: target.copyWith(
        title: keep('title') ? old.item.title : null,
        author: keep('author') ? old.item.author : null,
        cover: keep('cover') ? old.item.cover : null,
        intro: keep('intro') ? old.item.intro : null,
        categories: keep('categories') ? old.item.categories : null,
      ),
    );
    return _recordOfRecord(updated);
  }

  static String replacementSnapshot(ShelfRecord old, MediaItem target) =>
      jsonEncode(_sourceReplacement(old, target));

  Future<void> flushSourceReplacement() async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    await box.flush();
  }

  /// Re-key one edition without toggling or overwriting another shelf book.
  /// The original remains readable until its replacement has been persisted.
  Future<void> replaceBookSource(
    ShelfRecord expected,
    MediaItem target, {
    required Future<void> Function() beforeRemove,
  }) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final from = keyOf(expected.item);
    final to = keyOf(target);
    final old = recordOfKey(from);
    if (old == null ||
        jsonEncode(_recordOfRecord(old)) !=
            jsonEncode(_recordOfRecord(expected)) ||
        box.containsKey(to)) {
      throw StateError('书架已变化，请重新打开后换源');
    }
    final original = box.get(from);
    final next = _sourceReplacement(old, target);
    await box.put(to, next);
    try {
      await box.flush();
      await beforeRemove();
      if (!identical(box.get(from), original) ||
          !identical(box.get(to), next)) {
        throw StateError('书架已变化，请重新打开后换源');
      }
      await box.delete(from);
    } catch (_) {
      if (identical(box.get(to), next)) await box.delete(to);
      rethrow;
    } finally {
      _revision.value++;
    }
  }

  /// When both entries survived, remove only the provisional copy written
  /// by this swap. Once the original has gone the swap was committed.
  Future<bool> recoverSourceReplacement(
    String from,
    String to,
    String snapshot,
  ) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    if (!box.containsKey(from)) return box.containsKey(to);
    final target = box.get(to);
    if (target is Map && jsonEncode(target) == snapshot) {
      await box.delete(to);
      await box.flush();
      _revision.value++;
    }
    return false;
  }

  /// Adds the item, or removes it when it is already on the shelf.
  /// Returns true when the item is on the shelf afterwards.
  Future<bool> toggle(MediaItem item) async {
    final box = _openBox;
    if (box == null) return false;
    final key = keyOf(item);
    if (box.get(key) is Map) {
      await box.delete(key);
      _revision.value++;
      return false;
    }
    await box.put(key, _recordOf(item, DateTime.now()));
    _revision.value++;
    return true;
  }

  Future<void> add(MediaItem item) async {
    final box = _openBox;
    if (box == null) return;
    await box.put(keyOf(item), _recordOf(item, DateTime.now()));
    _revision.value++;
  }

  Future<void> removeKeys(Iterable<String> keys) async {
    final box = _openBox;
    if (box == null) return;
    final known = keys.toSet();
    if (known.isEmpty) return;
    await box.deleteAll(known.where(box.containsKey));
    _revision.value++;
  }

  /// 撤销「移出书架」：把记录按**原 addedAt** 写回（`_recordOf` 含 addedAt
  /// 字段，schema 不变）。页面在移出前把选中的 [ShelfRecord] 暂存在内存
  /// 闭包里，SnackBar 撤销时调这里恢复。
  ///
  /// 仅内存级：进程死亡即失效，诚实不做伪恢复。
  Future<void> restoreAll(Iterable<ShelfRecord> records) async {
    final box = _openBox;
    if (box == null) return;
    final writes = <String, dynamic>{};
    var wrote = false;
    for (final record in records) {
      writes[keyOf(record.item)] = _recordOfRecord(record);
      wrote = true;
      if (writes.length >= 256) {
        await box.putAll(writes);
        writes.clear();
      }
    }
    if (writes.isNotEmpty) await box.putAll(writes);
    if (wrote) _revision.value++;
  }

  Future<void> clear() async {
    final box = _openBox;
    if (box == null) return;
    await box.clear();
    _revision.value++;
  }

  /// Replaces the entire local shelf box atomically (used for snapshot rollback).
  Future<void> replaceAllForRollback(Iterable<ShelfRecord> records) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    await box.clear();
    final writes = {
      for (final record in records) keyOf(record.item): _recordOfRecord(record),
    };
    if (writes.isNotEmpty) await box.putAll(writes);
    await box.flush();
    _revision.value++;
  }

  /// The check and putAll are synchronous up to the first await, so another
  /// shelf action cannot slip between the check and Hive's in-memory update.
  Future<int> mergeBackup(Iterable<ShelfRecord> records) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final missing = {
      for (final record in records)
        if (box.get(keyOf(record.item)) is! Map)
          keyOf(record.item): _recordOfRecord(record),
    };
    if (missing.isEmpty) {
      // A retry after a failed flush must still retry durable persistence.
      await box.flush();
      return 0;
    }
    try {
      await box.putAll(missing);
      await box.flush();
    } finally {
      // A failed disk write can still have changed part of the visible box.
      _revision.value++;
    }
    return missing.length;
  }

  /// Recheck inside the synchronous batch builder: a book added while the
  /// preview was open must never be rewritten, even to fill a missing field.
  Future<int> addMissingFanqie(Iterable<MediaItem> selected) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final writes = <String, dynamic>{};
    final now = DateTime.now();
    for (final item in selected) {
      if (item.source != ShelfIdentity.fanqie || item.kind != 'book') continue;
      final key = keyOf(item);
      if (box.get(key) == null) writes[key] = _recordOf(item, now);
    }
    if (writes.isEmpty) return 0;
    await box.putAll(writes);
    _revision.value++;
    return writes.length;
  }

  /// Reuses the same shelf keys and card model. Enrich existing cards while
  /// preserving the user's local shelf ordering and collection membership.
  Future<int> mergeFanqie(Iterable<ShelfRecord> records) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final writes = <String, dynamic>{};
    for (final record in records) {
      final key = keyOf(record.item);
      final old = writes[key] ?? box.get(key);
      final next = _recordOfRecord(record);
      if (old is Map) {
        next['addedAt'] = old['addedAt'];
        if (old['pinnedAt'] != null) next['pinnedAt'] = old['pinnedAt'];
        // A library import can omit the status previously obtained from detail.
        if (!_knownCreationStatus(next['creationStatus']) &&
            _knownCreationStatus(old['creationStatus'])) {
          next['creationStatus'] = old['creationStatus'];
        }
        if (old['note'] is String && (old['note'] as String).isNotEmpty) {
          next['note'] = old['note'];
        }
        final edited = _editedFields(old);
        if (edited.isNotEmpty) {
          next['editedFields'] = edited.toList()..sort();
          for (final field in edited) {
            if (old.containsKey(field)) {
              next[field] = old[field];
            } else {
              next.remove(field);
            }
          }
        }
        for (final field in ['title', 'cover', 'author', 'badge', 'ep']) {
          if (edited.contains(field)) continue;
          final nextVal = next[field];
          final oldVal = old[field];
          final nextMissing =
              nextVal == '' || (field == 'title' && nextVal == '未知作品');
          final oldUsable =
              oldVal is String &&
              oldVal.isNotEmpty &&
              (field != 'title' || oldVal != '未知作品');
          if (nextMissing && oldUsable) {
            next[field] = oldVal;
          }
        }
      }
      writes[key] = next;
    }
    if (writes.isEmpty) return 0;
    try {
      await box.putAll(writes);
      await box.flush();
    } finally {
      _revision.value++;
    }
    return writes.length;
  }

  /// Backfills missing title/cover/author on an existing shelf record (for
  /// example, books imported without detail metadata) without overwriting
  /// user-edited fields or already-populated real values.
  ///
  /// For `cover`, an expired/expiring signed CDN URL (`x-expires`) is refreshed
  /// automatically; when [refreshCover] is `true` (fresh metadata from detail
  /// or update probes), a non-user-edited remote cover is also updated when the
  /// upstream asset URL changes. An explicit [creationStatus] may change
  /// independently of the chapter count.
  Future<bool> backfillMetadata(
    MediaItem item, {
    String? title,
    String? cover,
    String? author,
    String? ep,
    int? creationStatus,
    bool refreshCover = false,
    DateTime? now,
  }) => backfillMetadataBatch(
    [
      // Only the supplied metadata is fresh. The caller's item is an identity
      // and may contain an earlier status or cover.
      item.copyWith(
        title: title ?? '',
        cover: cover ?? '',
        author: author ?? '',
        ep: ep ?? '',
        creationStatus: creationStatus ?? -1,
      ),
    ],
    refreshCover: refreshCover,
    now: now,
  );

  /// Merge one response page against the current records, then notify once.
  /// A removed book must stay removed even when its request is still in flight.
  Future<bool> backfillMetadataBatch(
    Iterable<MediaItem> updates, {
    bool refreshCover = false,
    DateTime? now,
  }) async {
    final box = _openBox;
    if (box == null) return false;
    final writes = <String, dynamic>{};
    for (final update in updates) {
      final key = keyOf(update);
      final old = box.get(key);
      if (old is! Map) continue;
      final next = _mergeMetadata(old, update, refreshCover, now);
      if (next != null) writes[key] = next;
    }
    if (writes.isEmpty) return false;
    await box.putAll(writes);
    _revision.value++;
    return true;
  }

  Map<String, dynamic>? _mergeMetadata(
    Map<dynamic, dynamic> old,
    MediaItem update,
    bool refreshCover,
    DateTime? now,
  ) {
    final edited = _editedFields(old);
    final next = Map<String, dynamic>.from(old);
    var changed = false;

    void maybeFill(String field, String? incoming) {
      if (edited.contains(field)) return;
      final value = incoming?.trim() ?? '';
      if (value.isEmpty || (field == 'title' && value == '未知作品')) return;
      final current = next[field]?.toString().trim() ?? '';
      final missing =
          current.isEmpty || (field == 'title' && current == '未知作品');
      if (!missing) return;
      next[field] = value;
      changed = true;
    }

    maybeFill('title', update.title);
    if (!edited.contains('cover')) {
      final incomingCover = update.cover.trim();
      final currentCover = next['cover']?.toString().trim() ?? '';
      if (shouldReplaceShelfCover(
        currentCover,
        incomingCover,
        allowReplaceValid: refreshCover,
        now: now,
      )) {
        next['cover'] = incomingCover;
        changed = true;
      }
    }
    maybeFill('author', update.author);
    maybeFill('ep', update.ep);
    final status = update.creationStatus;
    if (_knownCreationStatus(status) && next['creationStatus'] != status) {
      next['creationStatus'] = status;
      changed = true;
    }
    return changed ? next : null;
  }

  static bool _knownCreationStatus(Object? value) =>
      value == 0 || value == 1 || value == 4;

  Future<bool> applySyncedRecords({
    required List<ShelfRecord> incoming,
    required bool Function(List<ShelfRecord>) acceptsCurrent,
  }) => reconcileSyncedRecords(
    (current) => acceptsCurrent(current) ? incoming : null,
  );

  /// Resolve against the live rows and start the Hive batch without yielding.
  /// Null skips the batch. A user toggle after putAll starts wins naturally.
  Future<bool> reconcileSyncedRecords(
    List<ShelfRecord>? Function(List<ShelfRecord> current) resolve,
  ) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final current = records();
    final incoming = resolve(current);
    if (incoming == null) return false;
    final writes = <String, dynamic>{
      for (final record in incoming)
        if (record.item.source == ShelfIdentity.fanqie)
          keyOf(record.item): _recordOfRecord(record),
    };
    for (final record in current) {
      if (record.item.source != ShelfIdentity.fanqie ||
          (record.item.seriesId ?? record.item.id).startsWith('local_')) {
        continue;
      }
      final key = keyOf(record.item);
      final next = writes.putIfAbsent(key, () => null);
      // Backups omit device paths. Keep a picked cover only on this device
      // when both records still describe the same manual cover slot.
      if (next is Map &&
          next['addedAt'] == record.addedAt.millisecondsSinceEpoch &&
          next['cover'] == '' &&
          record.editedFields.contains('cover') &&
          _editedFields(next).contains('cover') &&
          path.isAbsolute(record.item.cover)) {
        next['cover'] = record.item.cover;
      }
    }
    await box.putAll(writes);
    await box.flush();
    _revision.value++;
    return true;
  }

  static Map<String, dynamic> _recordOfRecord(ShelfRecord record) => _recordOf(
    record.item,
    record.addedAt,
    pinnedAt: record.pinnedAt,
    note: record.note,
    editedFields: record.editedFields,
  );

  static Map<String, dynamic> _recordOf(
    MediaItem item,
    DateTime addedAt, {
    int? pinnedAt,
    String note = '',
    Set<String> editedFields = const <String>{},
  }) {
    final normalizedEdited = [
      for (final field in editedFields)
        if (ShelfRecord.editableFields.contains(field)) field,
    ]..sort();
    return {
      'id': item.id,
      'kind': item.kind,
      'title': item.title,
      'cover': item.cover,
      'author': item.author,
      'badge': item.badge,
      'ep': item.ep,
      // 番茄是默认来源，省略字段让旧记录形状保持不变。
      if (item.source != 'fanqie') 'source': item.source,
      if (item.intro.isNotEmpty) 'intro': item.intro,
      if (item.categories.isNotEmpty) 'categories': item.categories,
      if (item.creationStatus >= 0) 'creationStatus': item.creationStatus,
      if (item.wordNumber > 0) 'wordNumber': item.wordNumber,
      'seriesId': item.seriesId,
      'episodeId': item.episodeId,
      'addedAt': addedAt.millisecondsSinceEpoch,
      if (pinnedAt != null && pinnedAt > 0) 'pinnedAt': pinnedAt,
      if (note.isNotEmpty) 'note': note,
      if (normalizedEdited.isNotEmpty) 'editedFields': normalizedEdited,
    };
  }

  static ShelfRecord? _recordFrom(
    Map<dynamic, dynamic> raw, {
    String? storageKey,
  }) {
    // The storage key carries the source prefix for non-fanqie records;
    // passing it through lets a legacy record that never wrote `source`
    // heal its source instead of being read as a 番茄 book.
    final item = _itemFrom(raw, storageKey: storageKey);
    if (item == null) return null;
    return ShelfRecord(
      item: item,
      addedAt: _addedAt(raw),
      pinnedAt: _pinnedAt(raw),
      note: raw['note'] is String ? raw['note'] as String : '',
      editedFields: _editedFields(raw),
    );
  }

  static int? _pinnedAt(Map<dynamic, dynamic> raw) {
    final value = raw['pinnedAt'];
    const maxMilliseconds = 8640000000000000;
    return value is num &&
            value.isFinite &&
            value > 0 &&
            value <= maxMilliseconds
        ? value.toInt()
        : null;
  }

  static Set<String> _editedFields(Map<dynamic, dynamic> raw) {
    final value = raw['editedFields'];
    if (value is! List) return const <String>{};
    final result = <String>{
      for (final entry in value)
        if (entry is String && ShelfRecord.editableFields.contains(entry))
          entry,
    };
    return result.isEmpty ? const <String>{} : Set.unmodifiable(result);
  }

  static DateTime _addedAt(Map<dynamic, dynamic> raw) {
    final value = raw['addedAt'];
    // The backup contract uses epoch 0 for an unknown collection time.
    const maxMilliseconds = 8640000000000000;
    return value is num &&
            value.isFinite &&
            value >= 0 &&
            value <= maxMilliseconds
        ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
        : DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// A broken record must not take the whole shelf down with it: unknown shapes
  /// are skipped, which is the same rule the history list follows.
  ///
  /// The source is resolved in three steps: an explicit valid `source` field,
  /// then the source prefix of the storage key (self-healing for records
  /// written before that field existed), then fanqie.
  static MediaItem? _itemFrom(Map<dynamic, dynamic> raw, {String? storageKey}) {
    final id = raw['id']?.toString() ?? '';
    final title = raw['title']?.toString() ?? '';
    if (id.isEmpty && title.isEmpty) return null;
    final recordedSource = raw['source']?.toString() ?? '';
    final source =
        recordedSource.isNotEmpty && ShelfIdentity.isValidSource(recordedSource)
        ? recordedSource
        : _sourceFromStorageKey(storageKey);
    return MediaItem(
      id: id,
      title: title.isEmpty ? '未知作品' : title,
      cover: raw['cover']?.toString() ?? '',
      author: raw['author']?.toString() ?? '',
      badge: raw['badge']?.toString() ?? '',
      ep: raw['ep']?.toString() ?? '',
      kind: raw['kind']?.toString() ?? 'book',
      source: source,
      intro: raw['intro']?.toString() ?? '',
      categories: [
        if (raw['categories'] is List)
          for (final value in raw['categories'] as List)
            if (value is String && value.isNotEmpty) value,
      ],
      creationStatus: raw['creationStatus'] is num
          ? (raw['creationStatus'] as num).toInt()
          : -1,
      wordNumber: raw['wordNumber'] is num
          ? (raw['wordNumber'] as num).toInt()
          : 0,
      seriesId: raw['seriesId']?.toString(),
      episodeId: raw['episodeId']?.toString(),
    );
  }

  static String _sourceFromStorageKey(String? storageKey) {
    if (storageKey == null) return 'fanqie';
    final contentKey = storageKey.startsWith(ShelfIdentity.storagePrefix)
        ? storageKey.substring(ShelfIdentity.storagePrefix.length)
        : storageKey;
    return ShelfIdentity.parseContentKey(contentKey)?.source ?? 'fanqie';
  }
}
