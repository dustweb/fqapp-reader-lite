import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/ai_reading/ai_backup.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';

import '../support/secure_key_storage_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final settings = AiSettingsStore.instance;

  setUpAll(() async {
    mockSecureKeyStorage();
    directory = await Directory.systemTemp.createTemp('ai-book-export-');
    Hive.init(directory.path);
    await settings.init();
    await AiStore.instance.init();
    expect(settings.isAvailable, isTrue, reason: settings.status);
    expect(
      AiStore.instance.isAvailable,
      isTrue,
      reason: AiStore.instance.status,
    );
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await directory.delete(recursive: true);
  });

  test('per-book export lists a book carrying only its own prompt', () async {
    await settings.setBehaviorPrompt('prompt-only-book', '只改这本书');
    await settings.setBookOverride(
      'display-only-book',
      'displayMode',
      'overlay',
    );

    final ids = await AiBackupService.instance.bookIdsWithAssets();

    expect(ids, contains('prompt-only-book'));
    expect(ids, isNot(contains('display-only-book')));
    final payload = await AiBackupService.instance.capture(
      bookId: 'prompt-only-book',
    );
    expect(payload.bookPrompts, {'prompt-only-book': '只改这本书'});
  });

  test(
    'per-book export lists a book carrying only a pending binding',
    () async {
      final aggregate = AiFeedbackAggregate(
        bookId: 'pending-only-book',
        chapterId: 'pending-chapter',
        canonicalVersion: 1,
        canonicalHash: '0123456789abcdef',
        aggregateRevision: 1,
        cases: const [],
        protections: const [],
        updatedAt: DateTime(2026, 11, 30),
      );
      await AiStore.instance.putPending(
        AiPendingBinding(
          id: 'pending-only-binding',
          sourceBookId: 'pending-only-book',
          sourceChapterId: 'pending-chapter',
          title: 'pending chapter',
          canonicalHash: '0123456789abcdef',
          canonicalVersion: 1,
          aggregate: aggregate,
          createdAt: DateTime(2026, 11, 30),
        ),
      );

      final ids = await AiBackupService.instance.bookIdsWithAssets();
      expect(ids, contains('pending-only-book'));

      final payload = await AiBackupService.instance.capture(
        bookId: 'pending-only-book',
      );
      expect(payload.pending, hasLength(1));
      expect(payload.pending.single.id, 'pending-only-binding');
    },
  );
}
