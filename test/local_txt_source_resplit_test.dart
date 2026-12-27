import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/local_txt_resplitter.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_mark_migration.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _FailingHistory extends MemoryReaderStore {
  @override
  Future<void> addHistory(Map<String, dynamic> value) async {
    throw StateError('进度写入失败');
  }
}

class _InspectUnderlines extends ReaderUnderlineStore {
  _InspectUnderlines(this.beforeWrite);

  final Future<void> Function(Directory backup) beforeWrite;

  @override
  Future<void> remapBook(
    String bookId, {
    required ReaderUnderline Function(ReaderUnderline) paragraph,
    required ReaderRangeUnderline Function(ReaderRangeUnderline) selection,
    required Future<void> Function(ReaderMarkMigration) commit,
  }) => super.remapBook(
    bookId,
    paragraph: paragraph,
    selection: selection,
    commit: (plan) => commit((
      moves: plan.moves,
      apply: (backup, save) async {
        await beforeWrite(backup);
        await plan.apply(backup, save);
      },
    )),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const initial = '第一章 甲\n甲段。\n第二章 乙\n乙段。\n第三章 丙\n丙段。';
  const pattern = r'^第.+章 .+$|^===.+===$';
  late String source;
  late Directory root;
  late ImportedBookStore store;
  late ReaderBookmarkStore bookmarks;
  late ReaderUnderlineStore underlines;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('resplit-marks-');
    Hive.init('${root.path}/hive');
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    ReaderStyleStore.instance.resetForTesting(
      supportDirectoryProvider: () async => root,
    );
    store = ImportedBookStore(rootDirectoryProvider: () async => root);
    bookmarks = ReaderBookmarkStore();
    underlines = ReaderUnderlineStore();
    source = initial;
    PlatformChannels.invoke = (channel, method, arguments) async {
      if (channel != 'fqapp/local_books') return null;
      if (method == 'retainPickedBook' || method == 'confirmPickedBook') {
        return true;
      }
      if (method != 'pickBookFile' && method != 'readBookSource') return null;
      final bytes = utf8.encode(source);
      return {
        'name': '重切.txt',
        'bytes': bytes,
        'byteLength': bytes.length,
        if (method == 'pickBookFile') 'sourceToken': 'grant',
      };
    };
  });

  tearDown(() async {
    PlatformChannels.invoke = null;
    ReaderStyleStore.instance.resetForTesting();
    await Hive.close();
    ReaderBookmarkStore.hiveReady = false;
    ReaderUnderlineStore.hiveReady = false;
    await root.delete(recursive: true);
  });

  Future<TxtResplitResult> resplit(String id, {ReaderStore? history}) =>
      LocalTxtResplitter.resplit(
        bookId: id,
        customPattern: pattern,
        bookStore: store,
        readerStore: history ?? MemoryReaderStore(),
        bookmarkStore: bookmarks,
        underlineStore: underlines,
      );

  Future<void> bookmark(ImportedBook book, int index, {int offset = 0}) {
    final chapter = book.chapters[index];
    return bookmarks.add(
      ReaderBookmark(
        bookId: book.id,
        chapterId: chapter.itemId,
        title: chapter.title,
        text: chapter.title,
        note: '笔记 ${chapter.title}',
        sourceOffset: offset,
        createdAt: 100 - index,
      ),
    );
  }

  test('插入序章后重切目录，保留相邻章首的书签和笔记', () async {
    final book = (await store.pickAndImport())!;
    await bookmark(book, 1);
    await bookmark(book, 0);
    source = '第零章 序\n序段。\n$initial';
    final refreshed = (await store.bookForReading(book.id))!;
    expect(refreshed.chapters, hasLength(4));
    final result = await resplit(book.id);
    expect(result.migratedBookmarks, 2);
    final persisted = (await store.book(book.id))!;
    final marks = await bookmarks.loadBook(book.id);
    expect(marks, hasLength(2));
    for (var i = 0; i < 2; i++) {
      expect(marks[i].chapterId, persisted.chapters[i + 1].itemId);
      expect(marks[i].note, '笔记 ${persisted.chapters[i + 1].title}');
      expect(marks[i].sourceOffset, 0);
    }
  });

  test('外部删除首章后重切，不复用已删除章节的标记 ID', () async {
    final book = (await store.pickAndImport())!;
    await bookmark(book, 0);
    final removed = book.chapters.first.itemId;
    source = initial.substring(initial.indexOf('第二章'));
    final refreshed = (await store.bookForReading(book.id))!;
    expect(refreshed.chapters, hasLength(2));
    final result = await resplit(book.id);
    expect(result.book.chapters.map((c) => c.itemId), isNot(contains(removed)));
    expect((await bookmarks.loadBook(book.id)).single.chapterId, removed);
  });

  test('在同文段中新增切点时保留每条划线的位置、颜色与笔记', () async {
    source = '第一章 甲\n甲段。\n=== 新节 ===\n重复。\n重复。\n第二章 乙\n乙段。';
    final book = (await store.pickAndImport())!;
    expect(book.chapters, hasLength(2));
    for (final start in [source.indexOf('重复'), source.lastIndexOf('重复')]) {
      await underlines.addRange(
        ReaderRangeUnderline(
          bookId: book.id,
          chapterId: book.chapters.first.itemId,
          start: start,
          end: start + 2,
          text: '重复',
          color: 0xff123456,
          note: '第 $start 字',
        ),
      );
    }
    final result = await resplit(book.id);
    final newId = result.book.chapters[1].itemId;
    final ranges = await underlines.loadRanges(book.id, newId);
    expect(ranges, hasLength(2));
    for (final start in [source.indexOf('重复'), source.lastIndexOf('重复')]) {
      final range = ranges.singleWhere((r) => r.note == '第 $start 字');
      expect(range.start, start - source.indexOf('==='));
      expect(range.color, 0xff123456);
    }
  });

  test('含空行和缩进的重复段落重切后，笔记仍在对应段落', () async {
    source = '第一章 甲\n甲段。\n\n  === 新节 ===\n\n  重复。\n\t重复。\n第二章 乙\n乙段。';
    final book = (await store.pickAndImport())!;
    for (final index in [2, 3]) {
      await underlines.add(
        ReaderUnderline(
          bookId: book.id,
          chapterId: book.chapters.first.itemId,
          blockIndex: index,
          text: '重复。',
          color: 0xff123456,
          note: '段落 $index',
        ),
      );
    }
    const display = '第一章 甲\n甲段。\n=== 新节 ===\n重复。\n重复。';
    await bookmark(book, 0, offset: display.lastIndexOf('重复'));
    final result = await resplit(book.id);
    final newId = result.book.chapters[1].itemId;
    final lines = await underlines.load(book.id, newId);
    expect(lines, hasLength(2));
    for (final index in [2, 3]) {
      final line = lines.values.singleWhere((l) => l.note == '段落 $index');
      expect(line.blockIndex, index - 2);
      expect(line.color, 0xff123456);
    }
    final mark = (await bookmarks.loadBook(book.id)).single;
    expect(mark.chapterId, newId);
    expect(mark.sourceOffset, '=== 新节 ===\n重复。\n'.length);
  });

  test('正文首行只以补题开头时，不跳过正文前几个字', () async {
    source = '正文开头的前言。\n=== 新节 ===\n段落一。\n=== 次节 ===\n段落二。';
    final book = (await store.pickAndImport())!;
    expect(book.chapters.single.title, '正文');
    await bookmark(book, 0, offset: '正文\n正文开头的前言。\n=== 新节 ===\n'.length);
    final result = await resplit(book.id);
    expect(result.book.chapters[1].title, '=== 新节 ===');
    final mark = (await bookmarks.loadBook(book.id)).single;
    expect(mark.chapterId, result.book.chapters[1].itemId);
    expect(mark.sourceOffset, '=== 新节 ===\n'.length);
  });

  test('跨越新增切点的划线阻止重切，保留原目录和笔记，不误绑到同章同文片段', () async {
    source = '第一章 甲\n重复。\n=== 旧段\n重复。\n=== 新节 ===\n乙段。\n第二章 丙\n丙段。';
    final book = (await store.pickAndImport())!;
    const selection = '重复。\n===';
    final start = source.lastIndexOf(selection);
    await underlines.addRange(
      ReaderRangeUnderline(
        bookId: book.id,
        chapterId: book.chapters.first.itemId,
        start: start,
        end: start + selection.length,
        text: selection,
        note: '仅指后一处',
      ),
    );
    final manifest = File('${book.directory}/book.json');
    final before = await manifest.readAsString();
    await expectLater(resplit(book.id), throwsFormatException);
    expect(await manifest.readAsString(), before);
    final mark = (await underlines.loadBookRanges(book.id)).single;
    expect(mark.chapterId, book.chapters.first.itemId);
    expect(mark.end, start + selection.length);
    expect(mark.text, selection);
    expect(mark.note, '仅指后一处');
    expect(mark.start, start);
  });

  test('目录重切被打断后，重启补完进度和划线迁移且不重复移动书签', () async {
    final library = LibraryStore.instance;
    await library.init();
    source = '第一章 甲\n甲段。\n=== 新节 ===\n乙段。\n第二章 丙\n丙段。';
    final book = (await store.pickAndImport())!;
    final start = source.indexOf('乙段');
    final history = {
      'id': book.id,
      'kind': 'book',
      'chapterId': book.chapters.first.itemId,
      'episode': 0,
      'textOffset': start,
      'time': 123,
    };
    await library.addHistory(history);
    final journal = File('${book.directory}/migration.json');
    final backup = Directory('${journal.parent.parent.path}/.${book.id}.bak');
    late String savedJournal;
    underlines = _InspectUnderlines((_) async {
      savedJournal = await journal.readAsString();
    });
    await bookmark(book, 0, offset: start);
    final line = ReaderRangeUnderline(
      bookId: book.id,
      chapterId: book.chapters.first.itemId,
      start: start,
      end: start + 2,
      text: '乙段',
      note: '我的划线',
    );
    await underlines.addRange(line);
    await resplit(book.id, history: library);
    expect(
      (jsonDecode(savedJournal) as Map).keys,
      containsAll(['bookmarks', 'underlines', 'oldHistory', 'newHistory']),
    );
    final completed = await library.historyEntry(book.id);
    expect(await journal.exists(), isFalse);

    // Replay a kill between writing destination ranges and removing old keys.
    await underlines.addRange(line);
    await library.addHistory(history);
    expect((await library.historyEntry(book.id))!['episode'], 0);
    expect(await underlines.loadBookRanges(book.id), hasLength(2));
    await backup.create();
    await journal.writeAsString(savedJournal, flush: true);
    final reboot = ImportedBookStore(rootDirectoryProvider: () async => root);
    final persisted = (await reboot.book(book.id))!;
    final target = persisted.chapters[1].itemId;
    final resumed = (await library.historyEntry(book.id))!;
    expect(resumed, completed);
    expect(resumed['chapterId'], target);
    expect(resumed['episode'], 1);
    expect(resumed['textOffset'], '=== 新节 ===\n'.length);
    final mark = (await bookmarks.loadBook(book.id)).single;
    expect(mark.chapterId, target);
    expect(mark.note, '笔记 第一章 甲');
    final recovered = (await underlines.loadBookRanges(book.id)).single;
    expect(recovered.chapterId, target);
    expect(recovered.note, '我的划线');
    expect(recovered.start, '=== 新节 ===\n'.length);
    expect(await journal.exists(), isFalse);
    expect(await backup.exists(), isFalse);
  });

  test('重切保留章首 ID，重启时清理拆分前的整章校对并保留较新的编辑', () async {
    source = '第一章 甲\n甲段。\n=== 新节 ===\n乙段。\n第二章 丙\n丙段。';
    final book = (await store.pickAndImport())!;
    final id = book.id;
    final key = book.chapters.first.itemId;
    final styles = ReaderStyleStore.instance;
    const edit = '第一章 甲\n修改。\n=== 新节 ===\n乙段。';
    final original = {
      'chapterContentEdits': {key: edit},
    };
    await styles.updateBook(id, original);
    final journal = File('${book.directory}/migration.json');
    final backup = Directory('${journal.parent.parent.path}/.$id.bak');
    late String recorded;
    underlines = _InspectUnderlines((_) async {
      recorded = await journal.readAsString();
    });
    final result = await resplit(id);
    expect(result.book.chapters.first.itemId, key);
    expect(styles.chapterContentEdit(id, key), isNull);
    expect(await journal.exists(), isFalse);

    Future<void> replay() async {
      await backup.create();
      await journal.writeAsString(recorded, flush: true);
      final reboot = ImportedBookStore(rootDirectoryProvider: () async => root);
      expect((await reboot.book(id))!.chapters, hasLength(3));
      await styles.reload();
      expect(await journal.exists(), isFalse);
    }

    await styles.updateBook(id, original);
    await replay();
    expect(styles.chapterContentEdit(id, key), isNull);
    expect(await store.chapterText(id, key), isNot(contains('乙段')));
    await styles.updateBook(id, {
      'chapterContentEdits': {key: '再次校对'},
    });
    await replay();
    expect(styles.chapterContentEdit(id, key), '再次校对');
  });

  test('重切进度写入失败时恢复原目录、书签和整章校对', () async {
    source = '第一章 甲\n甲段。\n=== 新节 ===\n乙段。\n第二章 丙\n丙段。';
    final book = (await store.pickAndImport())!;
    final key = book.chapters.first.itemId;
    const edit = '第一章 甲\n修改。\n=== 新节 ===\n乙段。';
    final styles = ReaderStyleStore.instance;
    await styles.updateBook(book.id, {
      'chapterContentEdits': {key: edit},
    });
    await bookmark(book, 0, offset: source.indexOf('乙段'));
    await expectLater(
      resplit(book.id, history: _FailingHistory()),
      throwsStateError,
    );
    await styles.reload();
    expect(styles.chapterContentEdit(book.id, key), edit);
    expect((await store.book(book.id))!.chapters, hasLength(2));
    expect((await bookmarks.loadBook(book.id)).single.chapterId, key);
  });

  test('尚未恢复的原始标记副本不会被重新打开时的自动更新删除', () async {
    final book = (await store.pickAndImport())!;
    final recovery = File(
      '${book.directory}/reader_underlines_v1.resplit.json',
    );
    const raw = '{"note":"唯一副本"}';
    await recovery.writeAsString(raw, flush: true);
    source = '第零章 序\n序段。\n$initial';
    final refreshed = (await store.bookForReading(book.id))!;
    expect(refreshed.sourceSha256, book.sourceSha256);
    expect(await store.readTxtSource(book.id), initial);
    expect(await recovery.readAsString(), raw);
    await recovery.delete();
    final updated = (await store.bookForReading(book.id))!;
    expect(updated.chapters, hasLength(4));
    expect(await store.readTxtSource(book.id), source);
  });

  test('划线写入失败时，书签和目录都回到重切前', () async {
    source = '第一章 甲\n甲段。\n=== 新节 ===\n乙段。\n第二章 丙\n丙段。';
    final book = (await store.pickAndImport())!;
    final start = source.indexOf('乙段');
    await bookmark(book, 0, offset: start);
    underlines = _InspectUnderlines((backup) async {
      final snapshot = File('${backup.path}/reader_bookmarks_v1.resplit.json');
      expect(await snapshot.exists(), isTrue);
      throw StateError('划线写入失败');
    });
    await underlines.addRange(
      ReaderRangeUnderline(
        bookId: book.id,
        chapterId: book.chapters.first.itemId,
        start: start,
        end: start + 2,
        text: '乙段',
      ),
    );
    await expectLater(resplit(book.id), throwsStateError);
    expect((await store.book(book.id))!.chapters, hasLength(2));
    final mark = (await bookmarks.loadBook(book.id)).single;
    expect(mark.chapterId, book.chapters.first.itemId);
    expect(mark.sourceOffset, start);
    expect(mark.note, '笔记 第一章 甲');
  });
}
