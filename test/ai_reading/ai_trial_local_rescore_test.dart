import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/ai_reading/ai_chapter_source.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/ai_reading/ai_trials.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_style_store.dart';

import '../support/secure_key_storage_mock.dart';
import '../support/temp_dir.dart';

class _NoCache implements ChapterCache {
  int calls = 0;

  Never _fail() {
    calls++;
    throw StateError('本地书不应触碰章节缓存');
  }

  @override
  int get chapterCapacity => 500;

  @override
  Future<String?> read({required String bookId, required String chapterId}) =>
      _fail();

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) => _fail();

  @override
  Future<void> saveBook(CachedBook book) => _fail();

  @override
  Future<Set<String>> cachedChapterIds(String bookId) => _fail();

  @override
  Future<CachedBook?> savedCatalogue(String bookId) => _fail();

  @override
  Future<CachedBook?> cachedBook(String bookId) => _fail();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDir;
  late Directory booksDir;
  late ImportedBookStore books;

  setUpAll(() async {
    mockSecureKeyStorage();
    hiveDir = await Directory.systemTemp.createTemp('ai-trial-local-');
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
    booksDir = await Directory.systemTemp.createTemp('ai-trial-books-');
    books = ImportedBookStore(rootDirectoryProvider: () async => booksDir);
    for (final boxName in [
      AiStore.trialsBoxName,
      AiStore.trialResultsBoxName,
    ]) {
      await Hive.box<dynamic>(boxName).clear();
    }
    ReaderStyleStore.instance.resetForTesting(
      supportDirectoryProvider: () async => booksDir,
      preferencesProvider: () async => SharedPreferences.getInstance(),
    );
  });

  tearDown(() async {
    await ReaderStyleStore.instance.drainWritesForTesting();
    ReaderStyleStore.instance.resetForTesting();
    await deleteTempDir(booksDir);
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await deleteTempDir(hiveDir);
  });

  test('rescore 能读取本地书章节并跳过哈希不匹配的结果', () async {
    final book = await books.importBytes(
      fileName: '本地试验.txt',
      bytes: Uint8List.fromList(
        utf8.encode('第一章 开始\n本地正文第一段。\n\n第二章 继续\n本地正文第二段。'),
      ),
    );
    final first = book.chapters.first;
    final second = book.chapters.last;
    final cache = _NoCache();
    final source = AiChapterSource(
      importedBooks: books,
      cache: cache,
      styles: ReaderStyleStore.instance,
    );
    final snapshot = await source.snapshotForChapter(
      bookId: book.id,
      chapterId: first.itemId,
      chapterTitle: first.title,
    );
    expect(snapshot, isNotNull);
    await AiStore.instance.putTrialResult(
      AiTrialResultRecord(
        trialId: 'trial-local',
        chapterId: first.itemId,
        canonicalHash: snapshot!.canonicalHash,
        runId: 'run-valid',
        rawValidatedEdits: const [],
        validationStatus: 'stale',
        perFeedback: const [],
        createdAt: DateTime(2026, 12, 22),
      ),
    );
    await AiStore.instance.putTrialResult(
      AiTrialResultRecord(
        trialId: 'trial-local',
        chapterId: second.itemId,
        canonicalHash: 'changed-hash',
        runId: 'run-old',
        rawValidatedEdits: const [],
        validationStatus: 'stale',
        perFeedback: const [],
        createdAt: DateTime(2026, 12, 22),
      ),
    );

    final service = AiTrialService(
      store: AiStore.instance,
      chapterSource: source,
    );
    final result = await service.rescore(
      bookId: book.id,
      trialId: 'trial-local',
      feedbackCases: const [],
    );

    expect(result.rescored, 1);
    expect(result.skipped, 1);
    expect(cache.calls, 0);
    final results = await AiStore.instance.trialResults('trial-local');
    final valid = results.firstWhere(
      (record) => record.chapterId == first.itemId,
    );
    expect(valid.validationStatus, 'valid');
    final skipped = results.firstWhere(
      (record) => record.chapterId == second.itemId,
    );
    expect(skipped.validationStatus, 'stale');
  });
}
