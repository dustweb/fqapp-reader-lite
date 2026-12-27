import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

/// Offsets are part of a mark's key. Write all destinations together, then
/// remove obsolete keys, so moving paragraph 1 to 2 and 2 to 3 loses neither.
class ReaderMarkMoves {
  ReaderMarkMoves() : _replaying = false;

  ReaderMarkMoves.fromJournal(Map<String, dynamic> data) : _replaying = true {
    _before.addAll(
      (data['before'] as Map).cast<String, Map<String, dynamic>>(),
    );
    _after.addAll((data['after'] as Map).cast<String, Map<String, dynamic>>());
  }

  final bool _replaying;
  final _before = <String, Map<String, dynamic>>{};
  final _after = <String, Map<String, dynamic>>{};

  bool get isEmpty => _before.isEmpty;
  Map<String, dynamic> toJournal() => {'before': _before, 'after': _after};

  void add(
    String oldKey,
    Map<String, dynamic> oldValue,
    String newKey,
    Map<String, dynamic> newValue,
  ) {
    if (oldKey == newKey && mapEquals(oldValue, newValue)) return;
    if (_after.containsKey(newKey)) throw StateError('多个标记指向同一位置');
    _before[oldKey] = oldValue;
    _after[newKey] = newValue;
  }

  Future<void> apply(Box<dynamic> box, {required bool undo}) async {
    final from = undo ? _after : _before;
    final to = undo ? _before : _after;
    for (final key in {...from.keys, ...to.keys}) {
      final stored = box.get(key);
      bool matches(Map<String, dynamic>? value) => stored == null
          ? value == null
          : stored is Map && mapEquals(stored, value);
      if (matches(from[key])) continue;
      if (_replaying) {
        // A kill can leave both keys, or a destination already replacing
        // another source key. Never overwrite a later user change.
        if (matches(to[key])) continue;
        debugPrint('本地图书标记已变更，保留当前记录');
        return;
      }
      throw StateError(from.containsKey(key) ? '标记已变更，请重试' : '标记位置冲突');
    }
    await box.putAll(to);
    try {
      await box.deleteAll(from.keys.where((k) => !to.containsKey(k)));
    } catch (_) {
      if (_replaying) rethrow;
      await box.putAll(from);
      await box.deleteAll(to.keys.where((k) => !from.containsKey(k)));
      rethrow;
    }
  }
}
