import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/ai_reading/ai_book_proofread.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_style_store.dart';

import '../support/secure_key_storage_mock.dart';
import '../support/temp_dir.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prior history rejects pre-edit checked and failed hashes', () async {
    mockSecureKeyStorage();
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('ai-prior-history-');
    Hive.init('${dir.path}${Platform.pathSeparator}hive');
    final styles = ReaderStyleStore.instance;
    styles.resetForTesting(
      supportDirectoryProvider: () async => dir,
      preferencesProvider: () async => SharedPreferences.getInstance(),
    );
    addTearDown(() async {
      await styles.drainWritesForTesting();
      styles.resetForTesting();
      await Hive.close().timeout(const Duration(seconds: 5));
      await deleteTempDir(dir);
    });
    await AiStore.instance.init();
    expect(AiStore.instance.isAvailable, isTrue);

    const bookId = 'local_123_a';
    final chapters = [
      for (final id in ['stale-pass', 'stale-fail', 'fresh-pass', 'unedited'])
        Chapter(itemId: id, title: '第一章 $id', volumeName: '正文', version: ''),
    ];
    String body(Chapter chapter, String text) =>
        ChapterContent.fromPlainText('${chapter.title}\n$text').toCacheText();
    final edited = {
      for (final chapter in chapters.take(3))
        chapter.itemId: body(chapter, '修改后的正文'),
    };
    await styles.updateBook(bookId, {'chapterContentEdits': edited});
    for (final chapter in chapters) {
      final fresh = chapter.itemId == 'fresh-pass';
      final checked = chapter.itemId != 'stale-fail';
      final text = fresh ? edited[chapter.itemId]! : body(chapter, '旧正文');
      final hash = AiChapterSnapshotBuilder.fromContent(
        ChapterContent.fromCacheText(text),
        chapter.title,
      ).canonicalHash;
      await AiStore.instance.putChapterStatus(
        AiChapterCheckStatus(
          bookId: bookId,
          chapterId: chapter.itemId,
          chapterVersion: '',
          state: checked
              ? AiChapterCheckState.checked
              : AiChapterCheckState.failed,
          canonicalHash: hash,
          errorCode: checked ? null : 'HTTP_500',
          updatedAt: DateTime(2026, 12, 22),
        ),
      );
    }
    final prior = await loadAiProofreadPriorHistory(bookId, chapters: chapters);
    expect(prior.cachedChapterIds, {'fresh-pass', 'unedited'});
    expect(prior.failedErrors, isEmpty);
  });
}
