import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import 'reader_mark_moves.dart';

/// Prepared under the store's write lock. Journal both stores before the
/// directory swap, then write their records while the locks are still held.
typedef ReaderMarkMigration = ({
  ReaderMarkMoves moves,
  Future<void> Function(Directory backup, Future<void> Function() commit) apply,
});

/// Run inside the store's write queue. Compute all destinations before writing:
/// a destination can itself be an old key. Never clear the box or evict another
/// book to make room for the temporary union of both key sets.
Future<void> remapBookMarks(
  Box<dynamic> box,
  String bookId,
  (String, Map<String, dynamic>) Function(Map raw) remap,
  Future<void> Function(ReaderMarkMigration) install,
) async {
  final moves = ReaderMarkMoves();
  final original = <String, Map>{};
  final updated = <String, Map<String, dynamic>>{};
  for (final key in box.keys) {
    final raw = box.get(key);
    if (raw is! Map || raw['bookId'] != bookId) continue;
    final (destination, record) = remap(raw);
    if (key is! String ||
        record['bookId'] != bookId ||
        updated.containsKey(destination)) {
      throw const FormatException('重切后阅读标记位置冲突，已停止重切');
    }
    original[key] = raw;
    updated[destination] = record;
    moves.add(key, raw.cast<String, dynamic>(), destination, record);
  }
  final changed = {
    for (final e in updated.entries)
      if (!mapEquals(original[e.key], e.value)) e.key: e.value,
  };
  final added = changed.keys.where((k) => !original.containsKey(k)).toList();
  if (added.any(box.containsKey)) {
    throw const FormatException('阅读标记目标已被占用，已停止重切');
  }
  final removed = original.keys.where((k) => !updated.containsKey(k)).toList();
  Future<void> apply(Directory backup, Future<void> Function() commit) async {
    if (changed.isEmpty) return commit();
    final recovery = File('${backup.path}/${box.name}.resplit.json');
    // Keep the original records beside the old chapters until commit. If even
    // Hive rollback fails, the restored book retains this recovery copy.
    await recovery.create(exclusive: true);
    try {
      await recovery.writeAsString(jsonEncode(original), flush: true);
    } catch (_) {
      await recovery.delete();
      rethrow;
    }
    try {
      await box.putAll(changed);
      if (removed.isNotEmpty) await box.deleteAll(removed);
      await box.flush();
      await commit();
    } catch (_) {
      try {
        await box.putAll(original);
        if (added.isNotEmpty) await box.deleteAll(added);
        await box.flush();
      } catch (_) {
        throw const FormatException('阅读标记还原失败，已保留原始标记副本');
      }
      await recovery.delete();
      rethrow;
    }
  }

  await install((moves: moves, apply: apply));
}
