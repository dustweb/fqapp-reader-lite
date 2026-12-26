import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/ai_reading/feedback/ai_feedback_detail_sheet.dart';
import 'package:fqapp/pages/ai_reading/feedback/ai_feedback_manage_page.dart';
import 'package:fqapp/pages/ai_reading/feedback/ai_feedback_widgets.dart';
import 'package:fqapp/pages/ai_reading/settings/ai_trial_page.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_source.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';

import '../support/secure_key_storage_mock.dart';
import '../support/temp_dir.dart';

Future<void> _pumpUntil(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 200 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump();
  expect(ready(), isTrue);
}

AiFeedbackCase _feedback({
  required String bookId,
  required String chapterId,
  required AiChapterSnapshot snapshot,
  required String feedbackId,
  String comment = '',
}) {
  final paragraphIndex = snapshot.paragraphs.indexWhere((p) => p.isNotEmpty);
  final paragraph = snapshot.paragraphs[paragraphIndex];
  final start = snapshot.paragraphStarts[paragraphIndex];
  final now = DateTime(2026, 12, 22);
  return AiFeedbackCase(
    feedbackId: feedbackId,
    bookId: bookId,
    chapterId: chapterId,
    canonicalVersion: snapshot.canonicalVersion,
    canonicalHash: snapshot.canonicalHash,
    anchor: AiSourceAnchor(
      sourceStart: start,
      sourceEnd: start + paragraph.length,
      paragraphIndex: paragraphIndex,
      sourceText: paragraph,
    ),
    kind: AiFeedbackKind.missedChange,
    assertion: const AiFeedbackAssertion(type: 'manual_review'),
    comment: comment,
    caseRevision: 1,
    history: const [],
    status: AiFeedbackStatus.active,
    protectionEnabled: false,
    createdAt: now,
    updatedAt: now,
  );
}

AiFeedbackAggregate _aggregate({
  required String bookId,
  required String chapterId,
  required AiChapterSnapshot snapshot,
  required AiFeedbackCase feedback,
}) => AiFeedbackAggregate(
  bookId: bookId,
  chapterId: chapterId,
  canonicalVersion: snapshot.canonicalVersion,
  canonicalHash: snapshot.canonicalHash,
  aggregateRevision: 1,
  cases: [feedback],
  protections: const [],
  updatedAt: DateTime(2026, 12, 22),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDir;
  late Directory booksDir;
  late ImportedBookStore books;

  setUpAll(() async {
    mockSecureKeyStorage();
    hiveDir = await Directory.systemTemp.createTemp('ai-local-pages-');
    Hive.init('${hiveDir.path}${Platform.pathSeparator}hive');
    await AiSettingsStore.instance.init();
    await AiStore.instance.init();
    expect(
      AiStore.instance.isAvailable,
      isTrue,
      reason: AiStore.instance.status,
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    booksDir = await Directory.systemTemp.createTemp('ai-local-pages-books-');
    books = ImportedBookStore(rootDirectoryProvider: () async => booksDir);
    for (final boxName in [
      AiStore.feedbackBoxName,
      AiStore.pendingBoxName,
      AiStore.trialsBoxName,
      AiStore.trialResultsBoxName,
      AiStore.promptsBoxName,
      AiStore.candidatesBoxName,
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

  Future<(ImportedBook, Chapter, AiChapterSource, AiChapterSnapshot)>
  seedBook() async {
    final book = await books.importBytes(
      fileName: '本地反馈页.txt',
      bytes: Uint8List.fromList(
        utf8.encode('第一章 开始\n本地正文第一段。\n\n第二章 继续\n本地正文第二段。'),
      ),
    );
    final chapter = book.chapters.first;
    final source = AiChapterSource(
      importedBooks: books,
      styles: ReaderStyleStore.instance,
    );
    final snapshot = await source.snapshotForChapter(
      bookId: book.id,
      chapterId: chapter.itemId,
      chapterTitle: chapter.title,
    );
    expect(snapshot, isNotNull);
    return (book, chapter, source, snapshot!);
  }

  testWidgets('反馈管理与详情按本地书目录和正文加载', (tester) async {
    final seeded = await tester.runAsync(seedBook);
    final (book, chapter, source, snapshot) = seeded!;
    final feedback = _feedback(
      bookId: book.id,
      chapterId: chapter.itemId,
      snapshot: snapshot,
      feedbackId: 'local-feedback',
      comment: '本地书反馈验证',
    );
    await tester.runAsync(
      () => AiStore.instance.putAggregate(
        _aggregate(
          bookId: book.id,
          chapterId: chapter.itemId,
          snapshot: snapshot,
          feedback: feedback,
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: AiFeedbackManagePage(
          bookId: book.id,
          bookTitle: book.title,
          chapterSource: source,
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.text(chapter.title).evaluate().isNotEmpty,
    );
    expect(
      tester
          .widget<AiFeedbackStatusPill>(find.byType(AiFeedbackStatusPill))
          .relocated,
      isFalse,
    );

    await tester.tap(find.text(feedback.anchor.sourceText));
    await _pumpUntil(tester, () => find.text('反馈详情').evaluate().isNotEmpty);
    await _pumpUntil(
      tester,
      () => find
          .descendant(
            of: find.byType(AiFeedbackDetailSheet),
            matching: find.text(chapter.title),
          )
          .evaluate()
          .isNotEmpty,
    );
    final detailSheet = find.byType(AiFeedbackDetailSheet);
    final fieldsCard = find
        .descendant(of: detailSheet, matching: find.byType(SettingsGroupCard))
        .first;
    final cardRect = tester.getRect(fieldsCard);
    final chapterValue = tester.getRect(
      find.descendant(of: detailSheet, matching: find.text(chapter.title)),
    );
    final commentValue = tester.getRect(
      find.descendant(of: detailSheet, matching: find.text('本地书反馈验证')),
    );
    // 字段值统一贴齐右侧：无箭头行距卡片右缘 16dp，有箭头行再让出图标与间距。
    expect(cardRect.right - chapterValue.right, closeTo(16, 1.5));
    expect(cardRect.right - commentValue.right, closeTo(36, 1.5));
    expect(find.text('本章正文不可用，无法打开详情；可用右侧菜单归档或删除。'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('试验页读取本地书章节标题并允许运行试验', (tester) async {
    final seeded = await tester.runAsync(seedBook);
    final (book, chapter, source, snapshot) = seeded!;
    final feedback = _feedback(
      bookId: book.id,
      chapterId: chapter.itemId,
      snapshot: snapshot,
      feedbackId: 'local-trial-feedback',
    );
    await tester.runAsync(() async {
      await AiStore.instance.putAggregate(
        _aggregate(
          bookId: book.id,
          chapterId: chapter.itemId,
          snapshot: snapshot,
          feedback: feedback,
        ),
      );
      await AiStore.instance.putTrial(
        AiTrialRecord(
          trialId: 'trial-local',
          bookId: book.id,
          candidateHash: 'cand',
          configSnapshotHash: 'cfg',
          feedbackSnapshotHash: 'fb',
          feedbackCaseRevisions: {feedback.feedbackId: 1},
          chapterHashes: [snapshot.canonicalHash],
          startedAt: DateTime(2026, 12, 22),
          state: 'completed',
        ),
      );
      await AiStore.instance.putTrialResult(
        AiTrialResultRecord(
          trialId: 'trial-local',
          chapterId: chapter.itemId,
          canonicalHash: snapshot.canonicalHash,
          runId: 'run-1',
          rawValidatedEdits: const [],
          validationStatus: 'valid',
          perFeedback: const [],
          createdAt: DateTime(2026, 12, 22),
        ),
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: AiTrialPage(
          bookId: book.id,
          title: book.title,
          chapterSource: source,
        ),
      ),
    );
    await _pumpUntil(tester, () {
      final buttons = find
          .widgetWithText(FilledButton, '用当前提示词运行试验')
          .evaluate();
      if (buttons.isEmpty) return false;
      return (buttons.first.widget as FilledButton).onPressed != null;
    });
    expect(find.textContaining(chapter.title), findsOneWidget);
    expect(find.textContaining('章节，'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地书试验不会被同章旧版本反馈挡住', (tester) async {
    final seeded = await tester.runAsync(seedBook);
    final (book, chapter, source, _) = seeded!;
    // 按哈希排序并依次保存，确保旧版本反馈先于当前版本反馈读取，
    // 无论底层存储按键值还是插入顺序迭代。
    final versions =
        [
              for (final text in ['本地正文版本甲。', '本地正文版本乙。'])
                ChapterContent.fromPlainText(text, illustrationsChecked: true),
            ]
            .map(
              (content) => (
                text: content.toCacheText(),
                snapshot: AiChapterSnapshotBuilder.fromContent(
                  content,
                  chapter.title,
                ),
              ),
            )
            .toList()
          ..sort(
            (a, b) =>
                a.snapshot.canonicalHash.compareTo(b.snapshot.canonicalHash),
          );
    final old = versions.first;
    final current = versions.last;
    expect(old.snapshot.canonicalHash, isNot(current.snapshot.canonicalHash));
    await tester.runAsync(() async {
      for (final version in versions) {
        await AiStore.instance.putAggregate(
          _aggregate(
            bookId: book.id,
            chapterId: chapter.itemId,
            snapshot: version.snapshot,
            feedback: _feedback(
              bookId: book.id,
              chapterId: chapter.itemId,
              snapshot: version.snapshot,
              feedbackId: 'feedback-${version.snapshot.canonicalHash}',
            ),
          ),
        );
      }
      await ReaderStyleStore.instance.updateBook(book.id, {
        'chapterContentEdits': {chapter.itemId: current.text},
      });
      final actual = await source.snapshotForChapter(
        bookId: book.id,
        chapterId: chapter.itemId,
        chapterTitle: chapter.title,
      );
      expect(actual?.canonicalHash, current.snapshot.canonicalHash);
      expect(
        (await AiStore.instance.allAggregates()).map(
          (aggregate) => aggregate.canonicalHash,
        ),
        [old.snapshot.canonicalHash, current.snapshot.canonicalHash],
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: AiTrialPage(
          bookId: book.id,
          title: book.title,
          chapterSource: source,
        ),
      ),
    );
    final runButton = find.widgetWithText(FilledButton, '用当前提示词运行试验');
    await _pumpUntil(tester, () {
      final buttons = runButton.evaluate();
      return buttons.isNotEmpty &&
          (buttons.first.widget as FilledButton).onPressed != null;
    });
    await tester.tap(runButton);
    await tester.pumpAndSettle();
    expect(find.textContaining('对 1 个章节发送完整原文请求'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
