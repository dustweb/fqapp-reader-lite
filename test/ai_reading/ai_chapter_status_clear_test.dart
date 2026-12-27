import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/ai_reading/ai_book_proofread.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/local_txt_resplitter.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';

import '../support/fakes.dart';
import '../support/secure_key_storage_mock.dart';
import '../support/temp_dir.dart';

AiFormalCacheEntry _formalEntry({
  required String bookId,
  required String hash,
}) => AiFormalCacheEntry(
  bookId: bookId,
  canonicalHash: hash,
  canonicalVersion: 1,
  activeRunId: 'run-old',
  edits: const [],
  status: 'success_empty',
  generation: 1,
  updatedAt: DateTime(2026, 12, 22),
  sourceUtf16Length: 10,
  paragraphBoundaryFingerprint: 'fp-old',
  integrityHash: aiIntegrityHash(jsonEncode(const <Object?>[])),
  cacheEpoch: AiStore.instance.formalEpoch,
  bookEpoch: AiStore.instance.bookEpoch(bookId),
  hashEpoch: AiStore.instance.hashEpoch(bookId, hash),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDir;
  late Directory booksDir;
  late ImportedBookStore bookStore;

  setUpAll(() async {
    mockSecureKeyStorage();
    hiveDir = await Directory.systemTemp.createTemp('ai-status-clear-');
    Hive.init('${hiveDir.path}${Platform.pathSeparator}hive');
    await AiStore.instance.init();
    expect(
      AiStore.instance.isAvailable,
      isTrue,
      reason: AiStore.instance.status,
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PlatformChannels.invoke = null;
    booksDir = await Directory.systemTemp.createTemp('ai-resplit-books-');
    bookStore = ImportedBookStore(rootDirectoryProvider: () async => booksDir);
    for (final boxName in [
      AiStore.chapterStatusBoxName,
      AiStore.formalBoxName,
      AiStore.feedbackBoxName,
      AiStore.pendingBoxName,
    ]) {
      await Hive.box<dynamic>(boxName).clear();
    }
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    ReaderStyleStore.instance.resetForTesting(
      supportDirectoryProvider: () async => Directory('${hiveDir.path}/styles'),
      preferencesProvider: () async => SharedPreferences.getInstance(),
    );
  });

  tearDown(() async {
    AiBookProofread.resetShared();
    await ReaderStyleStore.instance.drainWritesForTesting();
    ReaderStyleStore.instance.resetForTesting();
    await deleteTempDir(booksDir);
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await deleteTempDir(hiveDir);
  });

  test('clearChapterStatuses 只删除目标书的全部章节状态', () async {
    const bookId = 'local_100_a';
    const otherBookId = 'local_200_b';
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: bookId,
        chapterId: '$bookId:chapter:0',
        chapterVersion: '',
        state: AiChapterCheckState.checked,
        canonicalHash: 'old-hash',
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: bookId,
        chapterId: '$bookId:chapter:1',
        chapterVersion: '',
        state: AiChapterCheckState.failed,
        canonicalHash: 'old-hash',
        errorCode: 'HTTP_500',
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: otherBookId,
        chapterId: '$otherBookId:chapter:0',
        chapterVersion: '',
        state: AiChapterCheckState.checked,
        canonicalHash: 'other-hash',
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putFormal(
      _formalEntry(bookId: bookId, hash: 'old-hash'),
    );
    await AiStore.instance.putAggregate(
      AiFeedbackAggregate(
        bookId: bookId,
        chapterId: '$bookId:chapter:0',
        canonicalVersion: 1,
        canonicalHash: 'old-hash',
        aggregateRevision: 1,
        cases: const [],
        protections: const [],
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putPending(
      AiPendingBinding(
        id: 'pending-old',
        sourceBookId: bookId,
        sourceChapterId: '$bookId:chapter:0',
        title: '旧章节',
        canonicalHash: 'old-hash',
        canonicalVersion: 1,
        behaviorPrompt: '保留旧提示词',
        createdAt: DateTime(2026, 12, 22),
      ),
    );

    await AiStore.instance.clearChapterStatuses(bookId);

    expect(await AiStore.instance.chapterStatuses(bookId), isEmpty);
    expect(
      (await AiStore.instance.chapterStatuses(otherBookId)).single.state,
      AiChapterCheckState.checked,
    );
    expect(await AiStore.instance.formal(bookId, 'old-hash'), isNotNull);
    expect(
      await AiStore.instance.aggregate(
        bookId: bookId,
        chapterId: '$bookId:chapter:0',
        canonicalVersion: 1,
        canonicalHash: 'old-hash',
      ),
      isNotNull,
    );
    expect(await AiStore.instance.pendingBindings(), hasLength(1));
  });

  test('clearChapterStatus 只删除指定章节的校对状态', () async {
    const bookId = 'local_101_a';
    const chapter0 = '$bookId:chapter:0';
    const chapter1 = '$bookId:chapter:1';
    const otherBookId = 'local_201_b';
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: bookId,
        chapterId: chapter0,
        chapterVersion: '',
        state: AiChapterCheckState.checked,
        canonicalHash: 'old-hash',
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: bookId,
        chapterId: chapter1,
        chapterVersion: '',
        state: AiChapterCheckState.failed,
        canonicalHash: 'old-hash',
        errorCode: 'TIMEOUT',
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: otherBookId,
        chapterId: '$otherBookId:chapter:0',
        chapterVersion: '',
        state: AiChapterCheckState.checked,
        canonicalHash: 'other-hash',
        updatedAt: DateTime(2026, 12, 22),
      ),
    );

    await AiReadingController.instance.clearChapterStatus(
      bookId,
      chapter0,
      notify: false,
    );

    final remaining = await AiStore.instance.chapterStatuses(bookId);
    expect(remaining.map((status) => status.chapterId), [chapter1]);
    expect(remaining.single.state, AiChapterCheckState.failed);
    expect(
      (await AiStore.instance.chapterStatuses(otherBookId)).single.state,
      AiChapterCheckState.checked,
    );
  });

  test('TXT 重切清空旧校对状态与共享结果，保留正式缓存和其他书状态', () async {
    const rawTxt = '''
=== 第一节 ===
旧正文第一段。

=== 第二节 ===
旧正文第二段。
''';
    final book = await bookStore.importBytes(
      fileName: '重切状态测试.txt',
      bytes: Uint8List.fromList(utf8.encode(rawTxt)),
    );
    final oldChapterId = book.chapters.first.itemId;
    const oldHash = 'old-canonical-hash';
    const otherBookId = 'local_999_other';
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: book.id,
        chapterId: oldChapterId,
        chapterVersion: '',
        state: AiChapterCheckState.checked,
        canonicalHash: oldHash,
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: book.id,
        chapterId: '${book.id}:chapter:1',
        chapterVersion: '',
        state: AiChapterCheckState.failed,
        canonicalHash: oldHash,
        errorCode: 'HTTP_500',
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putChapterStatus(
      AiChapterCheckStatus(
        bookId: otherBookId,
        chapterId: '$otherBookId:chapter:0',
        chapterVersion: '',
        state: AiChapterCheckState.checked,
        canonicalHash: 'other-hash',
        updatedAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putFormal(
      _formalEntry(bookId: book.id, hash: oldHash),
    );

    final existingRunner = AiBookProofread.shared(
      bookId: book.id,
      chapters: book.chapters,
      loader: (_) async => '旧正文',
    );
    existingRunner.restoreCached({oldChapterId});
    expect(existingRunner.entries, isNotEmpty);

    final res = await LocalTxtResplitter.resplit(
      bookId: book.id,
      customPattern: r'^===.+===$',
      bookStore: bookStore,
      readerStore: MemoryReaderStore(),
      bookmarkStore: ReaderBookmarkStore(),
      underlineStore: ReaderUnderlineStore(),
    );

    expect(res.book.id, book.id);
    expect(res.book.chapters, hasLength(2));
    expect(res.book.chapters.first.itemId, oldChapterId);

    expect(await AiStore.instance.chapterStatuses(book.id), isEmpty);
    final prior = await loadAiProofreadPriorHistory(book.id);
    expect(prior.cachedChapterIds, isEmpty);
    expect(prior.failedErrors, isEmpty);
    final freshRunner = AiBookProofread.shared(
      bookId: book.id,
      chapters: res.book.chapters,
      loader: (_) async => '新正文',
    );
    expect(identical(freshRunner, existingRunner), isFalse);
    expect(freshRunner.entries, isEmpty);

    expect(await AiStore.instance.formal(book.id, oldHash), isNotNull);
    expect(
      (await AiStore.instance.chapterStatuses(otherBookId)).single.state,
      AiChapterCheckState.checked,
    );
  });
}
