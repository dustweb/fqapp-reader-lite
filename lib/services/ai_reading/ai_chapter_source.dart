import '../chapter_cache_store.dart';
import '../chapter_text_formatter.dart';
import '../imported_book_store.dart';
import '../reader_style_store.dart';
import 'ai_chapter_snapshot.dart';
import 'ai_models.dart';

/// 读取 AI 反馈/试验/校对需要的章节目录与正文来源。
///
/// 本地导入书的目录在私有清单、正文在私有章节文件里，不写入
/// [ChapterCacheStore]；在线书继续使用离线缓存。两侧都沿用阅读器的优先级：
/// 手动段落编辑 > 章节缓存/本地文件（本服务不发起网络请求）。
class AiChapterSource {
  AiChapterSource({
    ChapterCache? cache,
    ImportedBookStore? importedBooks,
    ReaderStyleStore? styles,
  }) : _cache = cache ?? ChapterCacheStore.instance,
       _importedBooks = importedBooks ?? ImportedBookStore.instance,
       _styles = styles ?? ReaderStyleStore.instance;

  static final AiChapterSource instance = AiChapterSource();

  final ChapterCache _cache;
  final ImportedBookStore _importedBooks;
  final ReaderStyleStore _styles;

  /// 目录：本地书读私有清单，在线书保持 savedCatalogue → cachedBook。
  Future<CachedBook?> catalogForBook(String bookId) async {
    if (ImportedBookStore.isLocalBookId(bookId)) {
      try {
        final book = await _importedBooks.book(bookId);
        if (book == null) return null;
        return CachedBook(
          id: book.id,
          title: book.title,
          cover: book.coverPath ?? '',
          chapters: book.chapters,
        );
      } catch (_) {
        return null;
      }
    }
    try {
      return await _cache.savedCatalogue(bookId) ??
          await _cache.cachedBook(bookId);
    } catch (_) {
      return null;
    }
  }

  /// 正文：手动段落编辑优先；本地书读私有章节文件，在线书读离线缓存。
  Future<String?> chapterTextForBook(String bookId, String chapterId) async {
    final edited = await _manualEdit(bookId, chapterId);
    if (edited != null) return edited;
    if (ImportedBookStore.isLocalBookId(bookId)) {
      try {
        final text = await _importedBooks.chapterText(bookId, chapterId);
        return text.trim().isEmpty ? null : text;
      } catch (_) {
        return null;
      }
    }
    try {
      final text = await _cache.read(bookId: bookId, chapterId: chapterId);
      return text == null || text.trim().isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _manualEdit(String bookId, String chapterId) async {
    try {
      await _styles.load();
      final text = _styles.chapterContentEdit(bookId, chapterId);
      return text == null || text.trim().isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// 与阅读器一致的正文解析：结构化缓存走 fromCacheText，其余走纯文本路径。
  static ChapterContent contentFromText(String text) =>
      ChapterContent.isStructuredCache(text)
      ? ChapterContent.fromCacheText(text)
      : ChapterContent.fromPlainText(text, illustrationsChecked: true);

  Future<ChapterContent?> chapterContentForBook(
    String bookId,
    String chapterId,
  ) async {
    final text = await chapterTextForBook(bookId, chapterId);
    if (text == null) return null;
    try {
      return contentFromText(text);
    } catch (_) {
      return null;
    }
  }

  /// 构造与阅读器一致的章节快照；标题为空、正文缺失或无效时返回 null。
  Future<AiChapterSnapshot?> snapshotForChapter({
    required String bookId,
    required String chapterId,
    required String chapterTitle,
  }) async {
    final title = chapterTitle.trim();
    if (title.isEmpty) return null;
    final content = await chapterContentForBook(bookId, chapterId);
    if (content == null) return null;
    try {
      return AiChapterSnapshotBuilder.fromContent(content, title);
    } catch (_) {
      return null;
    }
  }
}
