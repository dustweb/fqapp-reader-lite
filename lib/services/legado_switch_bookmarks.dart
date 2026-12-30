import '../models/media_item.dart';
import 'chapter_cache_store.dart';
import 'chapter_text_formatter.dart';
import 'legado_book_service.dart';
import 'reader_bookmark_store.dart';
import 'reader_mark_moves.dart';
import 'reader_source_anchor.dart';

/// A title can occur in more than one volume. Never use the old numerical
/// position as proof of an edition match.
int? matchingLegadoChapter(
  List<LegadoChapterItem> chapters,
  String title, {
  String? previous,
  String? next,
}) {
  final key = chapterTitleKey(title);
  if (key.isEmpty) return null;
  final matches = <int>[
    for (var i = 0; i < chapters.length; i++)
      if (!chapters[i].isVolume && chapterTitleKey(chapters[i].title) == key) i,
  ];
  return _matchChapter(chapters, matches, previous, next);
}

int? _matchChapter(
  List<LegadoChapterItem> chapters,
  List<int> matches,
  String? previous,
  String? next,
) {
  if (matches.length == 1) return matches.single;
  bool neighbor(int i, int direction, String? expected) {
    if (expected == null) return false;
    for (var j = i + direction; j >= 0 && j < chapters.length; j += direction) {
      if (!chapters[j].isVolume) {
        return chapterTitlesMatch(chapters[j].title, expected);
      }
    }
    return false;
  }

  // Editions can repeat a run of headings in several volumes. Prefer both
  // neighbours over a single matching neighbour, but never break a tie by
  // list order or by the old chapter index.
  int? best;
  var score = 0;
  for (final i in matches) {
    final count =
        (neighbor(i, -1, previous) ? 1 : 0) + (neighbor(i, 1, next) ? 1 : 0);
    if (count > score) {
      score = count;
      best = i;
    } else if (count == score) {
      best = null;
    }
  }
  return best;
}

/// Only the preview and locally available text are evidence for an offset.
/// A bookmark at chapter start is independent of edition-specific text.
Future<({ReaderMarkMoves moves, int retained})> planLegadoBookmarks({
  required String from,
  required String to,
  required List<Chapter> originalChapters,
  required List<LegadoChapterItem> chapters,
  required int sampleIndex,
  required String sample,
}) async {
  final moves = ReaderMarkMoves();
  final store = ReaderBookmarkStore.instance;
  final marks = await store.loadBook(from);
  if (marks.isEmpty) return (moves: moves, retained: 0);
  final occupied = {for (final m in await store.loadBook(to)) m.key};
  final directory = originalChapters.isNotEmpty
      ? originalChapters
      : (await ChapterCacheStore.instance.savedCatalogue(from))?.chapters ??
            const <Chapter>[];
  final originalIndices = {for (final (i, c) in directory.indexed) c.itemId: i};
  final byTitle = <String, List<int>>{};
  for (final (i, c) in chapters.indexed) {
    if (c.isVolume) continue;
    (byTitle[chapterTitleKey(c.title)] ??= []).add(i);
  }
  // Process one pair at a time. Neither the number of cached books nor the
  // number of bookmarks on a page should multiply chapter decoding work.
  final groups = <(String, int), List<ReaderBookmark>>{};
  for (final mark in marks) {
    final index = originalIndices[mark.chapterId];
    final key = chapterTitleKey(mark.title);
    final candidates = byTitle[key];
    if (candidates == null ||
        key.isEmpty ||
        (index != null &&
            !chapterTitlesMatch(directory[index].title, mark.title))) {
      continue;
    }
    final match = _matchChapter(
      chapters,
      candidates,
      index != null && index > 0 ? directory[index - 1].title : null,
      index != null && index + 1 < directory.length
          ? directory[index + 1].title
          : null,
    );
    if (match != null) {
      (groups[(mark.chapterId, match)] ??= []).add(mark);
    }
  }
  var retained = marks.length;
  for (final group in groups.entries) {
    final (oldId, match) = group.key;
    final chapter = chapters[match];
    final newId = chapter.chapterId;
    ReaderSourceText? original, target;
    if (group.value.any((m) => m.sourceOffset > 0)) {
      target = match == sampleIndex
          ? ReaderSourceText(
              chapter.title,
              ChapterContent.fromPlainText(sample),
            )
          : await _cachedText(to, newId, chapter.title);
      if (target != null) {
        final index = originalIndices[oldId];
        final title = index == null
            ? group.value.first.title
            : directory[index].title;
        original = await _cachedText(from, oldId, title);
      }
    }
    for (final mark in group.value) {
      final offset = mark.sourceOffset == 0
          ? 0
          : _relocate(mark, original, target);
      if (offset == null) continue;
      final updated = ReaderBookmark(
        bookId: to,
        chapterId: newId,
        title: chapter.title,
        text: mark.text,
        sourceOffset: offset,
        createdAt: mark.createdAt,
        note: mark.note,
      );
      if (!occupied.add(updated.key)) continue;
      moves.add(mark.key, mark.toMap(), updated.key, updated.toMap());
      retained--;
    }
  }
  return (moves: moves, retained: retained);
}

Future<ReaderSourceText?> _cachedText(
  String book,
  String id,
  String title,
) async {
  final raw = await ChapterCacheStore.instance.read(
    bookId: book,
    chapterId: id,
  );
  if (raw == null) return null;
  try {
    return ReaderSourceText(title, ChapterContent.fromCacheText(raw));
  } on FormatException {
    // A corrupt optional chapter must not invalidate a verified preview.
    return null;
  }
}

int? _relocate(
  ReaderBookmark mark,
  ReaderSourceText? original,
  ReaderSourceText? target,
) {
  if (target == null) return null;
  final anchor = original?.anchorAt(mark.sourceOffset);
  if (anchor != null) {
    final context = target.locate(anchor);
    if (context != null) return context.offset;
  }
  // Display excerpts can include selections across paragraph boundaries.
  // Use them only if unique, as replacement rules can alter displayed text.
  final excerpt = mark.text.replaceAll(RegExp(r'[\r\n]'), '').trim();
  return target.locate((
    before: '',
    after: excerpt,
    removeSameTitle: true,
  ))?.offset;
}
