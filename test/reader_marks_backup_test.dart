import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/reader_marks_backup.dart';
import 'package:fqapp/models/webdav_sync_document.dart';
import 'package:fqapp/pages/local_marks_rebind_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/library_backup_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/pending_local_marks_store.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _bookmark = ReaderBookmark(
  bookId: 'shuqi:456',
  chapterId: 'chapter',
  title: '书签标题',
  text: '文件中的摘录',
  sourceOffset: 7,
  createdAt: 123,
);
const _paragraph = ReaderUnderline(
  bookId: 'shuqi:456',
  chapterId: 'chapter',
  blockIndex: 4,
  paraIndex: 27,
  text: '段落划线',
  createdAt: 124,
  color: 0xff43a047,
  note: '伏笔',
);
const _selection = ReaderRangeUnderline(
  bookId: 'shuqi:456',
  chapterId: 'chapter',
  start: 8,
  end: 14,
  text: '选区划线',
  createdAt: 125,
  color: 0xff1e88e5,
  note: '关键对话',
);

LibraryBackup _backup({ReaderMarksBackup? marks}) => LibraryBackup.capture(
  shelf: [],
  history: [],
  watched: {},
  readingMarks: marks,
);

ReaderMarksBackup _marks() => ReaderMarksBackup(
  bookmarks: [_bookmark],
  paragraphs: [_paragraph],
  selections: [_selection],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'optional reading marks preserve old versions and source coordinates',
    () {
      expect(LibraryBackup.decode(_backup().encode()).readingMarks, isNull);
      final file = _backup(marks: _marks());
      expect(file.toJson()['version'], 1);
      final restored = LibraryBackup.decode(file.encode()).readingMarks!;
      expect(restored.toJson(), _marks().toJson());
      expect(restored.bookmarks.single.sourceOffset, 7);
      expect(restored.paragraphs.single.paraIndex, 27);
      expect(restored.paragraphs.single.color, 0xff43a047);
      expect(restored.paragraphs.single.note, '伏笔');
      expect(
        (restored.selections.single.start, restored.selections.single.end),
        (8, 14),
      );
      expect(restored.selections.single.color, 0xff1e88e5);
      expect(restored.selections.single.note, '关键对话');
    },
  );

  test('legacy underline maps default to theme color and empty note', () {
    final paragraph = _paragraph.toMap()
      ..remove('color')
      ..remove('note');
    final range = _selection.toMap()
      ..remove('color')
      ..remove('note');
    expect(ReaderUnderline.fromMap(paragraph)!.color, isNull);
    expect(ReaderUnderline.fromMap(paragraph)!.note, isEmpty);
    expect(ReaderRangeUnderline.fromMap(range)!.color, isNull);
    expect(ReaderRangeUnderline.fromMap(range)!.note, isEmpty);
  });

  test('duplicate records or invalid coordinates reject the complete file', () {
    final file = _backup(marks: _marks()).toJson();
    final section = file['readingMarks'] as Map<String, Object>;
    section['bookmarks'] = [_bookmark.toMap(), _bookmark.toMap()];
    expect(
      () => LibraryBackup.decode(utf8.encode(jsonEncode(file))),
      throwsFormatException,
    );
    section['bookmarks'] = [_bookmark.toMap()];
    section['selections'] = [
      {..._selection.toMap(), 'start': -1},
    ];
    expect(
      () => LibraryBackup.decode(utf8.encode(jsonEncode(file))),
      throwsFormatException,
    );
  });

  test(
    'readingMarks preserves local_ marks and localBooks metadata across roundtrip',
    () {
      const localBookmark = ReaderBookmark(
        bookId: 'local_1700000000_aaaa',
        chapterId: 'local_1700000000_aaaa:chapter:0',
        title: '第一章',
        text: '本地摘录',
        sourceOffset: 2,
        createdAt: 100,
      );
      const localParagraph = ReaderUnderline(
        bookId: 'local_1700000000_aaaa',
        chapterId: 'local_1700000000_aaaa:chapter:0',
        blockIndex: 1,
        text: '本地段落划线',
        createdAt: 101,
      );
      const localSelection = ReaderRangeUnderline(
        bookId: 'local_1700000000_aaaa',
        chapterId: 'local_1700000000_aaaa:chapter:0',
        start: 0,
        end: 3,
        text: '本地选区',
        createdAt: 102,
      );
      const localInfo = LocalBookMarksInfo(
        sourceBookId: 'local_1700000000_aaaa',
        title: '本地小说',
        format: 'txt',
        chapterCount: 2,
      );

      final backup = _backup(
        marks: ReaderMarksBackup(
          bookmarks: [_bookmark, localBookmark],
          paragraphs: [_paragraph, localParagraph],
          selections: [_selection, localSelection],
          localBooks: {localInfo.sourceBookId: localInfo},
        ),
      );
      final decoded = LibraryBackup.decode(backup.encode());
      final restored = decoded.readingMarks!;
      expect(restored.hasLocalMarks, isTrue);
      expect(restored.bookmarks, hasLength(2));
      expect(restored.paragraphs, hasLength(2));
      expect(restored.selections, hasLength(2));
      expect(restored.localBooks['local_1700000000_aaaa']?.title, '本地小说');
      expect(restored.localBooks['local_1700000000_aaaa']?.chapterCount, 2);
    },
  );

  test(
    'WebDAV retains disjoint chapter digests but never guesses between revisions',
    () {
      const bookId = 'local_123_aaaa';
      WebDavSyncDocument backup(int index, String hash) {
        final chapterId = '$bookId:chapter:$index';
        final info = LocalBookMarksInfo(
          sourceBookId: bookId,
          title: '行程',
          chapterFingerprints: {
            chapterId: (
              title: '章节$index',
              volumeName: '',
              textSha256: hash,
              removeSameTitle: true,
            ),
          },
        );
        final marks = ReaderMarksBackup(
          bookmarks: [
            ReaderBookmark(
              bookId: bookId,
              chapterId: chapterId,
              title: '章节$index',
              text: '摘录',
              sourceOffset: 0,
              createdAt: 600,
            ),
          ],
          paragraphs: const [],
          selections: const [],
          localBooks: {bookId: info},
        );
        return WebDavSyncDocument(
          LibraryBackup.decode(_backup(marks: marks).encode()),
        );
      }

      expect(() => backup(0, 'invalid'), throwsFormatException);
      final first = backup(0, 'a' * 64);
      final both = first.merge(backup(1, 'b' * 64));
      expect(
        both.backup.readingMarks!.localBooks[bookId]!.chapterFingerprints,
        hasLength(2),
      );
      final repeat = both.merge(backup(1, 'c' * 64)).merge(both);
      final merged = repeat.backup.readingMarks!;
      expect(merged.bookmarks, hasLength(2));
      expect(merged.localBooks[bookId]!.chapterFingerprints!.keys, [
        '$bookId:chapter:0',
      ]);
    },
  );

  group('isolated stores', () {
    late Directory directory;
    final bookmarks = ReaderBookmarkStore.instance;
    final underlines = ReaderUnderlineStore.instance;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      directory = await Directory.systemTemp.createTemp(
        'fqapp-reader-marks-backup-',
      );
      ReaderStyleStore.instance.resetForTesting(
        supportDirectoryProvider: () async => directory,
      );
      Hive.init(directory.path);
      ReaderBookmarkStore.hiveReady = true;
      ReaderUnderlineStore.hiveReady = true;
      PendingLocalMarksStore.hiveReady = true;
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
    });

    tearDown(() async {
      ReaderStyleStore.instance.resetForTesting();
      ReaderBookmarkStore.hiveReady = false;
      ReaderUnderlineStore.hiveReady = false;
      PendingLocalMarksStore.hiveReady = false;
      await Hive.close();
      await directory.delete(recursive: true);
    });

    test(
      'restore fills missing marks, keeps original notes, and is idempotent',
      () async {
        await bookmarks.add(
          const ReaderBookmark(
            bookId: 'shuqi:456',
            chapterId: 'chapter',
            title: '本机书签',
            text: '本机已有摘录',
            sourceOffset: 7,
            createdAt: 333,
          ),
        );
        final service = LibraryBackupService();
        final backup = LibraryBackup.decode(_backup(marks: _marks()).encode());
        await service.restore(backup);
        expect(service.lastReadingMarksRestore, (bookmarks: 0, underlines: 2));
        expect(await bookmarks.loadBook('shuqi:456'), hasLength(1));
        expect((await bookmarks.loadBook('shuqi:456')).single.text, '本机已有摘录');
        expect(
          (await underlines.loadBook('shuqi:456')).single.key,
          _paragraph.key,
        );
        expect(
          (await underlines.loadBookRanges('shuqi:456')).single.key,
          _selection.key,
        );
        await service.restore(backup);
        expect(service.lastReadingMarksRestore, (bookmarks: 0, underlines: 0));

        final exported = await service.capture(
          includeAi: false,
          includeReadingMarks: true,
        );
        expect(exported.readingMarks!.bookmarks.single.text, '本机已有摘录');
        expect(exported.readingMarks!.underlineCount, 2);
        expect((await service.capture(includeAi: false)).readingMarks, isNull);
      },
    );

    test(
      'over-capacity underline restore never evicts existing marks',
      () async {
        final limited = ReaderUnderlineStore(maxEntries: 1);
        await limited.add(_paragraph);
        await expectLater(
          limited.mergeBackup([], [_selection], dryRun: true),
          throwsStateError,
        );
        await expectLater(
          limited.mergeBackup([], [_selection]),
          throwsStateError,
        );
        expect(
          (await limited.loadBook('shuqi:456')).single.key,
          _paragraph.key,
        );
        expect(await limited.loadBookRanges('shuqi:456'), isEmpty);
      },
    );

    test(
      'capture degrades gracefully when bookmark store is unavailable',
      () async {
        await underlines.add(_paragraph);
        ReaderBookmarkStore.hiveReady = false;
        final service = LibraryBackupService();
        final backup = await service.capture(
          includeAi: false,
          includeReadingMarks: true,
        );
        expect(service.lastReadingMarksExportNote, contains('书签'));
        expect(backup.readingMarks, isNotNull);
        expect(backup.readingMarks!.bookmarks, isEmpty);
        expect(backup.readingMarks!.paragraphs.single.key, _paragraph.key);
      },
    );

    test(
      'local book marks export with metadata, stage on another device, and rebind bookId + chapterId',
      () async {
        final deviceADir = await Directory.systemTemp.createTemp('fqapp-devA-');
        final deviceBDir = await Directory.systemTemp.createTemp('fqapp-devB-');
        addTearDown(() async {
          await deviceADir.delete(recursive: true);
          await deviceBDir.delete(recursive: true);
        });

        const txt = '第一章 启程\n这是第一章正文内容。\n\n第二章 相遇\n这是第二章正文内容。';
        final txtBytes = utf8.encode(txt);
        final storeA = ImportedBookStore(
          rootDirectoryProvider: () async => deviceADir,
        );
        final bookA = await storeA.importBytes(
          fileName: '奇幻小说.txt',
          bytes: txtBytes,
          decodedText: txt,
          sourceByteLength: txtBytes.length,
        );
        final ch1A = bookA.chapters[1].itemId;
        await bookmarks.add(
          ReaderBookmark(
            bookId: bookA.id,
            chapterId: ch1A,
            title: bookA.chapters[1].title,
            text: '第二章正文',
            sourceOffset: 3,
            createdAt: 500,
          ),
        );
        await underlines.add(
          ReaderUnderline(
            bookId: bookA.id,
            chapterId: ch1A,
            blockIndex: 1,
            text: '这是第二章正文内容。',
            createdAt: 501,
            color: 0xff43a047,
            note: '本地段落备注',
          ),
        );
        await underlines.addRange(
          ReaderRangeUnderline(
            bookId: bookA.id,
            chapterId: ch1A,
            start: 0,
            end: 5,
            text: '这是第二章',
            createdAt: 502,
            color: 0xff1e88e5,
            note: '本地选区备注',
          ),
        );

        final serviceA = LibraryBackupService(importedBookStore: storeA);
        final exported = await serviceA.capture(
          includeAi: false,
          includeReadingMarks: true,
        );
        final encoded = exported.encode();
        expect(exported.readingMarks!.localBooks[bookA.id]?.title, '奇幻小说');
        expect(
          exported.readingMarks!.localBooks[bookA.id]?.chapterCount,
          bookA.chapters.length,
        );

        // Same-device restore: bookA already exists, so marks restore directly.
        await bookmarks.remove(
          ReaderBookmark(
            bookId: bookA.id,
            chapterId: ch1A,
            title: bookA.chapters[1].title,
            text: '第二章正文',
            sourceOffset: 3,
            createdAt: 500,
          ).key,
        );
        final sameDevice = LibraryBackupService(importedBookStore: storeA);
        await sameDevice.restore(LibraryBackup.decode(encoded));
        expect(sameDevice.lastPendingLocalMarksRestore, isNull);
        expect(sameDevice.lastReadingMarksRestore, (
          bookmarks: 1,
          underlines: 0,
        ));
        expect(await bookmarks.loadBook(bookA.id), hasLength(1));

        // New device B: re-import the same file -> gets a brand new random id.
        final storeB = ImportedBookStore(
          rootDirectoryProvider: () async => deviceBDir,
        );
        final bookB = await storeB.importBytes(
          fileName: '奇幻小说.txt',
          bytes: txtBytes,
          decodedText: txt,
          sourceByteLength: txtBytes.length,
        );
        expect(bookB.id, isNot(bookA.id));

        final pendingStore = PendingLocalMarksStore();
        final serviceB = LibraryBackupService(
          importedBookStore: storeB,
          pendingLocalMarksStore: pendingStore,
        );
        await serviceB.restore(LibraryBackup.decode(encoded));
        expect(serviceB.lastPendingLocalMarksRestore, (books: 1, marks: 3));
        final pendingList = await pendingStore.list();
        expect(pendingList, hasLength(1));
        expect(pendingList.single.title, '奇幻小说');
        expect(
          PendingLocalBookMarks.isLikelyMatch(pendingList.single, bookB),
          isTrue,
        );

        // A shorter unrelated book with fewer chapters must fail without losing pending marks.
        final shortTxt = '唯一章节\n只有一章。';
        final shortBook = await storeB.importBytes(
          fileName: '短篇.txt',
          bytes: utf8.encode(shortTxt),
          decodedText: shortTxt,
          sourceByteLength: utf8.encode(shortTxt).length,
        );
        await expectLater(
          pendingStore.rebindToLocalBook(bookA.id, shortBook),
          throwsStateError,
        );
        expect(await pendingStore.list(), hasLength(1));

        // Binding to bookB rewrites both bookId and chapterId prefix.
        final rebound = await pendingStore.rebindToLocalBook(bookA.id, bookB);
        expect(rebound, (bookmarks: 1, underlines: 2, skipped: 0));
        expect(await pendingStore.list(), isEmpty);

        final ch1B = bookB.chapters[1].itemId;
        final bBookmarks = await bookmarks.loadBook(bookB.id);
        expect(bBookmarks.single.chapterId, ch1B);
        final bParagraphs = await underlines.loadBook(bookB.id);
        expect(bParagraphs.single.chapterId, ch1B);
        expect(bParagraphs.single.color, 0xff43a047);
        expect(bParagraphs.single.note, '本地段落备注');
        final bSelections = await underlines.loadBookRanges(bookB.id);
        expect(bSelections.single.chapterId, ch1B);
        expect(bSelections.single.color, 0xff1e88e5);
        expect(bSelections.single.note, '本地选区备注');
      },
    );

    for (final order in ['先旧后新', '先新后旧', 'WebDAV 合并']) {
      test('混合备份$order，旧章保留原章数限制，缺失摘要的新章不能按序号恢复', () async {
        final store = ImportedBookStore(
          rootDirectoryProvider: () async =>
              Directory('${directory.path}/books'),
        );
        const text = '第一章 出发\n开头。\n\n第二章 抵达\n终点。';
        final two = await store.importBytes(
          fileName: '行程.txt',
          bytes: utf8.encode(text),
        );
        final three = await store.importBytes(
          fileName: '行程.txt',
          bytes: utf8.encode('$text\n\n第三章 续集\n续集。'),
        );
        const id = 'local_123_aaaa';
        final fingerprints = await PendingLocalBookMarks.fingerprintsFor(
          three,
          {three.chapters[1].itemId},
        );
        LibraryBackup backup({required bool legacy}) => _backup(
          marks: ReaderMarksBackup(
            bookmarks: [
              for (final i in (legacy ? [0] : [1, 2]))
                ReaderBookmark(
                  bookId: id,
                  chapterId: '$id:chapter:$i',
                  title: three.chapters[i].title,
                  text: '摘录',
                  sourceOffset: 0,
                  createdAt: 800 + i,
                ),
            ],
            paragraphs: const [],
            selections: const [],
            localBooks: {
              id: LocalBookMarksInfo(
                sourceBookId: id,
                title: '行程',
                chapterCount: legacy ? 2 : 3,
                chapterFingerprints: legacy
                    ? null
                    : {'$id:chapter:1': fingerprints.values.single},
              ),
            },
          ),
        );
        final legacy = backup(legacy: true);
        final modern = backup(legacy: false);
        final pending = PendingLocalMarksStore();
        final service = LibraryBackupService(
          importedBookStore: store,
          pendingLocalMarksStore: pending,
        );
        final backups = switch (order) {
          '先旧后新' => [legacy, modern],
          '先新后旧' => [modern, legacy],
          _ => [
            WebDavSyncDocument(legacy).merge(WebDavSyncDocument(modern)).backup,
          ],
        };
        for (final value in backups) {
          await service.restore(
            LibraryBackup.decode(value.encode()),
            captureSnapshot: false,
          );
        }
        expect(await pending.rebindToLocalBook(id, three), (
          bookmarks: 1,
          underlines: 0,
          skipped: 2,
        ));
        expect(
          (await bookmarks.loadBook(three.id)).single.chapterId,
          three.chapters[1].itemId,
        );
        final reopened = PendingLocalMarksStore();
        expect((await reopened.list()).single.legacyChapterCounts, {
          '$id:chapter:0': 2,
        });
        expect(await reopened.rebindToLocalBook(id, two), (
          bookmarks: 1,
          underlines: 0,
          skipped: 1,
        ));
        expect(
          (await bookmarks.loadBook(two.id)).single.chapterId,
          two.chapters.first.itemId,
        );
        await expectLater(
          reopened.rebindToLocalBook(id, three),
          throwsStateError,
        );
        final leftover = (await reopened.list()).single;
        expect(leftover.bookmarks.single.chapterId, '$id:chapter:2');
        expect(leftover.legacyChapterCounts, isEmpty);
      });
    }

    for (final remove in [false, true]) {
      test('移除重复标题从 $remove 切换到 ${!remove} 后按正文位置恢复标记', () async {
        final store = ImportedBookStore(
          rootDirectoryProvider: () async => Directory('${directory.path}/a'),
        );
        const heading = '第一章 出发';
        const first = '目标内容在这';
        const text = '$heading\n$first\n另一内容在这\n第二章 抵达\n终点。';
        const name = '行程.txt';
        final bytes = utf8.encode(text);
        final source = await store.importBytes(fileName: name, bytes: bytes);
        final target = await store.importBytes(fileName: name, bytes: bytes);
        final styles = ReaderStyleStore.instance;
        await styles.updateBook(source.id, {'removeSameTitle': remove});
        await styles.updateBook(target.id, {'removeSameTitle': !remove});
        final chapter = source.chapters.first.itemId;
        final width = heading.length + 1;
        final offset = remove ? width : 2 * width;
        final expected = remove ? 2 * width : width;
        await bookmarks.add(
          ReaderBookmark(
            bookId: source.id,
            chapterId: chapter,
            title: heading,
            sourceOffset: offset,
            text: first,
            createdAt: 1,
          ),
        );
        await underlines.add(
          ReaderUnderline(
            bookId: source.id,
            chapterId: chapter,
            blockIndex: remove ? 0 : 1,
            text: first,
            note: '正文批注',
          ),
        );
        await underlines.addRange(
          ReaderRangeUnderline(
            bookId: source.id,
            chapterId: chapter,
            start: offset,
            end: offset + 2,
            text: '目标',
          ),
        );
        if (!remove) {
          await underlines.add(
            ReaderUnderline(
              bookId: source.id,
              chapterId: chapter,
              blockIndex: 0,
              text: heading,
              note: '重复标题的批注',
            ),
          );
        }
        final service = LibraryBackupService(importedBookStore: store);
        final backup = await service.capture(
          includeAi: false,
          includeReadingMarks: true,
        );
        final restored = LibraryBackup.decode(backup.encode()).readingMarks!;
        final info = restored.localBooks[source.id]!;
        final pending = PendingLocalMarksStore();
        await pending.putAll([
          PendingLocalBookMarks(
            sourceBookId: source.id,
            title: source.title,
            chapterFingerprints: info.chapterFingerprints,
            bookmarks: restored.bookmarks,
            paragraphs: restored.paragraphs,
            selections: restored.selections,
            savedAt: 100,
          ),
        ]);
        final result = await pending.rebindToLocalBook(source.id, target);
        expect(result.skipped, remove ? 0 : 1);
        final bookmark = (await bookmarks.loadBook(target.id)).single;
        final line = (await underlines.loadBook(target.id)).single;
        final range = (await underlines.loadBookRanges(target.id)).single;
        expect(bookmark.sourceOffset, expected);
        expect(line.blockIndex, remove ? 1 : 0);
        expect(line.note, '正文批注');
        expect((range.start, range.end), (expected, expected + 2));
        if (!remove) {
          final left = (await pending.list()).single;
          expect(left.paragraphs.single.note, '重复标题的批注');
          expect(left.chapterFingerprints, info.chapterFingerprints);
        }
      });
    }

    test('插入章的本机编辑与原文不同，书签和划线保留到目标正文一致时再绑定', () async {
      final store = ImportedBookStore(
        rootDirectoryProvider: () async => Directory('${directory.path}/a'),
      );
      const original = '第一章 出发\n开头。\n\n第二章 抵达\n终点。';
      const inserted = '第三章 插入\n首段。\n目标句。\n\n';
      final updated = original.replaceFirst('第二章', '$inserted第二章');
      PlatformChannels.invoke = (channel, method, arguments) async {
        if (channel != 'fqapp/local_books') return null;
        return switch (method) {
          'retainPickedBook' => true,
          'pickBookFile' => {
            'name': '行程.txt',
            'bytes': utf8.encode(original),
            'sourceToken': 'file-A',
          },
          'readBookSource' => {'name': '行程.txt', 'bytes': utf8.encode(updated)},
          _ => null,
        };
      };
      addTearDown(() => PlatformChannels.invoke = null);
      final initial = (await store.pickAndImport())!;
      final book = (await store.bookForReading(initial.id))!;
      final chapter = book.chapters[1];
      final styles = ReaderStyleStore.instance;
      final first = '首段补充' * 10;
      final edit = ChapterContent.fromPlainText('$first\n目标句。').toCacheText();
      await styles.updateBook(book.id, {
        'chapterContentEdits': {chapter.itemId: edit},
      });
      final offset = first.length + 1;
      await bookmarks.add(
        ReaderBookmark(
          bookId: book.id,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: '目标句。',
          sourceOffset: offset,
          createdAt: 701,
        ),
      );
      await underlines.addRange(
        ReaderRangeUnderline(
          bookId: book.id,
          chapterId: chapter.itemId,
          start: offset,
          end: offset + 3,
          text: '目标句',
          createdAt: 702,
        ),
      );
      // Export from a cold store, as after an app restart.
      styles.resetForTesting(supportDirectoryProvider: () async => directory);
      final backup = await LibraryBackupService(
        importedBookStore: store,
      ).capture(includeAi: false, includeReadingMarks: true);
      final other = ImportedBookStore(
        rootDirectoryProvider: () async => Directory('${directory.path}/b'),
      );
      final target = await other.importBytes(
        fileName: '行程.txt',
        bytes: utf8.encode(updated),
      );
      final targetId = target.chapters[1].itemId;
      expect(chapter.itemId.replaceFirst(book.id, target.id), isNot(targetId));
      final pending = PendingLocalMarksStore();
      await LibraryBackupService(
        importedBookStore: other,
        pendingLocalMarksStore: pending,
      ).restore(LibraryBackup.decode(backup.encode()), captureSnapshot: false);
      await expectLater(
        pending.rebindToLocalBook(book.id, target),
        throwsStateError,
      );
      expect((await pending.list()).single.totalMarks, 2);
      expect(await bookmarks.loadBook(target.id), isEmpty);
      expect(await underlines.loadBookRanges(target.id), isEmpty);
      await styles.updateBook(target.id, {
        'chapterContentEdits': {targetId: edit},
      });
      expect(await pending.rebindToLocalBook(book.id, target), (
        bookmarks: 1,
        underlines: 1,
        skipped: 0,
      ));
      expect((await bookmarks.loadBook(target.id)).single.sourceOffset, offset);
      expect((await underlines.loadBookRanges(target.id)).single.start, offset);
      expect(await pending.list(), isEmpty);
    });

    test(
      'inserted and shifted chapters rebind by content, keeping mismatches for retry',
      () async {
        final storeA = ImportedBookStore(
          rootDirectoryProvider: () async => Directory('${directory.path}/a'),
        );
        var bytes = utf8.encode('第一章 出发\n开头。\n\n第二章 抵达\n终点。');
        PlatformChannels.invoke = (channel, method, arguments) async {
          if (channel != 'fqapp/local_books') return null;
          if (method == 'retainPickedBook') return true;
          if (method == 'pickBookFile' || method == 'readBookSource') {
            return {
              'name': '行程.txt',
              'bytes': bytes,
              'byteLength': bytes.length,
              'sourceToken': 'file-A',
            };
          }
          return null;
        };
        addTearDown(() => PlatformChannels.invoke = null);
        final original = (await storeA.pickAndImport())!;
        const updated = '第一章 出发\n开头。\n\n第三章 插入\n插入段。\n\n第二章 抵达\n终点。';
        bytes = utf8.encode(updated);
        final book = (await storeA.bookForReading(original.id))!;
        expect(book.chapters, hasLength(3));
        final inserted = book.chapters[1].itemId;
        final shifted = book.chapters[2].itemId;
        expect(shifted, original.chapters[1].itemId);
        await bookmarks.add(
          ReaderBookmark(
            bookId: book.id,
            chapterId: shifted,
            title: book.chapters[2].title,
            text: '终点。',
            sourceOffset: 0,
            createdAt: 600,
          ),
        );
        await underlines.add(
          ReaderUnderline(
            bookId: book.id,
            chapterId: inserted,
            blockIndex: 0,
            text: '插入段。',
            createdAt: 601,
            note: '插章',
          ),
        );
        await underlines.addRange(
          ReaderRangeUnderline(
            bookId: book.id,
            chapterId: shifted,
            start: 0,
            end: 2,
            text: '终点',
            createdAt: 602,
            note: '原章节',
          ),
        );
        final service = LibraryBackupService(importedBookStore: storeA);
        final export = await service.capture(
          includeAi: false,
          includeReadingMarks: true,
        );
        final restored = LibraryBackup.decode(export.encode());
        final refs =
            restored.readingMarks!.localBooks[book.id]!.chapterFingerprints!;
        expect(refs.keys, unorderedEquals([inserted, shifted]));

        final storeB = ImportedBookStore(
          rootDirectoryProvider: () async => Directory('${directory.path}/b'),
        );
        final pending = PendingLocalMarksStore();
        final serviceB = LibraryBackupService(
          importedBookStore: storeB,
          pendingLocalMarksStore: pending,
        );
        await serviceB.restore(restored, captureSnapshot: false);
        Future<ImportedBook> import(String text) => storeB.importBytes(
          fileName: '行程.txt',
          bytes: utf8.encode(text),
          decodedText: text,
          sourceByteLength: utf8.encode(text).length,
        );
        final partial = await import(updated.replaceFirst('插入段。', '另一段。'));
        expect(await pending.rebindToLocalBook(book.id, partial), (
          bookmarks: 1,
          underlines: 1,
          skipped: 1,
        ));
        final target = partial.chapters[2].itemId;
        expect((await bookmarks.loadBook(partial.id)).single.chapterId, target);
        expect(
          (await underlines.loadBookRanges(partial.id)).single.chapterId,
          target,
        );
        expect(await underlines.loadBook(partial.id), isEmpty);
        final reopened = PendingLocalMarksStore();
        final remaining = (await reopened.list()).single;
        expect(remaining.totalMarks, 1);
        expect(remaining.paragraphs.single.note, '插章');
        expect(remaining.chapterFingerprints, {inserted: refs[inserted]});

        final full = await import(updated);
        expect(await reopened.rebindToLocalBook(book.id, full), (
          bookmarks: 0,
          underlines: 1,
          skipped: 0,
        ));
        expect(
          (await underlines.loadBook(full.id)).single.chapterId,
          full.chapters[1].itemId,
        );
        expect(await reopened.list(), isEmpty);

        // An unchanged local book ID does not prove its text still matches.
        bytes = utf8.encode(updated.replaceFirst('插入段。', '另一段。'));
        await storeA.bookForReading(book.id);
        await service.restore(restored, captureSnapshot: false);
        expect(service.lastPendingLocalMarksRestore, (books: 1, marks: 1));
        expect(
          (await reopened.list()).single.paragraphs.single.chapterId,
          inserted,
        );
      },
    );

    testWidgets(
      'LocalMarksRebindPage highlights recommended book and rebinds on confirm',
      (tester) async {
        final devDir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('fqapp-rebind-ui-'),
        ))!;
        addTearDown(() async {
          // Hive box IO must run on the real event loop; the group tearDown
          // runs inside testWidgets' fake-async zone and would hang otherwise.
          // Boxes opened from widget callbacks live in the fake-async zone, so
          // drive both real IO and fake microtasks until Hive finishes closing.
          var closed = false;
          Object? closeError;
          unawaited(
            Hive.close().then(
              (_) => closed = true,
              onError: (Object error) {
                closeError = error;
                closed = true;
              },
            ),
          );
          for (var i = 0; i < 250 && !closed; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(closed, isTrue, reason: 'Hive.close() did not finish');
          if (closeError != null) throw closeError!;
          await tester.runAsync(() => devDir.delete(recursive: true));
        });

        const txt = '第一章 开端\n正文内容。\n\n第二章 续篇\n更多内容。';
        final txtBytes = utf8.encode(txt);
        final imported = ImportedBookStore(
          rootDirectoryProvider: () async => devDir,
        );
        final target = await tester.runAsync(
          () => imported.importBytes(
            fileName: '星海漫游.txt',
            bytes: txtBytes,
            decodedText: txt,
            sourceByteLength: txtBytes.length,
          ),
        );
        expect(target, isNotNull);

        const oldId = 'local_1700000000_dead';
        final pendingStore = PendingLocalMarksStore();
        await tester.runAsync(
          () => pendingStore.putAll([
            PendingLocalBookMarks(
              sourceBookId: oldId,
              title: '星海漫游',
              format: 'txt',
              chapterCount: target!.chapters.length,
              bookmarks: [
                ReaderBookmark(
                  bookId: oldId,
                  chapterId: '$oldId:chapter:1',
                  title: '第二章 续篇',
                  text: '更多内容',
                  sourceOffset: 0,
                  createdAt: 900,
                ),
              ],
              paragraphs: const [],
              selections: const [],
              savedAt: 900,
            ),
          ]),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: LocalMarksRebindPage(
              pendingStore: pendingStore,
              importedBookStore: imported,
              bookmarkStore: bookmarks,
              underlineStore: underlines,
            ),
          ),
        );
        Future<void> pumpUntil(Finder finder) async {
          for (var i = 0; i < 200; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 16));
            if (finder.evaluate().isNotEmpty) return;
          }
          fail('pumpUntil timed out waiting for $finder');
        }

        await pumpUntil(find.byKey(const ValueKey('local-marks-bind-$oldId')));

        expect(find.text('星海漫游'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('local-marks-bind-$oldId')));
        await tester.pumpAndSettle();

        expect(find.text('选择目标本地书'), findsOneWidget);
        expect(find.text('推荐'), findsOneWidget);
        await tester.tap(find.text('星海漫游').last);
        await tester.pumpAndSettle();

        expect(find.text('确认绑定'), findsOneWidget);
        await tester.tap(find.text('确认绑定'));
        await pumpUntil(find.text('没有待绑定的本地书标记'));

        expect(find.text('没有待绑定的本地书标记'), findsOneWidget);
        final loaded = await tester.runAsync(
          () => bookmarks.loadBook(target!.id),
        );
        expect(loaded, hasLength(1));
        expect(loaded!.single.chapterId, target!.chapters[1].itemId);
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });
}
