import 'dart:async';
import 'dart:io' show SocketException;

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import 'app_log.dart';
import 'chapter_cache_store.dart';
import 'chapter_download.dart';
import 'chapter_text_formatter.dart';
import 'legado_book_service.dart';
import 'legado_http_client.dart';
import 'legado_reader_bridge.dart';
import 'legado_reader_catalogue.dart';
import 'legado_source_store.dart';

// A single missing page need not prevent the next chapter from being saved.
// Authentication, rate limits, invalid rules and disabled sources must stop.
bool canSkipLegadoFetchError(Object error) => switch (error) {
  LegadoHttpStatusError(:final statusCode) =>
    statusCode == 404 ||
        statusCode == 408 ||
        statusCode >= 500 && statusCode < 600,
  TimeoutException() || SocketException() || http.ClientException() => true,
  _ => false,
};

/// Only the scoped book id and the original, ordered chapter ids are journaled.
/// Reuse the existing book, catalogue and source stores. No rules, headers,
/// chapter bodies or expiring request URLs are copied into the queue.
class LegadoCacheQueue {
  static final instance = LegadoCacheQueue();
  static const _name = 'legado_pending_downloads_v1';
  final _tracked = <String, ChapterDownload>{};
  final unavailable = ValueNotifier<bool>(false);
  Box<dynamic>? _box;
  Future<void> _writes = Future.value();

  Future<void> restore({
    ChapterCache? cache,
    LegadoBookService? service,
  }) async {
    if (_box?.isOpen == true) return;
    final Box<dynamic> box;
    try {
      box = _box = await Hive.openBox<dynamic>(_name);
    } catch (_) {
      unavailable.value = true;
      rethrow;
    }
    final store = cache ?? ChapterCacheStore.instance;
    WholeBookDownload.changes.addListener(_changed);
    for (final id in box.keys.whereType<String>().toList()) {
      try {
        final raw = box.get(id);
        if (raw is! List || raw.isEmpty || raw.any((v) => v is! String)) {
          await box.delete(id);
          continue;
        }
        final saved = await store.savedCatalogue(id);
        if (saved == null || saved.id != id) {
          // A cache wipe invalidates a previous task.
          await box.delete(id);
          continue;
        }
        final byId = {
          for (final chapter in saved.chapters) chapter.itemId: chapter,
        };
        final targets = raw.map((v) => byId[v]).whereType<Chapter>().toList();
        if (targets.length != raw.length || raw.toSet().length != raw.length) {
          // A refreshed directory must not silently shift the requested range.
          AppLog.w('cache', '原目录的章节已变化，已跳过该缓存任务');
          await box.delete(id);
          continue;
        }
        final ids = await store.cachedChapterIds(id);
        final load = _RestoredTextLoader(
          id,
          service ?? LegadoBookService.instance,
        );
        final task = WholeBookDownload.restorePaused(
          cache: store,
          book: saved,
          targets: targets,
          cachedCount: targets.where((c) => ids.contains(c.itemId)).length,
          loader: load.call,
          canSkipFetchError: canSkipLegadoFetchError,
        );
        if (task != null) _tracked[id] = task;
      } catch (error, stack) {
        AppLog.w('cache', '无法恢复书源缓存任务', error: error, stack: stack);
      }
    }
  }

  void track(ChapterDownload task, Iterable<Chapter> targets) {
    if (_box?.isOpen != true || !task.value.running) return;
    final id = task.book.id;
    if (identical(task, _tracked[id])) return;
    _tracked[id] = task;
    final ids = [for (final c in targets) c.itemId];
    _write((box) => box.put(id, ids));
  }

  void _changed() {
    _tracked.removeWhere((id, task) {
      if (identical(WholeBookDownload.taskForBook(id), task) &&
          !task.value.isCompleted &&
          !task.value.cancelled) {
        return false;
      }
      _write((box) => box.delete(id));
      return true;
    });
  }

  void _write(Future<void> Function(Box<dynamic>) change) {
    final box = _box!;
    _writes = _writes.then((_) async {
      try {
        await change(box);
        unavailable.value = false;
      } catch (error, stack) {
        unavailable.value = true;
        AppLog.w('cache', '书源缓存任务记录失败', error: error, stack: stack);
      }
    });
  }

  @visibleForTesting
  Future<void> closeForTesting() async {
    WholeBookDownload.changes.removeListener(_changed);
    _tracked.clear();
    await _writes;
    await _box?.close();
    _box = null;
  }
}

/// Resolve only after the user resumes and a cache miss occurs. Keep the
/// session gate around both the directory lookup and its dependent requests.
class _RestoredTextLoader {
  _RestoredTextLoader(this.id, this.service);
  final String id;
  final LegadoBookService service;
  LegadoBookItem? _book;
  Future<LegadoReaderCatalogue>? _directory;
  LegadoBookSource? _source;

  Future<String> call(Chapter chapter) async {
    final book = _book ??= await LegadoReaderBridge.loadRememberedBook(id);
    if (book == null || book.scopedBookId != id) {
      throw StateError('原书信息已变化，请在书籍详情重新缓存');
    }
    final source = LegadoSourceStore.instance.findByUrl(book.sourceUrl);
    if (source == null || source.sourceId != book.sourceUrl) {
      throw StateError('原书源已移除，请重新导入');
    }
    LegadoReaderCatalogue.requireEnabled(source);
    return LegadoBookService.withSession(source, () async {
      LegadoReaderCatalogue.requireEnabled(source);
      if (!identical(_source, source)) {
        _directory = null;
        _source = source;
      }
      final pending = _directory ??= () async {
        if (source.needsBookInitialization) {
          await service.bookInfo(source, book);
        }
        return LegadoReaderCatalogue(await service.toc(source, book));
      }();
      final LegadoReaderCatalogue catalogue;
      try {
        catalogue = await pending;
      } catch (_) {
        if (identical(pending, _directory)) _directory = null;
        rethrow;
      }
      if (catalogue.chapterFor(chapter.itemId) == null) {
        throw StateError('目录已变化，请在书籍详情重新选择章节');
      }
      final text = await catalogue.load(source, book, chapter, service);
      return ChapterContent.fromPlainText(
        text,
        illustrationsChecked: true,
      ).toCacheText();
    });
  }
}
