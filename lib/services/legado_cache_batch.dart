import 'dart:async';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import 'chapter_cache_store.dart';
import 'chapter_download.dart';
import 'chapter_text_formatter.dart';
import 'legado_book_service.dart';
import 'legado_cache_foreground.dart';
import 'legado_cache_queue.dart';
import 'legado_reader_catalogue.dart';

/// The saved directory stays complete even when a user selects only new
/// chapters or a range in reverse reading order.
class LegadoCacheBatch {
  LegadoCacheBatch({
    required this.source,
    required this.book,
    required List<LegadoChapterItem> chapters,
    LegadoBookService? service,
    ChapterCache? cache,
  }) : catalogue = LegadoReaderCatalogue(chapters),
       _service = service ?? LegadoBookService.instance,
       cache = cache ?? ChapterCacheStore.instance;

  final LegadoBookSource source;
  final LegadoBookItem book;
  final LegadoBookService _service;
  final ChapterCache cache;
  final LegadoReaderCatalogue catalogue;
  late final CachedBook saved = catalogue.cachedBook(book);

  static ChapterDownload start({
    required LegadoBookSource source,
    required LegadoBookItem book,
    required List<LegadoChapterItem> chapters,
    required Iterable<String> chapterIds,
    LegadoBookService? service,
    ChapterCache? cache,
  }) {
    final batch = LegadoCacheBatch(
      source: source,
      book: book,
      chapters: chapters,
      service: service,
      cache: cache,
    );
    final available = {
      for (final chapter in batch.saved.chapters) chapter.itemId: chapter,
    };
    final targets = <Chapter>[];
    for (final id in chapterIds) {
      final chapter = available.remove(id);
      if (chapter == null) throw StateError('目录已变化，请重新查更');
      targets.add(chapter);
    }
    return batch.startSelection(targets);
  }

  ChapterDownload startSelection(Iterable<Chapter> selection) {
    LegadoReaderCatalogue.requireEnabled(source);
    if (book.sourceUrl != source.sourceId) throw StateError('书源已变化，请重新打开');
    final previous = WholeBookDownload.taskForBook(saved.id)?.value;
    if (previous != null && (previous.running || previous.paused)) {
      throw StateError('本书已有缓存任务，请先在下载管理中处理');
    }
    final targets = selection.toList(growable: false);
    if (targets.isEmpty) throw StateError('没有可缓存的章节');
    unawaited(LegadoCacheForeground.instance.requestNotifications());
    final task = WholeBookDownload.start(
      cache: cache,
      sourceGate: LegadoBookService.sessionGate(source),
      canSkipFetchError: canSkipLegadoFetchError,
      book: saved,
      readingOrder: targets,
      loader: _load,
      startIndex: 0,
      count: targets.length,
    );
    if (cache is ChapterCacheStore) {
      LegadoCacheQueue.instance.track(task, targets);
    }
    return task;
  }

  Future<String> _load(Chapter chapter) async {
    final text = await catalogue.load(source, book, chapter, _service);
    // Legado already resolved the body. Avoid a second illustration request.
    return ChapterContent.fromPlainText(
      text,
      illustrationsChecked: true,
    ).toCacheText();
  }
}
