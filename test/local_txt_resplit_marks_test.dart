import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/local_txt_resplitter.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _FailingHistory extends MemoryReaderStore {
  _FailingHistory({this.onWrite});
  final Future<void> Function()? onWrite;

  @override
  Future<void> addHistory(Map<String, dynamic> value) async {
    await onWrite?.call();
    throw const FileSystemException('模拟写入失败');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pattern = r'^===.+===$';
  const phrase = '青石桥';
  const text = '=== 甲 ===\n序言。\n\n=== 乙 ===\n　　桥边🌙青石桥。\n\n  桥边🌙青石桥。\n末段。';
  late Directory root;
  late ImportedBookStore books;
  late ImportedBook book;
  late ReaderBookmarkStore bookmarks;
  late ReaderUnderlineStore marks;
  late MemoryReaderStore history;

  Future<ReaderChapterLayout> layout(ImportedBook item, int index) async {
    final ch = item.chapters[index];
    return ReaderChapterLayout(
      title: ch.title,
      content: ChapterContent.fromPlainText(
        await books.chapterText(item.id, ch.itemId),
      ),
      spec: ReaderLayoutSpec(
        viewport: const Size(480, 600),
        textScaler: TextScaler.noScaling,
        preferences: const ReaderPreferences(),
        fontFamily: null,
      ),
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('txt-resplit-marks-');
    ReaderStyleStore.instance.resetForTesting(
      supportDirectoryProvider: () async => root,
    );
    books = ImportedBookStore(rootDirectoryProvider: () async => root);
    Hive.init('${root.path}/hive');
    ReaderBookmarkStore.hiveReady = ReaderUnderlineStore.hiveReady = true;
    bookmarks = ReaderBookmarkStore();
    marks = ReaderUnderlineStore(maxEntries: 4);
    history = MemoryReaderStore();
    book = await books.importBytes(
      fileName: '合成试读.txt',
      bytes: Uint8List.fromList(utf8.encode(text)),
    );
    expect(book.chapters, hasLength(1));
  });

  tearDown(() async {
    ReaderStyleStore.instance.resetForTesting();
    ReaderBookmarkStore.hiveReady = ReaderUnderlineStore.hiveReady = false;
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<TxtResplitResult> split({String rule = pattern}) =>
      LocalTxtResplitter.resplit(
        bookId: book.id,
        customPattern: rule,
        bookStore: books,
        readerStore: history,
        bookmarkStore: bookmarks,
        underlineStore: marks,
      );

  Future<void> annotate() async {
    final original = await layout(book, 0);
    final id = book.chapters.single.itemId;
    final blocks = original.projectionSourceBlocks;
    for (final i in [0, 1]) {
      final block = blocks[4 + i];
      final start = block.sourceStart + block.sourceText.indexOf(phrase);
      expect(original.sourceTextInRange(start, start + phrase.length), phrase);
      await marks.addRange(
        ReaderRangeUnderline(
          bookId: book.id,
          chapterId: id,
          start: start,
          end: start + phrase.length,
          text: phrase,
          note: '笔记$i',
          color: 0xff112233 + i,
          createdAt: 100 + i,
        ),
      );
      if (i == 1) {
        await bookmarks.add(
          ReaderBookmark(
            bookId: book.id,
            chapterId: id,
            title: '正文',
            text: phrase,
            sourceOffset: start,
            createdAt: 120,
            note: '第二处',
          ),
        );
        await marks.add(
          ReaderUnderline(
            bookId: book.id,
            chapterId: id,
            blockIndex: 4,
            text: block.sourceText,
            note: '整段',
            color: 0xff556677,
            createdAt: 110,
          ),
        );
      }
    }
  }

  test('同文两处分别保留位置、颜色、笔记、时间与整段划线，合章后仍能定位', () async {
    const other = ReaderRangeUnderline(
      bookId: 'other',
      chapterId: 'other:0',
      start: 0,
      end: 1,
      text: '另',
      note: '保留',
    );
    await marks.addRange(other);
    await annotate();
    final anchor = (await bookmarks.loadBook(book.id)).single;
    history.entry = {
      'id': book.id,
      'kind': 'book',
      'chapterId': anchor.chapterId,
      'textOffset': anchor.sourceOffset,
      'positionVersion': 2,
    };
    final first = await split();
    expect(first.migratedUnderlines, 3);
    for (final index in [1, 0]) {
      final updated = index == 1
          ? first.book
          : (await split(rule: r'^不存在$')).book;
      final ch = updated.chapters[index];
      final target = await layout(updated, index);
      final blocks = target.projectionSourceBlocks;
      final ranges = await marks.loadRanges(book.id, ch.itemId);
      expect(ranges, hasLength(2));
      final base = index == 1 ? 1 : 4;
      for (final i in [0, 1]) {
        final block = blocks[base + i];
        final r = ranges[i];
        expect(r.start, block.sourceStart + block.sourceText.indexOf(phrase));
        expect(target.sourceTextInRange(r.start, r.end), phrase);
        expect(r.note, '笔记$i');
        expect(r.color, 0xff112233 + i);
        expect(r.createdAt, 100 + i);
      }
      final paragraph = (await marks.loadBook(book.id)).single;
      expect(paragraph.chapterId, ch.itemId);
      expect(paragraph.blockIndex, base);
      expect(paragraph.note, '整段');
      expect(paragraph.color, 0xff556677);
      final bookmark = (await bookmarks.loadBook(book.id)).single;
      expect(bookmark.chapterId, ch.itemId);
      expect(bookmark.sourceOffset, ranges.last.start);
      expect(bookmark.note, '第二处');
      expect(history.entry!['chapterId'], ch.itemId);
      expect(history.entry!['textOffset'], ranges.last.start);
      expect(
        (await marks.loadBookRanges('other')).single.toMap(),
        other.toMap(),
      );
    }
  });

  test('跨段选区按阅读器的原文坐标迁移，保留空行两侧的确切位置', () async {
    final original = await layout(book, 0);
    final blocks = original.projectionSourceBlocks;
    final start = blocks[4].sourceStart + 2;
    final end = blocks[5].sourceStart + 2;
    final snippet = original.sourceTextInRange(start, end);
    await marks.addRange(
      ReaderRangeUnderline(
        bookId: book.id,
        chapterId: book.chapters.single.itemId,
        start: start,
        end: end,
        text: snippet,
        note: '跨段',
      ),
    );
    final result = await split();
    final saved = (await marks.loadBookRanges(book.id)).single;
    final after = await layout(result.book, 1);
    expect(saved.start, after.projectionSourceBlocks[1].sourceStart + 2);
    expect(saved.end, after.projectionSourceBlocks[2].sourceStart + 2);
    expect(after.sourceTextInRange(saved.start, saved.end), snippet);
    expect(saved.note, '跨段');
  });

  test('选区会被新章节截断时拒绝重切，保留完整原文与笔记', () async {
    final original = await layout(book, 0);
    final blocks = original.projectionSourceBlocks;
    final start = blocks[2].sourceStart;
    final end = blocks[4].sourceStart + 2;
    final range = ReaderRangeUnderline(
      bookId: book.id,
      chapterId: book.chapters.single.itemId,
      start: start,
      end: end,
      text: original.sourceTextInRange(start, end),
      note: '不能拆掉',
    );
    await marks.addRange(range);
    await expectLater(split(), throwsFormatException);
    expect((await marks.loadBookRanges(book.id)).single.toMap(), range.toMap());
    expect((await books.book(book.id))!.chapters, hasLength(1));
    expect(history.entry, isNull);
  });

  test('划线库不可用时还原先前写入的书签，恢复存储后可以重试', () async {
    await annotate();
    final mark = (await bookmarks.loadBook(book.id)).single;
    ReaderUnderlineStore.hiveReady = false;
    await expectLater(split(), throwsStateError);
    ReaderUnderlineStore.hiveReady = true;
    expect((await bookmarks.loadBook(book.id)).single.toMap(), mark.toMap());
    expect((await books.book(book.id))!.chapters, hasLength(1));
    expect((await split()).migratedUnderlines, 3);
  });

  test('进度写入失败时回滚书签、两类划线和章节文件', () async {
    await annotate();
    var reachedCommit = false;
    history = _FailingHistory(
      onWrite: () async {
        reachedCommit = true;
        expect((await books.book(book.id))!.chapters, hasLength(2));
      },
    );
    final manifest = File('${book.directory}/book.json');
    final original = await manifest.readAsString();
    final ranges = await marks.loadBookRanges(book.id);
    final paragraph = (await marks.loadBook(book.id)).single;
    final bookmark = (await bookmarks.loadBook(book.id)).single;
    await expectLater(split(), throwsA(isA<FileSystemException>()));
    expect(reachedCommit, isTrue);
    await Hive.close();
    expect(
      Directory(
        book.directory,
      ).listSync().where((f) => f.path.endsWith('.resplit.json')),
      isEmpty,
    );
    expect(await manifest.readAsString(), original);
    expect(await books.chapterText(book.id, book.chapters.single.itemId), text);
    expect(
      (await marks.loadBookRanges(book.id)).map((m) => m.toMap()),
      unorderedEquals(ranges.map((m) => m.toMap())),
    );
    expect((await marks.loadBook(book.id)).single.toMap(), paragraph.toMap());
    expect(
      (await bookmarks.loadBook(book.id)).single.toMap(),
      bookmark.toMap(),
    );
  });

  test('合并到同一目标位置的书签不能相互覆盖', () async {
    // The generated 正文 heading and the first line share the first file byte.
    for (final offset in [0, 3]) {
      await bookmarks.add(
        ReaderBookmark(
          bookId: book.id,
          chapterId: book.chapters.single.itemId,
          title: '正文',
          text: '开头',
          sourceOffset: offset,
          note: '笔记$offset',
          createdAt: offset + 1,
        ),
      );
    }
    await expectLater(split(), throwsFormatException);
    expect(
      (await bookmarks.loadBook(book.id)).map((m) => m.note),
      unorderedEquals(['笔记0', '笔记3']),
    );
    expect((await books.book(book.id))!.chapters, hasLength(1));
    expect(history.entry, isNull);
  });

  test('回滚时 Hive 也不能写入则保留该书的原始标记副本', () async {
    await annotate();
    final ranges = await marks.loadBookRanges(book.id);
    history = _FailingHistory(onWrite: Hive.close);
    await expectLater(split(), throwsFormatException);
    expect((await books.book(book.id))!.chapters, hasLength(1));
    final files = Directory(
      book.directory,
    ).listSync().where((f) => f.path.endsWith('.resplit.json'));
    expect(files, hasLength(2));
    final copy = <String, dynamic>{};
    for (final f in files) {
      copy.addAll(
        jsonDecode(await File(f.path).readAsString()) as Map<String, dynamic>,
      );
    }
    for (final mark in ranges) {
      expect(copy[mark.key], mark.toMap());
    }
    history = MemoryReaderStore();
    await expectLater(split(), throwsFormatException);
    for (final file in files) {
      expect(await file.exists(), isTrue);
    }
  });
}
