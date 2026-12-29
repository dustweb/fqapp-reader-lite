import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/cached_book_reader.dart';
import 'package:fqapp/services/chapter_cache_store.dart';

import 'support/fakes.dart';

void main() {
  for (final scenario in [
    (
      label: 'numeric chapter ID',
      saved: <String, dynamic>{'chapterId': 2, 'episode': 0},
      chapter: '2',
    ),
    (
      label: 'damaged episode',
      saved: <String, dynamic>{'episode': 'invalid'},
      chapter: '1',
    ),
    (
      label: 'non-finite episode',
      saved: <String, dynamic>{'episode': double.nan},
      chapter: '1',
    ),
    (label: 'unavailable history', saved: null, chapter: '1'),
  ]) {
    testWidgets('offline reading tolerates ${scenario.label}', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final cache = MemoryChapterCache();
      final book = CachedBook(
        id: 'cached',
        title: '离线测试书',
        chapters: [
          for (var index = 1; index <= 2; index++)
            Chapter(itemId: '$index', title: '缓存章节$index', volumeName: ''),
        ],
      );
      await cache.saveBook(book);
      for (final chapter in book.chapters) {
        await cache.write(
          bookId: book.id,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: '离线正文${chapter.itemId}',
        );
      }
      final history = scenario.saved == null
          ? _UnreadableHistoryStore()
          : MemoryReaderStore(entry: scenario.saved);
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => openCachedBook(
                context,
                book: book,
                cache: cache,
                readerStore: history,
              ),
              child: Text(book.title),
            ),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('离线测试书'));
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('离线正文${scenario.chapter}'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });
  }
}

class _UnreadableHistoryStore extends MemoryReaderStore {
  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async =>
      throw StateError('History unavailable');
}
