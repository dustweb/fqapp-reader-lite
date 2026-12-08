import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/reader_marks_backup.dart';
import 'package:fqapp/services/library_backup_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:hive_ce/hive.dart';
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
);
const _selection = ReaderRangeUnderline(
  bookId: 'shuqi:456',
  chapterId: 'chapter',
  start: 8,
  end: 14,
  text: '选区划线',
  createdAt: 125,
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
      expect(
        (restored.selections.single.start, restored.selections.single.end),
        (8, 14),
      );
    },
  );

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

  group('isolated stores', () {
    late Directory directory;
    final bookmarks = ReaderBookmarkStore.instance;
    final underlines = ReaderUnderlineStore.instance;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      directory = await Directory.systemTemp.createTemp(
        'fqapp-reader-marks-backup-',
      );
      Hive.init(directory.path);
      ReaderBookmarkStore.hiveReady = true;
      ReaderUnderlineStore.hiveReady = true;
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
    });

    tearDown(() async {
      ReaderBookmarkStore.hiveReady = false;
      ReaderUnderlineStore.hiveReady = false;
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
  });
}
