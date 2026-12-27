import 'dart:io';

import '../models/txt_toc_rule.dart';
import 'ai_reading/ai_book_proofread.dart';
import 'ai_reading/ai_controller.dart';
import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';
import 'library_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_history.dart';
import 'reader_style_store.dart';
import 'reader_underline_store.dart';
import 'shelf_store.dart';
import 'txt_text_pipeline.dart';
import 'txt_toc_rule_store.dart';
import 'txt_toc_splitter.dart';

class TxtResplitResult {
  const TxtResplitResult({
    required this.book,
    required this.newChapterIndex,
    required this.newTextOffset,
    required this.migratedBookmarks,
    required this.migratedUnderlines,
  });

  final ImportedBook book;
  final int newChapterIndex;
  final int newTextOffset;
  final int migratedBookmarks;
  final int migratedUnderlines;
}

/// Re-splits an imported TXT book using a chosen or custom TOC rule while
/// preserving its `bookId`, shelf membership, reading position, bookmarks, and
/// underlines, and clearing stale chapter-content edits that would mismatch.
class LocalTxtResplitter {
  const LocalTxtResplitter._();

  static Future<TxtResplitResult> resplit({
    required String bookId,
    TxtTocRule? rule,
    String? customPattern,
    int? currentChapterIndex,
    int? currentTextOffset,
    ImportedBookStore? bookStore,
    ReaderStore? readerStore,
    ReaderBookmarkStore? bookmarkStore,
    ReaderUnderlineStore? underlineStore,
    ShelfStore? shelfStore,
  }) async {
    final store = bookStore ?? ImportedBookStore.instance;
    final existing = await store.book(bookId);
    if (existing == null || existing.format != 'txt') {
      throw const FormatException('仅支持对本地 TXT 书籍重切目录');
    }

    // Read old chapter texts before mutating files so offsets can be mapped.
    final oldChapters = <SplitTxtChapter>[];
    for (var i = 0; i < existing.chapterFiles.length; i++) {
      final fileName = existing.chapterFiles[i];
      final f = File('${existing.directory}${Platform.pathSeparator}$fileName');
      oldChapters.add(
        SplitTxtChapter(
          title: existing.chapters[i].title,
          text: await f.readAsString(),
        ),
      );
    }

    final normalizedSource = normalizeTxtSource(
      await store.readTxtSource(bookId),
    );
    await TxtTocRuleStore.instance.load();
    final split = await TxtTocSplitter.splitInIsolate(
      normalizedSource,
      explicitRule: rule,
      customPattern: customPattern,
      enabledRules: TxtTocRuleStore.instance.enabledRules,
    );

    final styles = ReaderStyleStore.instance;
    await styles.load();
    final config = styles.book(bookId);
    final dropTitle = config.flag('removeSameTitle', true);
    final old = _TxtChapter.locate(normalizedSource, oldChapters, dropTitle);
    final next = _TxtChapter.locate(
      normalizedSource,
      split.chapters,
      dropTitle,
    );
    final byId = {
      for (var i = 0; i < old.length; i++) existing.chapters[i].itemId: old[i],
    };
    // The source may have gained or lost chapters since the first import.
    // Only a surviving cut can keep its old ID, regardless of its ordinal.
    final oldStarts = {for (var i = 0; i < old.length; i++) old[i].start: i};
    final retained = {
      for (var i = 0; i < next.length; i++) i: ?oldStarts[next[i].start],
    };
    ({int index, int offset}) locate(int raw) {
      var low = 0;
      var high = next.length - 1;
      while (low < high) {
        final mid = (low + high) ~/ 2;
        if (raw < next[mid].start + next[mid].text.length) {
          high = mid;
        } else {
          low = mid + 1;
        }
      }
      return (index: low, offset: next[low].fromRaw(raw));
    }

    final history = ReaderHistory(readerStore ?? LibraryStore.instance);
    final saved = await history.load(bookId);
    final savedIndex = existing.chapters.indexWhere(
      (c) => c.itemId == saved?['chapterId'],
    );
    final episode = saved?['episode'];
    final savedOffset = saved?['textOffset'];
    final index =
        currentChapterIndex ??
        (savedIndex >= 0
            ? savedIndex
            : episode is num
            ? episode.toInt()
            : 0);
    final offset =
        currentTextOffset ??
        (currentChapterIndex == null && savedOffset is num
            ? savedOffset.toInt()
            : 0);
    final mappedPos = locate(
      old[index.clamp(0, old.length - 1)].toRaw(offset < 0 ? 0 : offset),
    );
    final bookmarks = bookmarkStore ?? ReaderBookmarkStore.instance;
    final underlines = underlineStore ?? ReaderUnderlineStore.instance;
    var migratedBookmarks = 0;
    var migratedUnderlines = 0;
    final updatedBook = await store.replaceTxtChapters(
      bookId: bookId,
      normalizedSource: normalizedSource,
      split: split,
      previous: existing,
      retainedChapters: retained,
      migrate: (updated, install) {
        String id(int index) => updated.chapters[index].itemId;
        ReaderBookmark moveBookmark(ReaderBookmark mark) {
          // A source update may have removed an annotated chapter. Keep
          // orphaned records available without binding them to another cut.
          final original = byId[mark.chapterId];
          if (original == null) return mark;
          final pos = locate(original.toRaw(mark.sourceOffset));
          migratedBookmarks++;
          return ReaderBookmark(
            bookId: bookId,
            chapterId: id(pos.index),
            title: mark.title == original.title
                ? updated.chapters[pos.index].title
                : mark.title,
            text: mark.text,
            note: mark.note,
            sourceOffset: pos.offset,
            createdAt: mark.createdAt,
          );
        }

        ReaderUnderline moveParagraph(ReaderUnderline mark) {
          final original = byId[mark.chapterId];
          if (original == null) return mark;
          final blocks = original.blocks;
          final ordinal = mark.blockIndex + 1;
          if (mark.paraIndex != null ||
              ordinal <= 0 ||
              ordinal >= blocks.length ||
              blocks[ordinal].text != mark.text) {
            throw _unmapped;
          }
          final raw = blocks[ordinal].raw;
          final pos = locate(raw);
          final target = next[pos.index].blocks.indexWhere(
            (b) => b.raw == raw && b.text == mark.text,
          );
          if (target <= 0) throw _unmapped;
          migratedUnderlines++;
          return ReaderUnderline(
            bookId: bookId,
            chapterId: id(pos.index),
            blockIndex: target - 1,
            text: mark.text,
            note: mark.note,
            color: mark.color,
            createdAt: mark.createdAt,
          );
        }

        ReaderRangeUnderline moveRange(ReaderRangeUnderline mark) {
          final original = byId[mark.chapterId];
          if (original == null) return mark;
          final (first, last) = original.range(mark);
          final start = locate(first);
          final end = locate(last);
          final target = next[start.index];
          if (start.index != end.index ||
              target.toRaw(start.offset) != first ||
              target.toRaw(end.offset) != last ||
              !target.matches(start.offset, end.offset + 1, mark.text)) {
            throw _unmapped;
          }
          migratedUnderlines++;
          return ReaderRangeUnderline(
            bookId: bookId,
            chapterId: id(start.index),
            start: start.offset,
            end: end.offset + 1,
            text: mark.text,
            note: mark.note,
            color: mark.color,
            createdAt: mark.createdAt,
          );
        }

        final chapter = updated.chapters[mappedPos.index];
        final length = next[mappedPos.index].source.length;
        final fraction = length == 0 ? 0.0 : mappedPos.offset / length;
        // Both storage queues stay locked until the last write succeeds.
        return bookmarks.remapBook(
          bookId,
          moveBookmark,
          (bookmarkPlan) => underlines.remapBook(
            bookId,
            paragraph: moveParagraph,
            selection: moveRange,
            commit: (underlinePlan) => install(
              bookmarkPlan,
              underlinePlan,
              history: history,
              previousPosition: saved,
              position: {
                ...?saved,
                'id': bookId,
                'kind': 'book',
                'title': updated.title,
                'chapterId': chapter.itemId,
                'chapterTitle': chapter.title,
                'episode': mappedPos.index,
                'chapterCount': updated.chapters.length,
                'textOffset': mappedPos.offset,
                'sourceTextLength': length,
                'positionVersion': 2,
                'progress':
                    (mappedPos.index + fraction) / updated.chapters.length,
                'time': DateTime.now().millisecondsSinceEpoch,
              },
            ),
          ),
        );
      },
    );

    // 重切可能保留原章节 ID，旧 AI 校对状态和共享结果必须一起失效，
    // 否则全本校对恢复旧的“已校过（缓存）/失败”后会跳过新正文。
    // Fence old status writes before signalling the old runner to stop.
    final clearStatuses = AiReadingController.instance.clearBookChapterStatuses(
      bookId,
      notify: false,
    );
    try {
      AiBookProofread.resetForBook(bookId);
    } catch (_) {}
    try {
      await clearStatuses;
    } catch (_) {}

    // Update shelf chapter count without touching addedAt.
    try {
      final shelf = shelfStore ?? ShelfStore.instance;
      if (shelf.contains('book', bookId)) {
        await shelf.add(updatedBook.toMediaItem());
      }
    } catch (_) {}

    return TxtResplitResult(
      book: updatedBook,
      newChapterIndex: mappedPos.index,
      newTextOffset: mappedPos.offset,
      migratedBookmarks: migratedBookmarks,
      migratedUnderlines: migratedUnderlines,
    );
  }
}

/// Offsets saved by the reader include the layout title and one separator
/// between non-empty blocks. File offsets include indentation and blank lines.
/// Match whole chapters in order, then build the layout map only for chapters
/// containing progress or marks. No search for a snippet in the new chapter.
class _TxtChapter {
  _TxtChapter(this.start, this.text, this.title, this.removeSameTitle);

  final int start;
  final String text;
  final String title;
  final bool removeSameTitle;
  late final blocks = _blocks();
  late final String source = blocks.map((b) => b.text).join('\n');

  static List<_TxtChapter> locate(
    String fullText,
    List<SplitTxtChapter> chapters,
    bool removeSameTitle,
  ) {
    final result = <_TxtChapter>[];
    var cursor = 0;
    for (final chapter in chapters) {
      final text = chapter.text.trim();
      final start = fullText.indexOf(text, cursor);
      if (text.isEmpty || start < 0) {
        throw const FormatException('无法核对原章节，已停止重切');
      }
      result.add(_TxtChapter(start, text, chapter.title, removeSameTitle));
      cursor = start + text.length;
    }
    return result;
  }

  List<({String text, int offset, int raw})> _blocks() {
    final paragraphs = splitChapterParagraphs(text);
    // Preserve the numbering and offsets used by existing marks.
    final heading =
        removeSameTitle &&
        paragraphs.isNotEmpty &&
        chapterTitlesMatchExactly(paragraphs.first, title);
    final body = heading ? paragraphs.skip(1) : paragraphs;
    final normalized = sanitizeTxtForDisplay(text).replaceAll('\u00a0', ' ');
    final lines = <({String text, int offset, int raw})>[
      (text: title, offset: 0, raw: heading ? start : -1),
    ];
    var cursor = heading
        ? normalized.indexOf(paragraphs.first) + paragraphs.first.length
        : 0;
    var offset = title.length + 1;
    for (final line in body) {
      final at = normalized.indexOf(line, cursor);
      if (at < 0) throw _unmapped;
      lines.add((text: line, offset: offset, raw: start + at));
      cursor = at + line.length;
      offset += line.length + 1;
    }
    return lines;
  }

  int toRaw(int offset) {
    final block = blocks.lastWhere((b) => b.offset <= offset);
    if (block.raw < 0) return start;
    return block.raw + (offset - block.offset).clamp(0, block.text.length);
  }

  int fromRaw(int raw) {
    if (raw < start) return 0;
    final block = blocks.lastWhere((b) => b.raw <= raw);
    if (block.raw < 0) return 0;
    return block.offset + (raw - block.raw).clamp(0, block.text.length);
  }

  // ReaderChapterLayout.sourceTextInRange omits inter-block separators.
  bool matches(int start, int end, String snippet) =>
      start >= 0 &&
      start < end &&
      end <= source.length &&
      source
              .substring(start, end)
              .replaceAll('\n', '')
              .replaceAll('\uFFFC', '') ==
          snippet;

  (int, int) range(ReaderRangeUnderline mark) {
    if (matches(mark.start, mark.end, mark.text)) {
      return (toRaw(mark.start), toRaw(mark.end - 1));
    }
    // Older imports may have saved raw chapter offsets instead of layout ones.
    if (mark.start >= 0 &&
        mark.end <= text.length &&
        text.substring(mark.start, mark.end) == mark.text) {
      return (start + mark.start, start + mark.end - 1);
    }
    throw _unmapped;
  }
}

const _unmapped = FormatException('无法准确定位原阅读标记，已停止重切');
