part of 'imported_book_store.dart';

Future<String> _readBody(Directory directory, ImportedBook book, int index) =>
    File(
      [directory.path, book._chapterFiles[index]].join(Platform.pathSeparator),
    ).readAsString();

/// A paragraph edit is persisted as an entire chapter. Reapply only the edits
/// that can be proven to refer to the same paragraphs in the updated source.
({String? edit, bool conflict}) _mergeEdit(
  String old,
  String edit,
  String revised,
) {
  if (old == revised) return (edit: edit, conflict: false);
  final original = ChapterContent.fromCacheText(old).blocks;
  final local = ChapterContent.fromCacheText(edit).blocks;
  final source = ChapterContent.fromCacheText(revised);
  if (original.length != local.length) return (edit: null, conflict: true);

  final merged = source.blocks.toList();
  var changed = false;
  var conflict = false;
  final index = _paragraphIndex(source.blocks);
  final before = _paragraphIndex(original);
  // Unchanged, unique paragraphs bound each edit on both sides. Matching
  // by text alone can apply a correction to a different occurrence that
  // appeared on the far side of an unchanged paragraph.
  int? anchor(int i) {
    final block = original[i];
    if (block is! ChapterParagraph ||
        block.readerText != local[i].readerText ||
        before[block.text] != i) {
      return null;
    }
    return index[block.text];
  }

  final upper = List.filled(original.length + 1, merged.length);
  for (var i = original.length - 1; i >= 0; i--) {
    upper[i] = min(upper[i + 1], anchor(i) ?? merged.length);
  }
  var lower = -1;
  for (var i = 0; i < original.length; i++) {
    final base = original[i];
    final patch = local[i];
    if (base.readerText == patch.readerText) {
      lower = max(lower, anchor(i) ?? -1);
      continue;
    }
    if (base is! ChapterParagraph || patch is! ChapterParagraph) {
      conflict = true;
      continue;
    }
    bool within(int? position) =>
        position != null && lower < position && position < upper[i];
    final target = index[base.text];
    if (before[base.text] != i) {
      conflict = true;
      continue;
    }
    if (!index.containsKey(base.text)) {
      if (before.containsKey(patch.text) || !within(index[patch.text])) {
        conflict = true;
      }
      continue;
    }
    if (target == null ||
        !within(target) ||
        (!before.containsKey(patch.text) && index.containsKey(patch.text))) {
      conflict = true;
      continue;
    }
    final p = source.blocks[target] as ChapterParagraph;
    merged[target] = ChapterParagraph(
      patch.text,
      paraIndex: p.paraIndex,
      isImageCaption: p.isImageCaption,
    );
    changed = true;
  }
  final snapshot = changed
      ? ChapterContent(
          blocks: merged,
          illustrationsChecked: source.illustrationsChecked,
          paragraphIdsChecked: source.paragraphIdsChecked,
          timelineChecked: source.timelineChecked,
          blockTypesChecked: source.blockTypesChecked,
        ).toCacheText()
      : null;
  return (edit: snapshot, conflict: conflict);
}

Map<String, int?> _paragraphIndex(List<ChapterBlock> blocks) {
  final index = <String, int?>{};
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    if (block is ChapterParagraph) {
      index.update(block.text, (_) => null, ifAbsent: () => i);
    }
  }
  return index;
}

Map<String, dynamic> _chapterEdits(String id) {
  final raw = ReaderStyleStore.instance.book(id).values['chapterContentEdits'];
  return raw is Map ? Map<String, dynamic>.from(raw) : {};
}

File _journal(Directory dir) =>
    File([dir.path, 'migration.json'].join(Platform.pathSeparator));

class _BookMigration {
  _BookMigration(this.previous, this.next);

  final ImportedBook previous;
  final ImportedBook next;
  late final positions = {
    for (var i = 0; i < next.chapters.length; i++) next.chapters[i].itemId: i,
  };
  final styles = ReaderStyleStore.instance;
  final bookmarks = ReaderBookmarkStore.instance;
  final underlines = ReaderUnderlineStore.instance;
  final bookmarkMoves = ReaderMarkMoves();
  final underlineMoves = ReaderMarkMoves();
  late final Map<String, dynamic> oldEdits;
  late final Map<String, dynamic> newEdits;

  Map<String, dynamic>? _oldHistory;
  Map<String, dynamic>? _newHistory;

  static Future<_BookMigration> prepare(
    _Refresh refresh,
    ImportedBook next,
    Directory staging,
  ) async {
    final previous = refresh.previous;
    final plan = _BookMigration(previous, next);
    await plan.styles.load();
    plan.oldEdits = _chapterEdits(next.id);
    plan.newEdits = {...plan.oldEdits};
    if (plan.oldEdits.isEmpty) return plan;
    var conflicts = 0;
    for (var i = 0; i < previous.chapters.length; i++) {
      final id = previous.chapters[i].itemId;
      final edit = plan.oldEdits[id];
      if (edit is! String) continue;
      plan.newEdits.remove(id);
      final target = plan.positions[id];
      if (target == null) {
        conflicts++;
        continue;
      }
      final merged = _mergeEdit(
        await _readBody(Directory(previous.directory), previous, i),
        edit,
        await _readBody(staging, next, target),
      );
      if (merged.conflict) conflicts++;
      if (merged.edit != null) plan.newEdits[id] = merged.edit;
    }
    if (conflicts > 0 &&
        await refresh.confirmEditConflicts?.call(conflicts) != true) {
      throw _UpdateCancelled();
    }
    return plan;
  }

  // Publish the pending writes with the new directory. Before the swap there
  // is nothing to undo. After it, a restart can finish even without the source.
  Future<void> stage(Directory staging) async {
    final id = next.id;
    final history = ReaderHistory(LibraryStore.instance);
    final saved = LibraryStore.instance.isInitialized && next.format != 'pdf'
        ? await history.bookResume(id, previous.chapters)
        : null;
    final marks = ReaderBookmarkStore.hiveReady
        ? await bookmarks.loadBook(id)
        : const <ReaderBookmark>[];
    final lines = ReaderUnderlineStore.hiveReady
        ? await underlines.loadBook(id)
        : const <ReaderUnderline>[];
    final ranges = ReaderUnderlineStore.hiveReady
        ? await underlines.loadBookRanges(id)
        : const <ReaderRangeUnderline>[];
    final interested = {
      for (final mark in marks) mark.chapterId,
      for (final line in lines) line.chapterId,
      for (final range in ranges) range.chapterId,
      if (saved != null) previous.chapters[saved.index].itemId,
    };
    Map<String, dynamic>? resume;
    final removeTitle = styles.book(id).flag('removeSameTitle', true);
    for (
      var i = 0;
      i < previous.chapters.length && interested.isNotEmpty;
      i++
    ) {
      final chapter = previous.chapters[i];
      final key = chapter.itemId;
      if (!interested.remove(key)) continue;
      final target = positions[key];
      // Old marks stay attached to the missing ID.
      if (target == null) continue;
      final oldText =
          oldEdits[key] as String? ??
          await _readBody(Directory(previous.directory), previous, i);
      final newText =
          newEdits[key] as String? ?? await _readBody(staging, next, target);
      final old = _ReadingText(chapter.title, oldText, removeTitle);
      final revised = _ReadingText(
        next.chapters[target].title,
        newText,
        removeTitle,
      );
      final change = _ChapterChange(old, revised);
      if (old.text != revised.text) {
        for (final mark in marks.where((m) => m.chapterId == key)) {
          change.bookmark(mark, bookmarkMoves);
        }
        for (final line in lines.where((m) => m.chapterId == key)) {
          change.paragraph(line, underlineMoves);
        }
        for (final range in ranges.where((m) => m.chapterId == key)) {
          change.range(range, underlineMoves);
        }
      }
      if (saved != null && saved.index == i) {
        final record = saved.history;
        final offset = record['textOffset'];
        final mapped = offset is int ? change.offset(offset) ?? 0 : 0;
        final order = ReaderChapterOrder.instance;
        await order.load();
        final index = order.isReversed(id)
            ? next.chapters.length - 1 - target
            : target;
        resume = {
          ...record,
          'chapterId': key,
          'episode': index,
          'chapterCount': next.chapters.length,
          if (record.containsKey('chapterTitle')) 'chapterTitle': revised.title,
          if (offset is int) ...{
            'textOffset': mapped,
            'sourceTextLength': revised.text.length,
            'positionVersion': 2,
          },
          'progress':
              (index + mapped / max(1, revised.text.length)) /
              next.chapters.length,
        };
      }
    }
    if (resume != null && !mapEquals(saved?.history, resume)) {
      _oldHistory = saved!.history;
      _newHistory = resume;
    }
    await writeJournal(
      staging,
      bookmarkMoves,
      underlineMoves,
      extra: {
        if (!mapEquals(oldEdits, newEdits)) ...{
          'oldEdits': oldEdits,
          'newEdits': newEdits,
        },
        if (_newHistory != null) ...{
          'oldHistory': _oldHistory,
          'newHistory': _newHistory,
        },
      },
    );
  }

  static Future<void> writeJournal(
    Directory staging,
    ReaderMarkMoves bookmarkMoves,
    ReaderMarkMoves underlineMoves, {
    Map<String, dynamic> extra = const {},
  }) async {
    final changes = {
      if (!bookmarkMoves.isEmpty) 'bookmarks': bookmarkMoves.toJournal(),
      if (!underlineMoves.isEmpty) 'underlines': underlineMoves.toJournal(),
      ...extra,
    };
    if (changes.isNotEmpty) {
      await _journal(staging).writeAsString(jsonEncode(changes), flush: true);
    }
  }

  // Both resplitting and refreshing can keep a chapter ID while changing its
  // body. Commit whole-chapter overrides before progress, inside the same
  // rollback boundary as the directory and both mark stores.
  static Future<void> commitEdits(
    String id,
    Map<String, dynamic> before,
    Map<String, dynamic> after,
    Future<void> Function() saveProgress,
  ) async {
    if (!mapEquals(before, _chapterEdits(id))) {
      throw StateError('本机正文已变更，请重试');
    }
    if (mapEquals(before, after)) return saveProgress();
    final styles = ReaderStyleStore.instance;
    try {
      await styles.updateBook(id, {'chapterContentEdits': after});
      await saveProgress();
    } catch (_) {
      if (mapEquals(after, _chapterEdits(id))) {
        await styles.updateBook(id, {'chapterContentEdits': before});
      }
      rethrow;
    }
  }

  Future<void> apply() async {
    final id = next.id;
    if (!mapEquals(oldEdits, _chapterEdits(id))) {
      throw StateError('本机正文已变更，请重试');
    }
    var movedMarks = false;
    var movedLines = false;
    try {
      if (!bookmarkMoves.isEmpty) {
        await bookmarks.moveMarks(bookmarkMoves);
        movedMarks = true;
      }
      if (!underlineMoves.isEmpty) {
        await underlines.moveMarks(underlineMoves);
        movedLines = true;
      }
      await commitEdits(id, oldEdits, newEdits, () async {
        if (_newHistory != null) {
          await LibraryStore.instance.migrateBookHistory(
            id,
            _oldHistory!,
            _newHistory!,
          );
        }
      });
    } catch (_) {
      await Future.wait([
        if (movedMarks) bookmarks.moveMarks(bookmarkMoves, undo: true),
        if (movedLines) underlines.moveMarks(underlineMoves, undo: true),
      ]);
      rethrow;
    }
  }

  static Future<void> resume(String id, File journal) async {
    final data =
        jsonDecode(await journal.readAsString()) as Map<String, dynamic>;
    final library = LibraryStore.instance;
    if ((data.containsKey('bookmarks') && !ReaderBookmarkStore.hiveReady) ||
        (data.containsKey('underlines') && !ReaderUnderlineStore.hiveReady) ||
        (data.containsKey('oldHistory') && !library.isInitialized)) {
      throw StateError('等待阅读记录初始化');
    }
    if (data['bookmarks'] case final Map<String, dynamic> moves) {
      await ReaderBookmarkStore.instance.moveMarks(
        ReaderMarkMoves.fromJournal(moves),
      );
    }
    if (data['underlines'] case final Map<String, dynamic> moves) {
      await ReaderUnderlineStore.instance.moveMarks(
        ReaderMarkMoves.fromJournal(moves),
      );
    }
    if (data['oldEdits'] case final Map<String, dynamic> edits) {
      final styles = ReaderStyleStore.instance;
      await styles.load();
      if (mapEquals(_chapterEdits(id), edits)) {
        await styles.updateBook(id, {'chapterContentEdits': data['newEdits']});
      }
    }
    if (data['oldHistory'] case final Map<String, dynamic> history) {
      final current = await ReaderHistory(library).load(id);
      if (mapEquals(current, history)) {
        await library.migrateBookHistory(id, history, data['newHistory']);
      }
    }
    await journal.delete();
  }
}

class _ReadingText {
  _ReadingText(this.title, String raw, bool removeTitle) {
    final content = ChapterContent.fromCacheText(raw);
    blocks =
        (removeTitle ? content.withoutLeadingTitle(title) : content).blocks;
    text = [
      if (title.isNotEmpty) title,
      for (final block in blocks) block.readerText,
    ].join('\n');
  }

  final String title;
  late final List<ChapterBlock> blocks;
  late final String text;
  late final paragraphs = _paragraphIndex(blocks);
}

class _ChapterChange {
  _ChapterChange(this.old, this.revised);

  final _ReadingText old;
  final _ReadingText revised;
  late final _renamed =
      old.title != revised.title &&
      old.text.substring(old.title.length) ==
          revised.text.substring(revised.title.length);

  // Source offsets include the heading and block separators. A bookmark's
  // displayed excerpt can be shortened or formatted and is not an anchor.
  int? offset(int start, [int? end]) {
    final stop = end ?? start;
    if (start < 0 || stop < start || stop > old.text.length) return null;
    if (old.text == revised.text) return start;
    if (start == 0 && end == null) return 0;
    if (_renamed) {
      if (start >= old.title.length) {
        return start - old.title.length + revised.title.length;
      }
      if (end == null) return min(start, revised.title.length);
    }
    int? locate(int left, int right) {
      final part = old.text.substring(left, right);
      if (part.isEmpty) return null;
      final found = revised.text.indexOf(part);
      if (found < 0 ||
          revised.text.indexOf(part, found + 1) >= 0 ||
          old.text.indexOf(part) != left ||
          old.text.indexOf(part, left + 1) >= 0) {
        return null;
      }
      return found + start - left;
    }

    if (end != null) {
      final exact = locate(start, stop);
      if (exact != null) return exact;
    } else {
      // An insertion before this paragraph plus a correction after it can
      // leave only the preceding context intact. Prefer the actual paragraph.
      final left = old.text.lastIndexOf('\n', start - 1) + 1;
      final next = old.text.indexOf('\n', start);
      final right = next < 0 ? old.text.length : next;
      final mapped = locate(left, right);
      if (mapped != null) {
        final from = mapped - start + left;
        final to = from + right - left;
        if ((from == 0 || revised.text[from - 1] == '\n') &&
            (to == revised.text.length || revised.text[to] == '\n')) {
          return mapped;
        }
      }
    }
    for (final width in [64, 24, 8, 4]) {
      final left = max(0, start - width);
      final right = min(old.text.length, stop + width);
      final found = locate(left, right);
      if (found != null) return found;
      final following = locate(start, right);
      if (following != null) return following;
      final preceding = locate(left, stop);
      if (preceding != null) return preceding;
    }
    return null;
  }

  // Keep notes on an unresolvable mark without showing it on unrelated text.
  String _unresolved(String key) =>
      '$key:unresolved:${DateTime.now().microsecondsSinceEpoch}';

  void bookmark(ReaderBookmark mark, ReaderMarkMoves moves) {
    final mapped = offset(mark.sourceOffset);
    final moved = ReaderBookmark.fromMap({
      ...mark.toMap(),
      if (mark.title == old.title) 'title': revised.title,
      'sourceOffset': ?mapped,
      if (mapped == null) 'chapterId': _unresolved(mark.chapterId),
    })!;
    moves.add(mark.key, mark.toMap(), moved.key, moved.toMap());
  }

  void paragraph(ReaderUnderline line, ReaderMarkMoves moves) {
    if (_renamed) return;
    // Removing one of two identical paragraphs does not tell us which
    // instance survived. Keep its note detached if either side is ambiguous.
    final target = old.paragraphs[line.text] == null
        ? null
        : revised.paragraphs[line.text];
    final block = target == null
        ? null
        : revised.blocks[target] as ChapterParagraph;
    final moved = ReaderUnderline.fromMap({
      ...line.toMap(),
      if (block != null) ...{
        'blockIndex': target,
        'paraIndex': block.paraIndex,
      } else
        'chapterId': _unresolved(line.chapterId),
    })!;
    moves.add(line.key, line.toMap(), moved.key, moved.toMap());
  }

  void range(ReaderRangeUnderline range, ReaderMarkMoves moves) {
    final mapped = offset(range.start, range.end);
    final moved = ReaderRangeUnderline.fromMap({
      ...range.toMap(),
      if (mapped != null) ...{
        'start': mapped,
        'end': mapped + range.end - range.start,
      } else
        'chapterId': _unresolved(range.chapterId),
    })!;
    moves.add(range.key, range.toMap(), moved.key, moved.toMap());
  }
}
