import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/reader_marks_backup.dart';
import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_style_store.dart';
import 'reader_underline_store.dart';

// The layout always has a heading. A matching body paragraph may additionally
// be visible on just one device, changing both block and character coordinates.
class _ChapterBinding {
  const _ChapterBinding(this.id, {this.start = 0, this.delta = 0});

  final String id;
  final int start;
  final int delta;

  int? offset(int value, [int? end]) {
    if (delta == 0) return value;
    if (value < start) return end != null && end > start ? null : value;
    return value + delta < start ? null : value + delta;
  }

  int? block(int index) {
    final shifted = index + delta.sign;
    return shifted < 0 ? null : shifted;
  }

  static Future<_ChapterBinding?> match(
    ImportedBook book,
    int index,
    LocalChapterFingerprint ref,
    bool removeTitle,
  ) async {
    final id = book.chapters[index].itemId;
    if (ref.removeSameTitle == removeTitle) return _ChapterBinding(id);
    final file = File(
      '${book.directory}${Platform.pathSeparator}${book.chapterFiles[index]}',
    );
    try {
      final text =
          ReaderStyleStore.instance.chapterContentEdit(book.id, id) ??
          await file.readAsString();
      if (sha256.convert(utf8.encode(text)).toString() != ref.textSha256) {
        return null;
      }
      final content = ChapterContent.fromCacheText(text);
      final body = content.withoutLeadingTitle(ref.title);
      if (body.blocks.length == content.blocks.length) {
        return _ChapterBinding(id);
      }
      // Unknown layout or a heading behind images needs manual confirmation.
      if (ref.removeSameTitle == null ||
          (body.blocks.isNotEmpty &&
              identical(body.blocks.first, content.blocks.first))) {
        return null;
      }
      final width = content.blocks.first.readerText.length + 1;
      return _ChapterBinding(
        id,
        start: ref.title.length + 1,
        delta: removeTitle ? -width : width,
      );
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }
}

/// Restored marks waiting for a local book or a matching chapter revision.
@immutable
class PendingLocalBookMarks extends LocalBookMarksInfo {
  PendingLocalBookMarks({
    required super.sourceBookId,
    required super.title,
    super.author,
    super.format,
    super.chapterCount,
    super.chapterFingerprints,
    super.legacyChapterCounts,
    required Iterable<ReaderBookmark> bookmarks,
    required Iterable<ReaderUnderline> paragraphs,
    required Iterable<ReaderRangeUnderline> selections,
    required this.savedAt,
  }) : bookmarks = List.unmodifiable(bookmarks),
       paragraphs = List.unmodifiable(paragraphs),
       selections = List.unmodifiable(selections);

  final List<ReaderBookmark> bookmarks;
  final List<ReaderUnderline> paragraphs;
  final List<ReaderRangeUnderline> selections;
  final int savedAt;

  int get underlineCount => paragraphs.length + selections.length;
  int get totalMarks => bookmarks.length + underlineCount;
  bool get isEmpty => totalMarks == 0;
  Set<String> get _chapterIds => {
    for (final item in bookmarks) item.chapterId,
    for (final item in paragraphs) item.chapterId,
    for (final item in selections) item.chapterId,
  };

  String get displayTitle =>
      title.trim().isNotEmpty ? title.trim() : sourceBookId;

  Map<String, dynamic> toMap() => {
    ...toJson(),
    'bookmarks': bookmarks.map((item) => item.toMap()).toList(),
    'paragraphs': paragraphs.map((item) => item.toMap()).toList(),
    'selections': selections.map((item) => item.toMap()).toList(),
    'savedAt': savedAt,
  };

  static PendingLocalBookMarks? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final info = LocalBookMarksInfo.fromJson(raw);
    final savedAt = raw['savedAt'] ?? 0;
    if (info == null || savedAt is! int || savedAt < 0) {
      return null;
    }
    try {
      final marks = ReaderMarksBackup.fromJson({
        'bookmarks': raw['bookmarks'] ?? const <Object>[],
        'paragraphs': raw['paragraphs'] ?? const <Object>[],
        'selections': raw['selections'] ?? const <Object>[],
      });
      if (marks.isEmpty) return null;
      return PendingLocalBookMarks(
        sourceBookId: info.sourceBookId,
        title: info.title,
        author: info.author,
        format: info.format,
        chapterCount: info.chapterCount,
        chapterFingerprints: info.chapterFingerprints,
        legacyChapterCounts: info.legacyChapterCounts,
        bookmarks: marks.bookmarks,
        paragraphs: marks.paragraphs,
        selections: marks.selections,
        savedAt: savedAt,
      );
    } on FormatException {
      return null;
    }
  }

  /// True when [candidate] has the same book title (and chapter count when
  /// recorded), used to surface a recommended match in the rebind picker.
  static bool isLikelyMatch(
    PendingLocalBookMarks pending,
    ImportedBook candidate,
  ) {
    final wanted = pending.title.trim();
    if (wanted.isEmpty || candidate.title.trim() != wanted) return false;
    return pending.chapterCount == 0 ||
        candidate.chapters.length == pending.chapterCount;
  }

  /// As in the reader, a private paragraph edit takes precedence over the
  /// imported chapter. Its offsets cannot be applied to the unedited copy.
  static Future<Map<LocalChapterFingerprint, String>> _uniqueChapters(
    ImportedBook book,
    Set<(String, String)> headings,
  ) async {
    final styles = ReaderStyleStore.instance;
    await styles.load();
    final removeTitle = styles.book(book.id).flag('removeSameTitle', true);
    final matches = <LocalChapterFingerprint, String?>{};
    for (var i = 0; i < book.chapters.length; i++) {
      final chapter = book.chapters[i];
      if (!headings.contains((chapter.volumeName, chapter.title))) continue;
      final file = File(
        '${book.directory}${Platform.pathSeparator}${book.chapterFiles[i]}',
      );
      try {
        final edit = styles.chapterContentEdit(book.id, chapter.itemId);
        final digest = edit == null
            ? await sha256.bind(file.openRead()).first
            : sha256.convert(utf8.encode(edit));
        final fingerprint = (
          title: chapter.title,
          volumeName: chapter.volumeName,
          textSha256: digest.toString(),
          removeSameTitle: removeTitle,
        );
        matches[fingerprint] = matches.containsKey(fingerprint)
            ? null
            : chapter.itemId;
      } on FileSystemException {
        // A missing namesake could also be a duplicate. Leave it unbound.
        headings.remove((chapter.volumeName, chapter.title));
      }
    }
    return {
      for (final entry in matches.entries)
        if (entry.value != null &&
            headings.contains((entry.key.volumeName, entry.key.title)))
          entry.key: entry.value!,
    };
  }

  static Future<Map<String, LocalChapterFingerprint>> fingerprintsFor(
    ImportedBook book,
    Set<String> chapterIds,
  ) async {
    final unique = await _uniqueChapters(book, {
      for (final chapter in book.chapters)
        if (chapterIds.contains(chapter.itemId))
          (chapter.volumeName, chapter.title),
    });
    return {
      for (final entry in unique.entries)
        if (chapterIds.contains(entry.value)) entry.value: entry.key,
    };
  }

  Future<Map<String, _ChapterBinding>> _bindingsFor(ImportedBook target) async {
    final fingerprints = chapterFingerprints;
    final result = <String, _ChapterBinding>{};
    if (fingerprints != null) {
      final targetIds = await _uniqueChapters(target, {
        for (final ref in fingerprints.values) (ref.volumeName, ref.title),
      });
      final removeTitle = ReaderStyleStore.instance
          .book(target.id)
          .flag('removeSameTitle', true);
      LocalChapterFingerprint atTarget(LocalChapterFingerprint ref) => (
        title: ref.title,
        volumeName: ref.volumeName,
        textSha256: ref.textSha256,
        removeSameTitle: removeTitle,
      );
      // A merge may introduce two source IDs with identical content, even
      // when only one source displays the duplicate title.
      final seen = <LocalChapterFingerprint>{};
      for (final ref in fingerprints.values) {
        final key = atTarget(ref);
        if (!seen.add(key)) targetIds.remove(key);
      }
      final positions = {
        for (var i = 0; i < target.chapters.length; i++)
          target.chapters[i].itemId: i,
      };
      for (final entry in fingerprints.entries) {
        final index = positions[targetIds[atTarget(entry.value)]];
        if (index == null) continue;
        final binding = await _ChapterBinding.match(
          target,
          index,
          entry.value,
          removeTitle,
        );
        if (binding != null) result[entry.key] = binding;
      }
      if (legacyChapterCounts.isEmpty) return result;
    }
    // Pre-refresh backups only have positional IDs. Never apply them to a
    // different-length catalogue or infer a position from a revision ID.
    final matched = result.values.map((binding) => binding.id).toSet();
    final chapters = {
      for (final chapter in target.chapters)
        if (!matched.contains(chapter.itemId))
          rebindChapterId(chapter.itemId, target.id, sourceBookId): chapter,
    };
    // Legacy bookmarks include the chapter heading. A mismatching heading
    // rules out the same-numbered chapter for its underlines as well.
    for (final mark in bookmarks) {
      if (mark.title.isNotEmpty &&
          chapters[mark.chapterId]?.title != mark.title) {
        chapters.remove(mark.chapterId);
      }
    }
    for (final entry in chapters.entries) {
      final count = fingerprints == null
          ? chapterCount
          : legacyChapterCounts[entry.key];
      if (count == null ||
          (sourceBookId != target.id &&
              count > 0 &&
              count != target.chapters.length)) {
        continue;
      }
      result[entry.key] = _ChapterBinding(entry.value.itemId);
    }
    return result;
  }

  /// Rewrites `oldBookId:chapter:<n>` chapter ids produced by
  /// [ImportedBookStore] to point at [newBookId].
  static String rebindChapterId(
    String chapterId,
    String oldBookId,
    String newBookId,
  ) {
    final prefix = '$oldBookId:';
    if (chapterId.startsWith(prefix)) {
      return '$newBookId:${chapterId.substring(prefix.length)}';
    }
    return chapterId;
  }
}

/// Device-only staging box for local-book reading marks restored from a backup
/// before the matching local TXT/EPUB book is bound on this device.
class PendingLocalMarksStore {
  PendingLocalMarksStore({HiveInterface? hive}) : _hive = hive ?? Hive;

  static final PendingLocalMarksStore instance = PendingLocalMarksStore();
  static bool hiveReady = false;
  static const _boxName = 'pending_local_marks_v1';

  final HiveInterface _hive;
  final ValueNotifier<int> changes = ValueNotifier(0);
  Future<Box<dynamic>>? _opening;
  Future<void> _writes = Future<void>.value();

  Future<Box<dynamic>?> _box({bool create = false}) async {
    if (!hiveReady) {
      if (create) throw StateError('待绑定阅读标记存储尚未就绪');
      return null;
    }
    if (!create && _opening == null && !await _hive.boxExists(_boxName)) {
      return null;
    }
    try {
      final box = await (_opening ??= _hive.openBox<dynamic>(_boxName));
      if (box.isOpen) return box;
      _opening = null;
      final reopened = await (_opening = _hive.openBox<dynamic>(_boxName));
      if (!reopened.isOpen) throw StateError('待绑定阅读标记存储已关闭');
      return reopened;
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  Future<T> _serialize<T>(
    Future<T> Function(Box<dynamic>?) action, {
    bool create = false,
  }) {
    final operation = _writes.then(
      (_) async => action(await _box(create: create)),
    );
    _writes = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<List<PendingLocalBookMarks>> list() => _serialize((box) async {
    if (box == null) return const [];
    final items = <PendingLocalBookMarks>[];
    for (final raw in box.values) {
      final item = PendingLocalBookMarks.fromMap(raw);
      if (item != null) items.add(item);
    }
    items.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return List.unmodifiable(items);
  });

  Future<int> count() async => (await list()).length;

  /// Merges [groups] by `sourceBookId`, deduplicating marks by their key so
  /// re-importing the same backup is idempotent.
  Future<void> putAll(Iterable<PendingLocalBookMarks> groups) =>
      _serialize((box) async {
        final entries = <String, Map<String, dynamic>>{};
        for (final incoming in groups) {
          if (incoming.isEmpty) continue;
          final existing = PendingLocalBookMarks.fromMap(
            entries[incoming.sourceBookId] ?? box!.get(incoming.sourceBookId),
          );
          final merged = existing == null
              ? incoming
              : _mergeGroup(existing, incoming);
          entries[merged.sourceBookId] = merged.toMap();
        }
        if (entries.isEmpty) return;
        await box!.putAll(entries);
        changes.value++;
      }, create: true);

  Future<void> delete(String sourceBookId) => _serialize((box) async {
    if (box == null || !box.containsKey(sourceBookId)) return;
    await box.delete(sourceBookId);
    changes.value++;
  });

  Future<void> clear() => _serialize((box) async {
    if (box == null || box.isEmpty) return;
    await box.clear();
    changes.value++;
  });

  /// Both same-device restore and manual rebinding verify the current copy.
  static Future<({ReaderMarksBackup matched, PendingLocalBookMarks remaining})>
  resolveChapters(PendingLocalBookMarks pending, ImportedBook target) async {
    final bindings = await pending._bindingsFor(target);
    final reboundBookmarks = <ReaderBookmark>[];
    final reboundParagraphs = <ReaderUnderline>[];
    final reboundSelections = <ReaderRangeUnderline>[];
    final keptBookmarks = <ReaderBookmark>[];
    final keptParagraphs = <ReaderUnderline>[];
    final keptSelections = <ReaderRangeUnderline>[];

    for (final mark in pending.bookmarks) {
      final binding = bindings[mark.chapterId];
      final offset = binding?.offset(mark.sourceOffset);
      if (binding == null || offset == null) {
        keptBookmarks.add(mark);
        continue;
      }
      reboundBookmarks.add(
        ReaderBookmark(
          bookId: target.id,
          chapterId: binding.id,
          title: mark.title,
          text: mark.text,
          note: mark.note,
          sourceOffset: offset,
          createdAt: mark.createdAt,
        ),
      );
    }
    for (final mark in pending.paragraphs) {
      final binding = bindings[mark.chapterId];
      final block = binding?.block(mark.blockIndex);
      if (binding == null || block == null) {
        keptParagraphs.add(mark);
        continue;
      }
      reboundParagraphs.add(
        ReaderUnderline(
          bookId: target.id,
          chapterId: binding.id,
          paraIndex: mark.paraIndex,
          blockIndex: block,
          text: mark.text,
          createdAt: mark.createdAt,
          color: mark.color,
          note: mark.note,
        ),
      );
    }
    for (final mark in pending.selections) {
      final binding = bindings[mark.chapterId];
      final start = binding?.offset(mark.start, mark.end);
      if (binding == null || start == null) {
        keptSelections.add(mark);
        continue;
      }
      reboundSelections.add(
        ReaderRangeUnderline(
          bookId: target.id,
          chapterId: binding.id,
          start: start,
          end: start + mark.end - mark.start,
          text: mark.text,
          createdAt: mark.createdAt,
          color: mark.color,
          note: mark.note,
        ),
      );
    }

    final unmatched = {
      for (final mark in keptBookmarks) mark.chapterId,
      for (final mark in keptParagraphs) mark.chapterId,
      for (final mark in keptSelections) mark.chapterId,
    };
    final fingerprints = pending.chapterFingerprints;
    return (
      matched: ReaderMarksBackup(
        bookmarks: reboundBookmarks,
        paragraphs: reboundParagraphs,
        selections: reboundSelections,
      ),
      remaining: PendingLocalBookMarks(
        sourceBookId: pending.sourceBookId,
        title: pending.title,
        author: pending.author,
        format: pending.format,
        chapterCount: pending.chapterCount,
        legacyChapterCounts: {
          for (final entry in pending.legacyChapterCounts.entries)
            if (unmatched.contains(entry.key)) entry.key: entry.value,
        },
        chapterFingerprints: fingerprints == null
            ? null
            : {
                for (final entry in fingerprints.entries)
                  if (unmatched.contains(entry.key)) entry.key: entry.value,
              },
        bookmarks: keptBookmarks,
        paragraphs: keptParagraphs,
        selections: keptSelections,
        savedAt: pending.savedAt,
      ),
    );
  }

  /// Keep the whole read/merge/write in the queue so another restore cannot
  /// append marks between reading and updating this pending group.
  Future<({int bookmarks, int underlines, int skipped})> rebindToLocalBook(
    String sourceBookId,
    ImportedBook target, {
    ReaderBookmarkStore? bookmarkStore,
    ReaderUnderlineStore? underlineStore,
  }) => _serialize((box) async {
    final pending = PendingLocalBookMarks.fromMap(box?.get(sourceBookId));
    if (pending == null) {
      throw StateError('找不到该本地书的待绑定记录');
    }
    final (:matched, :remaining) = await resolveChapters(pending, target);
    if (matched.isEmpty) {
      throw StateError('目标本地书章节与待绑定标记不匹配，请确认选择了同一本书');
    }

    final reboundBookmarks = matched.bookmarks;
    final reboundParagraphs = matched.paragraphs;
    final reboundSelections = matched.selections;
    final bookmarks = bookmarkStore ?? ReaderBookmarkStore.instance;
    final underlines = underlineStore ?? ReaderUnderlineStore.instance;
    if (reboundBookmarks.isNotEmpty) {
      await bookmarks.mergeBackup(reboundBookmarks, dryRun: true);
    }
    if (reboundParagraphs.isNotEmpty || reboundSelections.isNotEmpty) {
      await underlines.mergeBackup(
        reboundParagraphs,
        reboundSelections,
        dryRun: true,
      );
    }
    final mergedBookmarks = reboundBookmarks.isEmpty
        ? 0
        : await bookmarks.mergeBackup(reboundBookmarks);
    final mergedUnderlines =
        reboundParagraphs.isEmpty && reboundSelections.isEmpty
        ? 0
        : await underlines.mergeBackup(reboundParagraphs, reboundSelections);
    if (remaining.isEmpty) {
      await box!.delete(sourceBookId);
    } else {
      await box!.put(sourceBookId, remaining.toMap());
    }
    changes.value++;
    return (
      bookmarks: mergedBookmarks,
      underlines: mergedUnderlines,
      skipped: remaining.totalMarks,
    );
  });

  static PendingLocalBookMarks _mergeGroup(
    PendingLocalBookMarks existing,
    PendingLocalBookMarks incoming,
  ) {
    final bookmarks = <String, ReaderBookmark>{
      for (final item in existing.bookmarks) item.key: item,
      for (final item in incoming.bookmarks) item.key: item,
    };
    final paragraphs = <String, ReaderUnderline>{
      for (final item in existing.paragraphs) item.key: item,
      for (final item in incoming.paragraphs) item.key: item,
    };
    final selections = <String, ReaderRangeUnderline>{
      for (final item in existing.selections) item.key: item,
      for (final item in incoming.selections) item.key: item,
    };
    final chapters = LocalBookMarksInfo.mergeChapters(
      incoming,
      existing,
      chapterIds: incoming._chapterIds,
      otherIds: existing._chapterIds,
    );
    return PendingLocalBookMarks(
      sourceBookId: existing.sourceBookId,
      title: incoming.title.trim().isNotEmpty ? incoming.title : existing.title,
      author: incoming.author.trim().isNotEmpty
          ? incoming.author
          : existing.author,
      format: incoming.format.trim().isNotEmpty
          ? incoming.format
          : existing.format,
      chapterCount: incoming.chapterCount > 0
          ? incoming.chapterCount
          : existing.chapterCount,
      chapterFingerprints: chapters.fingerprints,
      legacyChapterCounts: chapters.legacyChapterCounts,
      bookmarks: bookmarks.values,
      paragraphs: paragraphs.values,
      selections: selections.values,
      savedAt: incoming.savedAt >= existing.savedAt
          ? incoming.savedAt
          : existing.savedAt,
    );
  }
}
