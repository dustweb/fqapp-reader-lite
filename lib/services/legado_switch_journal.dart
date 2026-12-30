import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import 'app_log.dart';
import 'legado_switch_editions.dart';
import 'library_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_mark_moves.dart';
import 'shelf_group_store.dart';
import 'shelf_store.dart';

/// The book locators and verified sample are reusable even on cancellation.
/// Journal only the subsequent edits which transfer ownership between editions.
/// The journal has its own local box, outside shelf, backup and sync snapshots.
abstract final class LegadoSwitchJournal {
  static const _boxName = 'legado_switch_v1';
  static const _key = 'pending';
  static bool _busy = false;

  @visibleForTesting
  static Future<void> Function(String step)? checkpoint;

  /// Serialize commits without making a second, stale preview wait its turn.
  static Future<void> exclusive(Future<void> Function() action) async {
    if (_busy) throw StateError('已有换源操作正在进行，请稍后重试');
    _busy = true;
    try {
      await action();
    } finally {
      _busy = false;
    }
  }

  static Future<void> recover() => exclusive(() async {
    if (!await Hive.boxExists(_boxName)) return;
    final box = await Hive.openBox<String>(_boxName);
    final text = box.get(_key);
    if (text == null) return;
    await _restore(jsonDecode(text) as Map<String, dynamic>);
    await _clear(box);
  });

  static Future<void> _clear(Box<String> box) async {
    await box.delete(_key);
    await box.flush();
    // The journal can contain notes. Do not retain deleted frames indefinitely.
    await box.compact();
  }

  static Future<void> _restore(Map<String, dynamic> entry) async {
    final from = entry['from'] as String;
    final to = entry['to'] as String;
    final source = entry['source'] as String;
    final target = entry['target'] as String;
    if (from == to ||
        !from.startsWith('legado:') ||
        !to.startsWith('legado:') ||
        !source.startsWith('legado_') ||
        !target.startsWith('legado_')) {
      throw const FormatException('换源恢复记录无效');
    }
    if (entry['replacement'] case final String snapshot) {
      final committed = await ShelfStore.instance.recoverSourceReplacement(
        ShelfStore.keyFor('book', from, source: source),
        ShelfStore.keyFor('book', to, source: target),
        snapshot,
      );
      if (committed) return;
    }
    if (entry['same'] == true) {
      await LegadoSwitchEditions.restorePrevious(
        from,
        to,
        entry['previous'] as String?,
      );
    }
    if (entry['progress'] case final Map<String, dynamic> progress) {
      await LibraryStore.instance.recoverLegadoHistory(
        from: from,
        to: to,
        original: entry['original'] as Map<String, dynamic>?,
        prior: entry['prior'] as Map<String, dynamic>?,
        progress: progress,
      );
    }
    if (entry['marks'] case final Map<String, dynamic> marks) {
      await ReaderBookmarkStore.instance.recoverSwitchMarks(from, to, marks);
    }
    if (entry['group'] case final String group) {
      final groups = ShelfGroupStore.instance;
      if (!groups.isReady) throw StateError('等待书架分组就绪后恢复换源');
      final key = ShelfIdentity.contentKeyFor('book', to, source: target);
      final prior = entry['priorGroup'] as String;
      if (groups.groupOfKey(key) == group) {
        await groups.assignKeys(
          [key],
          groups.groups.containsKey(prior) ? prior : ShelfGroupStore.unfiled,
          expectedGroup: group,
        );
      }
    }
  }

  static Future<void> apply({
    required MediaItem before,
    required MediaItem after,
    required ShelfRecord? old,
    required bool sameWork,
    required ReaderMarkMoves moves,
    required Map<String, dynamic>? original,
    required Map<String, dynamic>? prior,
    required Map<String, dynamic>? progress,
    required VoidCallback validate,
  }) async {
    final box = await Hive.openBox<String>(_boxName);
    if (box.containsKey(_key)) throw StateError('上次换源尚未恢复，请重启应用后重试');
    final shelf = ShelfStore.instance;
    final groups = ShelfGroupStore.instance;
    final group = groups.groupOf(before);
    final priorGroup = groups.groupOf(after);
    final moveGroup = old != null && groups.isReady && group != priorGroup;
    final from = before.id, to = after.id;
    final entry = <String, dynamic>{
      'from': from,
      'to': to,
      'source': before.source,
      'target': after.source,
      if (old != null)
        'replacement': ShelfStore.replacementSnapshot(old, after),
      if (moveGroup) ...{'group': group, 'priorGroup': priorGroup},
      if (!moves.isEmpty) 'marks': moves.toJournal(),
      if (sameWork) ...{
        'same': true,
        'previous': await LegadoSwitchEditions.previousId(to),
        'original': original,
      },
      if (progress != null) ...{'progress': progress, 'prior': prior},
    };
    void check() {
      validate();
      if (moveGroup &&
          (groups.groupOf(before) != group || groups.groupOf(after) != group)) {
        throw StateError('书架分组已变化，请重新换源');
      }
    }

    Future<void> swap() async {
      await checkpoint?.call('previous');
      check();
      if (old != null) {
        await shelf.replaceBookSource(
          old,
          after,
          beforeRemove: () async {
            await checkpoint?.call('both');
            check();
          },
        );
      } else if (shelf.containsItem(before) || shelf.containsItem(after)) {
        throw StateError('书架已变化，请重新打开后换源');
      }
    }

    validate();
    await box.put(_key, jsonEncode(entry));
    await box.flush();
    try {
      await checkpoint?.call('prepared');
      if (moveGroup) {
        await groups.assignKeys(
          [ShelfStore.contentKeyOf(after)],
          group,
          expectedGroup: priorGroup,
        );
      }
      await checkpoint?.call('group');
      if (!moves.isEmpty) await ReaderBookmarkStore.instance.moveMarks(moves);
      await checkpoint?.call('marks');
      check();
      await LibraryStore.instance.switchLegadoHistory(
        from: from,
        to: to,
        expectedFrom: original,
        expectedTo: prior,
        sameWork: sameWork,
        progress: progress,
        commit: () async {
          await checkpoint?.call('history');
          check();
          if (sameWork) {
            await LegadoSwitchEditions.rememberPrevious(from, to, swap);
          } else {
            await swap();
          }
        },
      );
    } catch (_) {
      // The same conditional rollback is safe after a second interruption.
      await _restore(entry);
      await _clear(box);
      rethrow;
    }
    // Once the shelf has switched, failure to retire the recovery copy must
    // not make the UI retry an already committed transaction.
    if (old != null) {
      try {
        await shelf.flushSourceReplacement();
      } catch (error, stack) {
        // Keep the journal for startup to distinguish either durable state.
        AppLog.w('switch', '书架落盘失败，将在重启时核对换源结果', error: error, stack: stack);
        return;
      }
    }
    await checkpoint?.call('swapped');
    try {
      await _clear(box);
    } catch (error, stack) {
      AppLog.w('switch', '换源恢复记录清理失败', error: error, stack: stack);
      if (old == null && box.containsKey(_key)) {
        await _restore(entry);
        rethrow;
      }
    }
  }
}
