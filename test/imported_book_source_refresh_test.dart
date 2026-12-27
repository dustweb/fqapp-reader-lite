import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/pending_local_marks_store.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/txt_text_pipeline.dart';
import 'package:fqapp/services/txt_toc_splitter.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late ImportedBookStore store;
  late String? token;
  late String name;
  late Uint8List bytes;
  late bool accessible;
  late bool retainable;
  late bool grantLimited;
  late List<String> calls;
  const initial = '第一章 出发\n这里有个错宇。\n\n第二章 抵达\n目的地。';
  const corrected = '第一章 出发\n这里有个错字。\n\n第二章 抵达\n目的地。';

  ImportedBookStore restart() =>
      ImportedBookStore(rootDirectoryProvider: () async => root);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('book-source-');
    ReaderStyleStore.instance.resetForTesting(
      supportDirectoryProvider: () async => root,
    );
    store = restart();
    name = '测试书.txt';
    bytes = utf8.encode(initial);
    token = 'grant-A';
    accessible = true;
    retainable = true;
    grantLimited = false;
    calls = [];
    PlatformChannels.invoke = (channel, method, arguments) async {
      if (channel != 'fqapp/local_books') return null;
      final requested = (arguments as Map?)?['token'];
      calls.add(requested == null ? method : '$method:$requested');
      final payload = {
        'name': name,
        'bytes': bytes,
        'byteLength': bytes.length,
      };
      switch (method) {
        case 'readPickedBook':
        case 'pickBookFile':
          return {
            ...payload,
            'sourceToken': ?token,
            if (grantLimited) 'sourceGrantLimit': true,
          };
        case 'retainPickedBook':
          return retainable;
        case 'confirmPickedBook':
        case 'releaseBookSource':
          return true;
        case 'readBookSource':
          if (!accessible) throw const FileSystemException('permission denied');
          if (arguments?['sha256'] == sha256.convert(bytes).toString()) {
            return null;
          }
          return payload;
      }
      return null;
    };
  });

  tearDown(() async {
    PlatformChannels.invoke = null;
    ReaderStyleStore.instance.resetForTesting();
    if (LibraryStore.instance.isInitialized) {
      await Hive.close();
      ReaderBookmarkStore.hiveReady = false;
      ReaderUnderlineStore.hiveReady = false;
      PendingLocalMarksStore.hiveReady = false;
    }
    await root.delete(recursive: true);
  });

  test(
    'batch import refreshes a same-length edit once after restart and preserves custom metadata',
    () async {
      final result = await store.importBatch(const [
        PickedBookDescriptor(
          token: 'grant-A',
          name: '测试书.txt',
          relativePath: '目录/测试书.txt',
        ),
      ]);
      final original = result.imported.single;
      expect(calls, [
        'readPickedBook:grant-A',
        'retainPickedBook:grant-A',
        'confirmPickedBook:grant-A',
        'releasePickedBooks',
      ]);
      final first = original.chapters.first.itemId;
      final cover = Uint8List.fromList([1, 2, 3]);
      await store.updateMetadata(
        original.id,
        title: '自定义书名',
        author: '作者',
        coverBytes: cover,
      );
      bytes = utf8.encode(corrected);
      expect(bytes.length, original.sourceByteLength);
      store = restart();
      calls.clear();
      expect((await store.books()).single.id, original.id);
      expect(await store.chapterText(original.id, first), contains('错宇'));
      expect(calls, isEmpty);
      var updates = 0;
      final opened = await Future.wait([
        for (var i = 0; i < 2; i++)
          store.bookForReading(
            original.id,
            onUpdated: (_) async {
              updates++;
            },
          ),
      ]);
      expect(calls, ['readBookSource:grant-A']);
      final updated = opened.first!;
      expect(updated.id, original.id);
      expect(
        updated.addedAt.millisecondsSinceEpoch,
        original.addedAt.millisecondsSinceEpoch,
      );
      expect(updated.title, '自定义书名');
      expect(updated.author, '作者');
      expect(await File(updated.coverPath!).readAsBytes(), cover);
      expect(updated.sourceSha256, sha256.convert(bytes).toString());
      expect(await store.chapterText(updated.id, first), contains('错字'));
      expect((await store.books()).length, 1);
      final marker = await File('${updated.directory}/unchanged').create();
      await store.bookForReading(
        updated.id,
        onUpdated: (_) async {
          updates++;
        },
      );
      expect(updates, 1);
      expect(await marker.exists(), isTrue);
      expect(await store.deleteBook(updated.id), isTrue);
      expect(calls.last, 'releaseBookSource:grant-A');
    },
  );

  test(
    'new chapters keep the previous chapter identifiers and invalidate the warm manifest',
    () async {
      final original = (await store.pickAndImport())!;
      final last = original.chapters.last.itemId;
      expect(await store.chapterText(original.id, last), contains('目的地'));
      bytes = utf8.encode('第一章 出发\n开头。\n\n第三章 插入\n插入段。\n\n第二章 抵达\n新的终点。');
      final updated = (await store.bookForReading(original.id))!;
      expect(updated.chapters, hasLength(3));
      expect(updated.chapters.last.itemId, last);
      expect(updated.chapters.map((c) => c.itemId).toSet(), hasLength(3));
      expect(await store.chapterText(original.id, last), contains('新的终点'));
    },
  );

  test(
    'offline, blank, corrupt and wrong-format sources leave the copy intact and retry later',
    () async {
      final original = (await store.pickAndImport())!;
      Future<void> expectSavedCopy() async {
        expect(
          (await store.bookForReading(original.id))!.sourceSha256,
          original.sourceSha256,
        );
        expect(await store.readTxtSource(original.id), contains('错宇'));
      }

      accessible = false;
      await expectSavedCopy();
      accessible = true;
      for (final invalid in [
        Uint8List(0),
        utf8.encode('  \n'),
        Uint8List.fromList([0xff]),
      ]) {
        bytes = invalid;
        await expectSavedCopy();
      }
      bytes = utf8.encode(corrected);
      name = '测试书.pdf';
      await expectSavedCopy();
      name = '测试书.txt';
      await store.bookForReading(original.id);
      expect(await store.readTxtSource(original.id), contains('错字'));
    },
  );

  test(
    'temporary access and old imports stay private until explicitly linked',
    () async {
      token = null;
      final original = (await store.pickAndImport())!;
      bytes = utf8.encode(corrected);
      calls.clear();
      await store.bookForReading(original.id);
      expect(calls, isEmpty);
      Future<ImportedBook?> link(bool ok) => store.linkOriginalFile(
        original.id,
        confirm: (file) async {
          expect(file, name);
          return ok;
        },
      );
      await expectLater(link(true), throwsFormatException);
      token = 'grant-A';
      expect(await link(false), isNull);
      expect(await store.readTxtSource(original.id), contains('错宇'));
      expect((await link(true))!.id, original.id);
      expect(await store.readTxtSource(original.id), contains('错字'));
      token = 'grant-B';
      bytes = utf8.encode(initial);
      retainable = false;
      await expectLater(link(true), throwsFormatException);
      expect(await store.readTxtSource(original.id), contains('错字'));
      expect(calls, isNot(contains('releaseBookSource:grant-A')));
      retainable = true;
      await link(true);
      expect(calls.sublist(calls.length - 4), [
        'retainPickedBook:grant-B',
        'releaseBookSource:grant-A',
        'confirmPickedBook:grant-B',
        'releasePickedBooks',
      ]);
      await restart().bookForReading(original.id);
      expect(calls.last, 'readBookSource:grant-B');
    },
  );

  test(
    'manual TXT encoding and a resplit rule survive the next save',
    () async {
      const text = '==甲==\n甲段。\n==乙==\n乙段。';
      const pattern = r'^==.+==$';
      bytes = encodeTxtText(text, TxtEncoding.gbk);
      final original = (await store.pickAndImport(
        selectTxtEncoding: (_) async => TxtEncoding.gbk,
      ))!;
      await store.replaceTxtChapters(
        bookId: original.id,
        normalizedSource: text,
        split: await TxtTocSplitter.splitInIsolate(
          text,
          customPattern: pattern,
        ),
      );
      bytes = encodeTxtText(text.replaceFirst('甲段', '新段'), TxtEncoding.gbk);
      final updated = (await restart().bookForReading(original.id))!;
      expect(updated.chapters, hasLength(2));
      expect(updated.tocRulePattern, pattern);
      expect(await store.readTxtSource(original.id), contains('新段'));
    },
  );

  test(
    'grant limit reports offline copies and explains a failed link',
    () async {
      grantLimited = true;
      token = null;
      final result = await store.importBatch(const [
        PickedBookDescriptor(
          token: 'copy',
          name: '测试书.txt',
          relativePath: '测试书.txt',
        ),
      ]);
      expect(result.grantLimitedCopies, ['测试书.txt']);
      final id = result.imported.single.id;
      bytes = utf8.encode(corrected);
      await expectLater(
        store.linkOriginalFile(id, confirm: (_) async => true),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            contains('授权名额不足'),
          ),
        ),
      );
      await restart().bookForReading(id);
      expect(await store.readTxtSource(id), contains('错宇'));
      expect(calls, isNot(contains('retainPickedBook:copy')));
    },
  );

  for (final encoding in [TxtEncoding.utf16Le, TxtEncoding.utf16Be]) {
    test('a $encoding BOM does not override later BOM-less UTF-8', () async {
      bytes = encodeTxtText('原版', encoding);
      final original = (await store.pickAndImport())!;
      expect(original.txtEncoding, encoding);
      bytes = utf8.encode('你好');
      await restart().bookForReading(original.id);
      final updated = (await restart().book(original.id))!;
      expect(updated.sourceSha256, sha256.convert(bytes).toString());
      expect(await restart().readTxtSource(original.id), '你好');
    });
  }

  test('an explicit BOM-less UTF-16 choice persists across refresh', () async {
    Uint8List encode(String text) =>
        encodeTxtText(text, TxtEncoding.utf16Le).sublist(2);
    bytes = encode('错宇');
    final original = (await store.pickAndImport(
      selectTxtEncoding: (_) async => TxtEncoding.utf16Le,
    ))!;
    expect(original.txtEncoding, TxtEncoding.utf16Le);
    bytes = encode('错字');
    await restart().bookForReading(original.id);
    expect(await restart().readTxtSource(original.id), '错字');
  });

  test('a new BOM supersedes an earlier explicit encoding on reopen', () async {
    bytes = encodeTxtText('好', TxtEncoding.gbk);
    final original = (await store.pickAndImport(
      selectTxtEncoding: (_) async => TxtEncoding.gbk,
    ))!;
    for (final encoding in [
      TxtEncoding.utf8Bom,
      TxtEncoding.utf16Le,
      TxtEncoding.utf16Be,
    ]) {
      bytes = encodeTxtText('你', encoding);
      final updated = await restart().bookForReading(original.id);
      expect(updated!.txtEncoding, encoding);
      expect((await restart().book(original.id))!.txtEncoding, encoding);
      expect(await store.readTxtSource(original.id), '你');
    }
  });

  test(
    'refresh probes the staged PDF and closes it even after a render error',
    () async {
      name = '书.pdf';
      bytes = utf8.encode(
        '%PDF-1.4\n1 0 obj\n<< /Type /Pages /Count 1 >>\nendobj\n%%EOF',
      );
      final original = (await store.pickAndImport())!;
      final saved = bytes;
      bytes = utf8.encode(
        '%PDF-1.5\n1 0 obj\n<< /Type /Pages /Count 1 >>\nendobj',
      );
      final renderer = <String>[];
      var corrupt = true;
      const channel = MethodChannel('fqapp/pdf_renderer');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        renderer.add(call.method);
        final path = (call.arguments as Map)['path'] as String;
        expect(path, contains('.tmp.'));
        expect(await File(path).readAsBytes(), bytes);
        if (call.method == 'closePdf') return null;
        if (corrupt) throw PlatformException(code: 'invalid_pdf');
        return {'bytes': Uint8List(4), 'width': 1, 'height': 1, 'pageCount': 1};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final fallback = await store.bookForReading(original.id);
      expect(fallback!.sourceSha256, original.sourceSha256);
      expect(
        await (await store.pdfSourceFile(original.id))!.readAsBytes(),
        saved,
      );
      expect(renderer, ['renderPage', 'closePdf']);
      corrupt = false;
      final valid = bytes;
      bytes = utf8.encode(
        '%PDF-1.5\n1 0 obj\n<< /Type /Pages /Count 20001 >>\nendobj\n%%EOF',
      );
      expect(
        (await store.bookForReading(original.id))!.sourceSha256,
        original.sourceSha256,
      );
      expect(renderer, ['renderPage', 'closePdf']);
      bytes = valid;
      bytes = utf8.encode('${utf8.decode(bytes)}\n%%EOF');
      await store.bookForReading(original.id);
      expect(
        await (await store.pdfSourceFile(original.id))!.readAsBytes(),
        bytes,
      );
      expect(renderer, ['renderPage', 'closePdf', 'renderPage', 'closePdf']);
    },
  );

  test('recovery only deletes abandoned staging directories', () async {
    final original = (await store.pickAndImport())!;
    final parent = Directory(original.directory).parent.path;
    final abandoned = await Directory(
      '$parent/.${original.id}.tmp.Abc123',
    ).create();
    final unrelated = await Directory('$parent/.other.tmp.Abc123').create();
    final similar = await Directory(
      '$parent/.${original.id}.tmp.dir.extra',
    ).create();
    final revised = await restart().book(original.id);
    expect(revised?.sourceSha256, original.sourceSha256);
    expect(await abandoned.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
    expect(await similar.exists(), isTrue);
  });

  test('linking a UTF-8 file replaces a previous GBK choice', () async {
    bytes = encodeTxtText(initial, TxtEncoding.gbk);
    final original = (await store.pickAndImport(
      selectTxtEncoding: (_) async => TxtEncoding.gbk,
    ))!;
    token = 'grant-B';
    bytes = utf8.encode(corrected);
    final linked = await store.linkOriginalFile(
      original.id,
      confirm: (_) async => true,
    );
    expect(linked!.id, original.id);
    expect(await store.readTxtSource(original.id), contains('错字'));
    bytes = utf8.encode(corrected.replaceFirst('错字', '修订'));
    await restart().bookForReading(original.id);
    expect(await store.readTxtSource(original.id), contains('修订'));
  });

  test(
    'reapplies local paragraph edits without hiding external changes',
    () async {
      bytes = utf8.encode('第一章 甲\n有错别宇。\n旧段落。\n第二章 乙\n后文。');
      final book = (await store.pickAndImport())!;
      final chapter = book.chapters.first.itemId;
      final styles = ReaderStyleStore.instance;
      final raw = await store.chapterText(book.id, chapter);
      final edit = ChapterContent.fromPlainText(
        raw.replaceFirst('错别宇', '错别字'),
      ).toCacheText();
      await styles.updateBook(book.id, {
        'chapterContentEdits': {chapter: edit},
      });
      bytes = utf8.encode('第一章 甲\n新增内容。\n有错别宇。\n来自文件的修改。\n第二章 乙\n后文。');
      await store.bookForReading(book.id);
      await styles.reload();
      final merged = ChapterContent.fromCacheText(
        styles.chapterContentEdit(book.id, chapter)!,
      );
      expect(
        merged.blocks.map((b) => b.readerText),
        containsAllInOrder(['新增内容。', '有错别字。', '来自文件的修改。']),
      );
      bytes = utf8.encode('第一章 甲\n新增内容。\n完全不同的修改。\n来自文件的修改。\n第二章 乙\n后文。');
      final saved = (await store.book(book.id))!;
      expect(
        (await store.bookForReading(book.id))!.sourceSha256,
        saved.sourceSha256,
      );
      var conflicts = 0;
      final updated = await store.bookForReading(
        book.id,
        confirmEditConflicts: (count) async {
          conflicts = count;
          return true;
        },
      );
      expect(conflicts, 1);
      expect(updated!.sourceSha256, sha256.convert(bytes).toString());
      expect(styles.chapterContentEdit(book.id, chapter), isNull);
      expect(await store.chapterText(book.id, chapter), contains('完全不同的修改'));
    },
  );

  for (final external in ['X\nB\nA', 'Y\nB\nX']) {
    test(
      'matching text across another paragraph is ambiguous ($external)',
      () async {
        bytes = utf8.encode('A\nB\nC');
        final original = (await store.pickAndImport())!;
        final key = original.chapters.first.itemId;
        final styles = ReaderStyleStore.instance;
        await styles.updateBook(original.id, {
          'chapterContentEdits': {key: 'X\nB\nC'},
        });
        bytes = utf8.encode(external);
        var conflicts = 0;
        final retained = await restart().bookForReading(
          original.id,
          confirmEditConflicts: (count) async {
            conflicts = count;
            return false;
          },
        );
        expect(conflicts, 1);
        expect(retained!.sourceSha256, original.sourceSha256);
        await styles.reload();
        expect(styles.chapterContentEdit(original.id, key), 'X\nB\nC');
        await restart().bookForReading(
          original.id,
          confirmEditConflicts: (_) async => true,
        );
        expect(styles.chapterContentEdit(original.id, key), isNull);
        expect(await store.readTxtSource(original.id), external);
      },
    );
  }

  test('a renamed chapter keeps bookmarks and history after restart', () async {
    Hive.init(root.path);
    final library = LibraryStore.instance;
    await library.init();
    final original = (await store.pickAndImport())!;
    final id = original.id;
    final key = original.chapters.first.itemId;
    final offset = initial.indexOf('这里');
    const heading = '第一章 启程出发';
    final revised = initial.replaceFirst('第一章 出发', heading);
    final marks = ReaderBookmarkStore.instance;
    for (final custom in [false, true]) {
      await marks.add(
        ReaderBookmark(
          bookId: id,
          chapterId: key,
          title: custom ? '自定义' : '第一章 出发',
          text: '这里',
          note: '记号',
          createdAt: 123,
          sourceOffset: offset + (custom ? 1 : 0),
        ),
      );
    }
    await library.addHistory({
      'id': id,
      'kind': 'book',
      'chapterId': key,
      'chapterTitle': '第一章 出发',
      'episode': 0,
      'textOffset': offset,
      'time': 123,
    });
    bytes = utf8.encode(revised);
    await restart().bookForReading(id);
    final updated = (await restart().book(id))!;
    expect(updated.chapters.first.itemId, key);
    expect(updated.chapters.first.title, heading);
    expect(await restart().chapterText(id, key), contains('这里'));
    final shifted = revised.indexOf('这里');
    expect(
      (await marks.loadBook(
        id,
      )).map((m) => (m.chapterId, m.title, m.sourceOffset)),
      unorderedEquals([(key, heading, shifted), (key, '自定义', shifted + 1)]),
    );
    final history = (await library.historyEntry(id))!;
    expect(history['chapterId'], key);
    expect(history['textOffset'], shifted);
    expect(history['chapterTitle'], heading);
  });

  test('duplicate bodies cannot transfer an ID after a rename', () async {
    bytes = utf8.encode('第一章 甲\n正文。\n第二章 乙\n正文。');
    final original = (await store.pickAndImport())!;
    final oldIds = original.chapters.map((c) => c.itemId).toSet();
    bytes = utf8.encode('第一章 丙\n正文。\n第二章 丁\n正文。');
    final next = (await restart().bookForReading(original.id))!;
    expect(next.chapters.any((c) => oldIds.contains(c.itemId)), isFalse);
  });

  test(
    'replacement and duplicate titles never inherit a positional ID',
    () async {
      final original = (await store.pickAndImport())!;
      bytes = utf8.encode('第三章 取代\n完全不同的正文。\n第二章 抵达\n目的地。');
      final replaced = (await store.bookForReading(original.id))!;
      expect(
        replaced.chapters.first.itemId,
        isNot(original.chapters.first.itemId),
      );
      final destination = original.chapters.last.itemId;
      bytes = utf8.encode('第二章 抵达\n新目的地。\n第二章 抵达\n目的地。');
      final repeated = (await store.bookForReading(original.id))!;
      expect(repeated.chapters, hasLength(2));
      expect(repeated.chapters.first.itemId, isNot(destination));
      expect(repeated.chapters.last.itemId, destination);
      bytes = utf8.encode('第二章 抵达\n目的地。\n第二章 抵达\n目的地。');
      final ambiguous = (await store.bookForReading(original.id))!;
      expect(
        ambiguous.chapters.map((c) => c.itemId),
        isNot(contains(destination)),
      );
      expect(ambiguous.chapters.map((c) => c.itemId).toSet(), hasLength(2));
    },
  );

  test(
    'inserted paragraphs relocate history, bookmarks and overlapping underline keys',
    () async {
      Hive.init(root.path);
      final library = LibraryStore.instance;
      await library.init();
      const heading = '第一章 出发';
      const body = '一段文字。\n二段文字。\n三段文字。';
      const inserted = '新增段落。\n';
      const original = '$heading\n$body';
      bytes = utf8.encode('$original\n第二章 抵达\n目的地。');
      final book = (await store.pickAndImport())!;
      final id = book.id;
      final key = book.chapters.first.itemId;
      final offset = original.indexOf('二段');
      final marks = ReaderBookmarkStore.instance;
      final lines = ReaderUnderlineStore.instance;
      await marks.add(
        ReaderBookmark(
          bookId: id,
          chapterId: key,
          title: heading,
          sourceOffset: offset,
          text: '二段文字。',
          note: '书签笔记',
          createdAt: 1234,
        ),
      );
      for (var i = 0; i < 2; i++) {
        await lines.add(
          ReaderUnderline(
            bookId: id,
            chapterId: key,
            blockIndex: i,
            text: body.split('\n')[i],
            note: '整段$i',
            createdAt: 1234 + i,
          ),
        );
      }
      await lines.addRange(
        ReaderRangeUnderline(
          bookId: id,
          chapterId: key,
          start: offset,
          end: offset + 3,
          text: '二段文',
          color: 0xff335577,
          note: '部分笔记',
          createdAt: 3456,
        ),
      );
      bytes = utf8.encode(
        '第三章 插入\n开场。\n$heading\n$inserted$body\n第二章 抵达\n目的地。',
      );
      final updated = await restart().bookForReading(
        id,
        beforeMigrate: (bookId) async {
          await library.addHistory({
            'id': bookId,
            'kind': 'book',
            'title': book.title,
            'bookId': bookId,
            'chapterId': key,
            'episode': 0,
            'chapterCount': 2,
            'textOffset': offset,
            'sourceTextLength': original.length,
            'positionVersion': 2,
            'time': 123456,
          });
        },
      );
      expect(updated!.chapters, hasLength(3));
      final shifted = offset + inserted.length;
      final history = (await library.historyEntry(id))!;
      expect(history['chapterId'], key);
      expect(history['episode'], 1);
      expect(history['textOffset'], shifted);
      expect(history['sourceTextLength'], original.length + inserted.length);
      expect(history['time'], 123456);
      final mark = (await marks.loadBook(id)).single;
      expect(mark.chapterId, key);
      expect(mark.sourceOffset, shifted);
      expect(mark.note, '书签笔记');
      final ranges = (await lines.loadBookRanges(id)).single;
      expect(
        (ranges.chapterId, ranges.start, ranges.end),
        (key, shifted, shifted + 3),
      );
      expect(ranges.note, '部分笔记');
      expect(ranges.color, 0xff335577);
      expect(
        (await lines.loadBook(
          id,
        )).map((l) => (l.chapterId, l.blockIndex, l.note)),
        unorderedEquals([(key, 1, '整段0'), (key, 2, '整段1')]),
      );
    },
  );

  test('段前插入和后文改字同时发生，书签与进度仍指向原段', () async {
    Hive.init(root.path);
    final library = LibraryStore.instance;
    await library.init();
    const heading = '第一章 出发';
    const body = '这是原来的一段内容。';
    const old = '$heading\n$body\n另有错宇。\n第二章 抵达\n目的地。';
    const revised = '$heading\n新增段落。\n$body\n另有错字。\n第二章 抵达\n目的地。';
    bytes = utf8.encode(old);
    final book = (await store.pickAndImport())!;
    final id = book.id;
    final key = book.chapters.first.itemId;
    final offset = old.indexOf(body);
    final marks = ReaderBookmarkStore.instance;
    await marks.add(
      ReaderBookmark(
        bookId: id,
        chapterId: key,
        title: heading,
        sourceOffset: offset,
        text: body,
        note: '段首',
        createdAt: 123,
      ),
    );
    await library.addHistory({
      'id': id,
      'kind': 'book',
      'chapterId': key,
      'episode': 0,
      'textOffset': offset,
      'positionVersion': 2,
      'time': 123,
    });
    bytes = utf8.encode(revised);
    await restart().bookForReading(id);
    final expected = revised.indexOf(body);
    final moved = (await marks.loadBook(id)).single;
    expect(moved.sourceOffset, expected);
    expect(moved.note, '段首');
    expect((await library.historyEntry(id))!['textOffset'], expected);
  });

  test(
    'deleting a repeated paragraph never moves its note onto the other copy',
    () async {
      Hive.init(root.path);
      await LibraryStore.instance.init();
      const heading = '第一章 出发';
      const repeated = '相同的段落。';
      bytes = utf8.encode(
        '$heading\n$repeated\n中间一段。\n$repeated\n第二章 抵达\n目的地。',
      );
      final book = (await store.pickAndImport())!;
      final chapterId = book.chapters.first.itemId;
      final lines = ReaderUnderlineStore.instance;
      await lines.add(
        ReaderUnderline(
          bookId: book.id,
          chapterId: chapterId,
          blockIndex: 0,
          text: repeated,
          note: '只属于第一段',
        ),
      );
      bytes = utf8.encode('$heading\n中间一段。\n$repeated\n第二章 抵达\n目的地。');
      final updated = (await store.bookForReading(book.id))!;
      expect(updated.sourceSha256, isNot(book.sourceSha256));
      expect(updated.chapters.first.itemId, chapterId);
      final kept = (await lines.loadBook(book.id)).single;
      expect(kept.chapterId, isNot(chapterId));
      expect(kept.note, '只属于第一段');
    },
  );

  test(
    'a correction also made in the source survives an inserted paragraph without prompting',
    () async {
      final original = (await store.pickAndImport())!;
      final key = original.chapters.first.itemId;
      final styles = ReaderStyleStore.instance;
      final old = await store.chapterText(original.id, key);
      await styles.updateBook(original.id, {
        'chapterContentEdits': {key: old.replaceFirst('错宇', '错字')},
      });
      bytes = utf8.encode(corrected.replaceFirst('这里', '新段。\n这里'));
      final updated = await store.bookForReading(original.id);
      expect(updated!.sourceSha256, sha256.convert(bytes).toString());
      expect(styles.chapterContentEdit(original.id, key), isNull);
      expect(await store.chapterText(original.id, key), contains('错字'));
    },
  );

  test(
    'restart finishes a partial migration without repeating completed writes',
    () async {
      Hive.init(root.path);
      final library = LibraryStore.instance;
      await library.init();
      final original = (await store.pickAndImport())!;
      final id = original.id;
      final key = original.chapters.first.itemId;
      final offset = initial.indexOf('这里');
      final history = {
        'id': id,
        'kind': 'book',
        'chapterId': key,
        'episode': 0,
        'textOffset': offset,
        'time': 123,
      };
      await library.addHistory(history);
      final styles = ReaderStyleStore.instance;
      final raw = await store.chapterText(id, key);
      final edits = {
        'chapterContentEdits': {key: raw.replaceFirst('错宇', '错字')},
      };
      await styles.updateBook(id, edits);
      final marks = ReaderBookmarkStore.instance;
      final mark = ReaderBookmark(
        bookId: id,
        chapterId: key,
        title: '第一章 出发',
        sourceOffset: offset,
        text: '这里',
        note: '记号',
        createdAt: 123,
      );
      await marks.add(mark);
      final journal = File('${original.directory}/migration.json');
      final backup = Directory('${journal.parent.parent.path}/.$id.bak');
      String? savedJournal;
      void capture() {
        savedJournal ??= journal.readAsStringSync();
      }

      marks.changes.addListener(capture);
      const inserted = '新段落。\n';
      bytes = utf8.encode(initial.replaceFirst('这里', '$inserted这里'));
      String? playingVersion;
      try {
        await store.bookForReading(
          id,
          beforeMigrate: (_) async {
            playingVersion = (await store.book(id))?.sourceSha256;
          },
        );
      } finally {
        marks.changes.removeListener(capture);
      }
      expect(playingVersion, original.sourceSha256);
      expect(savedJournal, isNotNull);
      expect(await journal.exists(), isFalse);

      // Recreate a kill after writing the destination bookmark but before
      // deleting its old key, merging edits or advancing the resume position.
      await marks.add(mark);
      await styles.updateBook(id, edits);
      await library.addHistory(history);
      await backup.create();
      await journal.writeAsString(savedJournal!, flush: true);
      await styles.reload();
      final reboot = restart();
      ReaderBookmarkStore.hiveReady = false;
      try {
        expect(await reboot.book(id), isNull);
        expect(await journal.exists(), isTrue);
        expect(await backup.exists(), isTrue);
      } finally {
        ReaderBookmarkStore.hiveReady = true;
      }
      final records = await Future.wait([reboot.book(id), reboot.book(id)]);
      expect(
        records.map((b) => b?.sourceSha256),
        everyElement(sha256.convert(bytes).toString()),
      );
      await styles.reload();
      final merged = styles.chapterContentEdit(id, key)!;
      expect(merged, contains('新段落。'));
      expect(merged, contains('错字'));
      expect(
        (await marks.loadBook(id)).single.sourceOffset,
        offset + inserted.length,
      );
      expect(
        (await library.historyEntry(id))!['textOffset'],
        offset + inserted.length,
      );
      expect(await journal.exists(), isFalse);
      expect(await backup.exists(), isFalse);

      // A later restart with an uncleared journal must respect newer writes.
      await backup.create();
      await journal.writeAsString(savedJournal!, flush: true);
      await library.addHistory({...history, 'time': 456});
      await styles.updateBook(id, {
        'chapterContentEdits': {key: '再次校对'},
      });
      final moved = (await marks.loadBook(id)).single;
      await marks.add(
        ReaderBookmark.fromMap({...moved.toMap(), 'note': '新笔记'})!,
      );
      await restart().book(id);
      await styles.reload();
      expect((await library.historyEntry(id))!['time'], 456);
      expect(styles.chapterContentEdit(id, key), '再次校对');
      expect((await marks.loadBook(id)).single.note, '新笔记');
      expect(await journal.exists(), isFalse);
      expect(await backup.exists(), isFalse);
    },
  );

  test(
    'a newer history write rolls back moved marks and the staged book',
    () async {
      Hive.init(root.path);
      final library = LibraryStore.instance;
      await library.init();
      final book = (await store.pickAndImport())!;
      final id = book.id;
      final chapter = book.chapters.first.itemId;
      final offset = initial.indexOf('这里');
      final snapshot = {
        'id': id,
        'kind': 'book',
        'chapterId': chapter,
        'episode': 0,
        'textOffset': offset,
        'time': 123,
      };
      await library.addHistory(snapshot);
      final marks = ReaderBookmarkStore.instance;
      await marks.add(
        ReaderBookmark(
          bookId: id,
          chapterId: chapter,
          title: '第一章 出发',
          sourceOffset: offset,
          text: '这里',
          note: '记号',
          createdAt: 123,
        ),
      );
      Future<void>? write;
      void onMove() {
        write ??= library.addHistory({
          ...snapshot,
          'textOffset': offset + 1,
          'time': 456,
        });
      }

      marks.changes.addListener(onMove);
      try {
        bytes = utf8.encode(initial.replaceFirst('这里', '新增段落。\n这里'));
        final result = await store.bookForReading(id);
        expect(write, isNotNull);
        await write;
        expect(result!.sourceSha256, book.sourceSha256);
        expect((await restart().book(id))!.sourceSha256, book.sourceSha256);
        expect((await marks.loadBook(id)).single.sourceOffset, offset);
        expect((await library.historyEntry(id))!['time'], 456);
      } finally {
        marks.changes.removeListener(onMove);
      }
    },
  );

  test('a failed migration rolls back the copy and a pending grant', () async {
    final original = (await store.pickAndImport())!;
    bytes = utf8.encode(corrected);
    token = 'grant-B';
    await expectLater(
      store.linkOriginalFile(
        original.id,
        confirm: (_) async => true,
        beforeMigrate: (_) async => throw StateError('cannot stop playback'),
      ),
      throwsStateError,
    );
    expect(
      (await restart().book(original.id))!.sourceSha256,
      original.sourceSha256,
    );
    expect(await store.readTxtSource(original.id), contains('错宇'));
    expect(calls, contains('releaseBookSource:grant-B'));
    expect(calls, isNot(contains('releaseBookSource:grant-A')));
    expect(calls, isNot(contains('confirmPickedBook:grant-B')));
  });

  test('EPUB rebuilds the publication and rejects a broken archive', () async {
    name = '图文.epub';
    bytes = await File('test/fixtures/structured_blocks.epub').readAsBytes();
    final original = (await store.pickAndImport())!;
    final archive = Archive();
    for (final entry in ZipDecoder().decodeBytes(bytes)) {
      archive.addFile(
        entry.name == 'OEBPS/chapter.xhtml'
            ? ArchiveFile.string(
                entry.name,
                '<html><body><h1>新标题</h1><p>更正的段落</p></body></html>',
              )
            : entry,
      );
    }
    bytes = Uint8List.fromList(ZipEncoder().encode(archive));
    final updated = (await store.bookForReading(original.id))!;
    expect(updated.sourceSha256, sha256.convert(bytes).toString());
    bytes = utf8.encode('not a valid archive');
    await store.bookForReading(original.id);
    expect(
      await store.chapterText(original.id, updated.chapters.single.itemId),
      contains('更正的段落'),
    );
    expect(await File('${original.directory}/source.epub').exists(), isTrue);
  });

  test(
    'a restart between directory renames recovers the last readable copy',
    () async {
      final original = (await store.pickAndImport())!;
      final dir = Directory(original.directory);
      await dir.rename('${dir.parent.path}/.${original.id}.bak');
      expect(await restart().readTxtSource(original.id), contains('错宇'));
    },
  );
}
