import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/ai_reading/settings/ai_book_proofread_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/ai_reading/ai_book_proofread.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_chapter_order.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/shelf_store.dart';

import '../support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'reader_scroll_chapter_mode': 'replace',
      'shelfLayout': 'list',
    });
  });

  tearDownAll(disposeReaderPortTestConfiguration);

  testWidgets('本地导入书的校对条目可以在阅读器中打开并读取本地正文', (tester) async {
    AiBookProofread.resetShared();
    addTearDown(AiBookProofread.resetShared);
    await prepareReaderPortTestConfiguration(tester);
    final imported = await tester.runAsync(() async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      return ImportedBookStore.instance.importBytes(
        fileName: '本地校对阅读.txt',
        bytes: utf8.encode('第一章 开始\n本地校对阅读正文。\n\n第二章 继续\n更多本地正文。'),
      );
    });
    final book = imported!;
    final first = book.chapters.first;
    await tester.runAsync(
      () => ReaderChapterOrder.instance.setReversed(book.id, true),
    );
    addTearDown(() => ReaderChapterOrder.instance.setReversed(book.id, false));
    var priorIds = {first.itemId};
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: AiBookProofreadPage(
          bookId: book.id,
          title: book.title,
          aiReadyOverride: true,
          priorLoader: (_) async =>
              AiProofreadPriorHistory(cachedChapterIds: priorIds),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);

    final entry = find.byKey(ValueKey('ai_proofread_entry_${first.itemId}'));
    expect(entry, findsOneWidget);
    await tester.tap(entry);
    await pumpReaderAndSettle(tester);
    expect(
      find.byKey(const ValueKey('ai_proofread_open_reader')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('ai_proofread_open_reader')));
    await pumpReaderAndSettle(tester);

    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, book.id);
    expect(reader.localOnly, isTrue);
    expect(reader.chapterLoader, isNotNull);
    // 阅读页自行应用目录顺序，传进去的必须是源顺序目录与源顺序索引。
    expect(
      reader.chapters.map((chapter) => chapter.itemId).toList(),
      book.chapters.map((chapter) => chapter.itemId).toList(),
    );
    expect(reader.startIndex, 0);
    final text = await tester.runAsync(() => reader.chapterLoader!(first));
    expect(text, contains('本地校对阅读正文'));
    expect(find.textContaining('本地校对阅读正文'), findsOneWidget);

    // Save an actual paragraph edit while the proofread route is still
    // mounted underneath, then return through the reader navigation path.
    final retired = AiBookProofread.retained(book.id)!;
    final paragraph = find.textContaining('本地校对阅读正文');
    final rect = tester.getRect(paragraph);
    await tester.longPressAt(Offset(rect.left + 45, rect.top + 12));
    await pumpReaderAndSettle(tester);
    final edit = find.byKey(const ValueKey('reader-action-edit'));
    expect(edit, findsOneWidget);
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await pumpReaderAndSettle(tester);
    expect(find.text('编辑正文段落'), findsOneWidget);
    const editedParagraph = '编辑后的本地校对阅读正文。';
    await tester.enterText(find.byType(TextField), editedParagraph);
    priorIds = <String>{};
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    // The dialog exit animation can finish before the save-handler's real I/O
    // (history write, then queued style write, then runner reset and reload).
    // No new frame is required during those writes, so frame settling alone
    // cannot establish that this user action completed.
    final saving = Stopwatch()..start();
    final editedText = find.descendant(
      of: find.byType(ReaderPage),
      matching: find.textContaining(editedParagraph),
    );
    String? storedEdit;
    var showsEditedText = false;
    var dialogClosed = false;
    final notices = <String>{};
    do {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      final stored = ReaderStyleStore.instance.chapterContentEdit(
        book.id,
        first.itemId,
      );
      storedEdit = stored == null
          ? null
          : ChapterContent.fromCacheText(stored).legacyText;
      showsEditedText = editedText.evaluate().isNotEmpty;
      dialogClosed = find.text('编辑正文段落').evaluate().isEmpty;
      for (final notice in ['正文保存失败', '正文已更新', '请长按需要编辑的正文段落']) {
        for (final element
            in find.textContaining(notice, findRichText: true).evaluate()) {
          final widget = element.widget;
          notices.add(switch (widget) {
            Text() => widget.data ?? widget.textSpan?.toPlainText() ?? notice,
            RichText() => widget.text.toPlainText(),
            _ => notice,
          });
        }
      }
    } while (saving.elapsed < const Duration(seconds: 15) &&
        !(retired.isRetired &&
            storedEdit?.contains(editedParagraph) == true &&
            showsEditedText &&
            dialogClosed));
    final saveState =
        'storedEdit=$storedEdit, retired=${retired.isRetired}, '
        'showsEditedText=$showsEditedText, dialogClosed=$dialogClosed, '
        'notices=$notices';
    expect(storedEdit, contains(editedParagraph), reason: saveState);
    expect(retired.isRetired, isTrue, reason: saveState);
    expect(showsEditedText, isTrue, reason: saveState);
    expect(dialogClosed, isTrue, reason: saveState);
    expect(notices, isEmpty, reason: saveState);
    await pumpReaderAndSettle(tester);
    await tester.runAsync(() => retired.start());
    expect(retired.phase, AiProofreadPhase.idle);

    Navigator.of(tester.element(find.byType(ReaderPage))).pop();
    await pumpReaderAndSettle(tester);
    expect(find.byType(AiBookProofreadPage), findsOneWidget);
    expect(entry, findsNothing);
    final fresh = AiBookProofread.retained(book.id)!;
    expect(identical(retired, fresh), isFalse);
    expect(fresh.isRetired, isFalse);
    expect(fresh.entries, isEmpty);
    expect(
      fresh.chapters.map((c) => c.itemId).toSet(),
      book.chapters.map((c) => c.itemId).toSet(),
    );
    fresh.restoreCached({book.chapters.last.itemId});
    await pumpReaderAndSettle(tester);
    expect(
      find.byKey(ValueKey('ai_proofread_entry_${book.chapters.last.itemId}')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await pumpReaderWidget(tester, const SizedBox.shrink());
    await pumpReaderAndSettle(tester);
  });
}
