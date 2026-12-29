import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import 'api_client.dart' show EmptyChapterException;
import 'chapter_cache_store.dart';
import 'chapter_text_formatter.dart';
import 'legado_book_service.dart';
import 'legado_source_store.dart';

/// The source TOC includes volume headings. The reader, history and downloads
/// all count readable chapters only. Keep the original objects for JS rules
/// that inspect the index or next URL, and hash each URL only once.
class LegadoReaderCatalogue {
  LegadoReaderCatalogue(List<LegadoChapterItem> toc)
    : _toc = List.unmodifiable(toc) {
    final readable = <Chapter>[];
    var volume = '';
    for (var i = 0; i < toc.length; i++) {
      final entry = toc[i];
      if (entry.isVolume) {
        volume = entry.title;
        continue;
      }
      final id = entry.chapterId;
      _indices[id] = i;
      readable.add(Chapter(itemId: id, title: entry.title, volumeName: volume));
    }
    chapters = List.unmodifiable(readable);
  }

  final List<LegadoChapterItem> _toc;
  final _indices = <String, int>{};
  late final List<Chapter> chapters;

  int tocIndex(Chapter chapter) => _indices[chapter.itemId]!;

  /// For a volume header, select the first chapter that follows it.
  int readerIndex(int tocIndex) {
    final index = chapters.indexWhere((c) => _indices[c.itemId]! >= tocIndex);
    return index < 0 ? chapters.length - 1 : index;
  }

  LegadoChapterItem? chapterFor(String id) {
    final index = _indices[id];
    return index == null ? null : _toc[index];
  }

  CachedBook cachedBook(LegadoBookItem book) => CachedBook(
    id: book.scopedBookId,
    title: book.name,
    cover: book.coverUrl,
    chapters: chapters,
  );

  /// Save the chapter used to validate a switch. A later cache clear wins,
  /// and an unsuccessful write leaves the original edition on the shelf.
  static Future<bool> cacheVerifiedChapter(
    LegadoBookItem book,
    List<LegadoChapterItem> chapters,
    int rawIndex,
    String text,
    ChapterCacheWriteToken token,
  ) async {
    final chapter = chapters[rawIndex];
    final content = ChapterContent.fromPlainText(
      text,
      illustrationsChecked: true,
    );
    if (chapter.isVolume ||
        content.withoutLeadingTitle(chapter.title).isEmpty) {
      throw const EmptyChapterException();
    }
    final cache = ChapterCacheStore.instance;
    final saved = LegadoReaderCatalogue(chapters).cachedBook(book);
    try {
      if (!await cache.saveBookIfCurrent(saved, token: token)) return false;
      return await cache.writeIfCurrent(
        token: token,
        bookId: saved.id,
        chapterId: chapter.chapterId,
        title: chapter.title,
        text: content.toCacheText(),
      );
    } catch (_) {
      return false;
    }
  }

  // A reader or background task can outlive its source's enabled state.
  static bool isEnabled(LegadoBookSource source) =>
      source.enabled &&
      LegadoSourceStore.instance.findByUrl(source.sourceId)?.enabled == true;

  static void requireEnabled(LegadoBookSource source) {
    if (!isEnabled(source)) {
      throw StateError('原书源已禁用或删除，请启用或重新导入后再联网读取');
    }
  }

  Future<String> load(
    LegadoBookSource source,
    LegadoBookItem book,
    Chapter chapter,
    LegadoBookService service,
  ) async {
    final target = chapterFor(chapter.itemId);
    if (target == null) throw StateError('未找到章节链接：${chapter.title}');
    requireEnabled(source);
    final loaded = await service.content(source, book, target);
    if (loaded.rawText.trim().isEmpty) throw const EmptyChapterException();
    return loaded.rawText;
  }
}
