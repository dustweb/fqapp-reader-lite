import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:hive_ce/hive.dart';

const _catalog = 'chapter_cache_catalog_v1';

class _CatalogueMarker {}

class _CatalogueMarkerAdapter extends TypeAdapter<_CatalogueMarker> {
  const _CatalogueMarkerAdapter(this.onRead);

  final void Function() onRead;

  @override
  final int typeId = 98;

  @override
  _CatalogueMarker read(BinaryReader reader) {
    onRead();
    return _CatalogueMarker();
  }

  @override
  void write(BinaryWriter writer, _CatalogueMarker obj) {}
}

CachedBook _book(int count, {String id = 'a'}) => CachedBook(
  id: id,
  title: '书籍$id',
  chapters: [
    for (var i = 0; i < count; i++)
      Chapter(itemId: '$i', title: '章节$i', volumeName: '正文'),
  ],
);

Future<void> _write(
  ChapterCacheStore store,
  String chapter,
  String text, {
  String id = 'a',
}) => store.write(
  bookId: id,
  chapterId: chapter,
  title: '章节$chapter',
  text: text,
);

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'fqapp-catalog-progress-',
    );
    Hive.init(directory.path);
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test(
    'a cold shelf summary skips the full catalogue without history',
    () async {
      var reads = 0;
      Hive.registerAdapter(
        _CatalogueMarkerAdapter(() => reads++),
        override: true,
      );
      final store = ChapterCacheStore();
      await store.saveBook(_book(100));
      await _write(store, '0', '正文');
      final box = Hive.lazyBox<dynamic>(_catalog);
      final snapshot = await box.get('book:a') as Map;
      await box.put('book:a', {...snapshot, 'marker': _CatalogueMarker()});
      await Hive.close();
      reads = 0;

      final reopened = ChapterCacheStore();
      expect(await reopened.shelfCatalogueInfo('a', null), (
        total: 100,
        sourceIndex: null,
      ));
      expect(await reopened.cachedBookIds(), {'a'});
      expect((await reopened.stats()).chapterCount, 1);
      expect(reads, 0);
      expect((await reopened.savedCatalogue('a'))!.chapters, hasLength(100));
      expect(
        reads,
        1,
        reason: 'only loading the full catalogue decodes the marker',
      );
      // Switch the active download to another book. The first position
      // lookup decodes the directory, a repeated lookup must not.
      await reopened.saveBook(_book(80, id: 'b'));
      for (var i = 0; i < 2; i++) {
        expect(await reopened.shelfCatalogueInfo('a', '50'), (
          total: 100,
          sourceIndex: 50,
        ));
      }
      expect(reads, 2);
      final other = ChapterCacheStore();
      await other.saveBook(
        CachedBook(
          id: 'a',
          title: '刷新',
          chapters: _book(100).chapters.reversed.toList(),
        ),
      );
      expect((await reopened.shelfCatalogueInfo('a', '50')).sourceIndex, 49);
      await other.clear(bookId: 'a');
      expect((await reopened.shelfCatalogueInfo('a', '50')).total, 0);
    },
  );

  test(
    'shelf history uses the first matching index among valid rows',
    () async {
      final seed = await Hive.openBox<dynamic>(_catalog);
      await seed.put('book:a', {
        'id': 'a',
        'chapters': [
          null,
          {'itemId': 'first'},
          {'itemId': ''},
          {'itemId': 42},
          {'itemId': 'duplicate'},
          {'title': 'missing id'},
          {'itemId': 'last'},
          {'itemId': 'duplicate'},
        ],
      });
      await Hive.close();

      final store = ChapterCacheStore();
      final cold = await store.shelfCatalogueInfo('a', 'duplicate');
      final rows = (await store.savedCatalogue('a'))!.chapters;
      expect(rows.map((c) => c.itemId), [
        'first',
        'duplicate',
        'last',
        'duplicate',
      ]);
      expect(cold, (total: rows.length, sourceIndex: 1));
      for (final id in ['duplicate', 'first', 'last', 'absent', '42', '']) {
        final index = rows.indexWhere((chapter) => chapter.itemId == id);
        expect(await store.shelfCatalogueInfo('a', id), (
          total: rows.length,
          sourceIndex: index < 0 ? null : index,
        ), reason: 'history id "$id"');
      }
    },
  );

  test('invalid progress falls back to the saved book snapshot', () async {
    final faults = <String, Map<String, dynamic>>{
      'wrong-id': {'id': 'another-book'},
      'extra-rows': {
        'chapters': [
          {'itemId': 'injected'},
        ],
      },
      'negative-total': {'catalogueCount': -1},
      'negative-bytes': {'cachedByteCount': -1},
      'wrong-count': {'cachedChapterCount': 2},
      'bad-id-list': {
        'cachedChapterIds': [42],
      },
    };
    final store = ChapterCacheStore();
    for (final id in faults.keys) {
      await _write(store, '0', '正文', id: id);
      // Save after writing the body so the full snapshot includes its progress.
      await store.saveBook(_book(100, id: id));
    }
    final box = Hive.lazyBox<dynamic>(_catalog);
    for (final entry in faults.entries) {
      final key = 'meta:${entry.key}';
      final progress = await box.get(key) as Map;
      await box.put(key, {
        ...progress,
        'cachedChapterIds': ['99'],
        'cachedByteCount': 1,
        ...entry.value,
      });
    }
    await Hive.close();

    final reopened = ChapterCacheStore();
    expect(await reopened.cachedBookIds(), faults.keys.toSet());
    for (final id in faults.keys) {
      expect(
        (await reopened.stats(bookId: id)).byteCount,
        utf8.encode('正文').length,
        reason: id,
      );
      expect(
        (await reopened.shelfCatalogueInfo(id, null)).total,
        100,
        reason: id,
      );
      expect(
        (await reopened.savedCatalogue(id))!.toMap(),
        _book(100, id: id).toMap(),
        reason: id,
      );
      expect(await reopened.cachedChapterIds(id), {'0'}, reason: id);
    }
  });

  test(
    'interrupted refresh uses progress from the matching snapshot',
    () async {
      final store = ChapterCacheStore();
      await store.saveBook(_book(100));
      await _write(store, '0', '正文');
      final box = Hive.lazyBox<dynamic>(_catalog);
      final previous = await box.get('meta:a') as Map;
      // Only the new revision frame reached disk. The previous progress
      // is still newer than the embedded counts in the previous snapshot.
      await box.put('rev:a', (previous['catalogueRevision'] as int) + 1);
      await Hive.close();

      final afterMarker = ChapterCacheStore();
      expect((await afterMarker.stats()).chapterCount, 1);
      expect(await afterMarker.cachedChapterIds('a'), {'0'});
      await _write(afterMarker, '1', '后续');
      await afterMarker.saveBook(_book(110));
      // The new snapshot reached disk but the last progress frame did not.
      await Hive.lazyBox<dynamic>(_catalog).put('meta:a', previous);
      await Hive.close();

      final afterBook = ChapterCacheStore();
      expect((await afterBook.shelfCatalogueInfo('a', null)).total, 110);
      expect((await afterBook.stats()).chapterCount, 2);
      expect(await afterBook.cachedChapterIds('a'), {'0', '1'});
      expect((await afterBook.savedCatalogue('a'))!.chapters, hasLength(110));
    },
  );

  test(
    'downloads upgrade a legacy catalogue without rewriting its rows',
    () async {
      final book = _book(100);
      // Expand an existing single-chapter record in the old on-disk format.
      await _write(ChapterCacheStore(), '0', '旧');
      await Hive.close();
      final old = await Hive.openBox<dynamic>(_catalog);
      await old.put('book:a', {...old.get('book:a') as Map, ...book.toMap()});
      expect(old.containsKey('meta:a'), isFalse);
      await Hive.close();

      final store = ChapterCacheStore();
      expect(await store.cachedChapterIds('a'), {'0'});
      final box = Hive.lazyBox<dynamic>(_catalog);
      var rewrites = 0;
      final watch = box.watch(key: 'book:a').listen((_) => rewrites++);
      try {
        final saved = await store.tryWriteNewDownloads(
          token: store.writeToken('a'),
          entries: [
            (chapter: book.chapters[1], text: '一'),
            (chapter: book.chapters[2], text: '二'),
          ],
          isActive: () => true,
        );
        expect(saved, isTrue);
        await _write(store, '3', 'three');
        await Future<void>.delayed(Duration.zero);
        expect(rewrites, 0);
        final progress = await box.get('meta:a') as Map;
        expect(progress.containsKey('chapters'), isFalse);
        expect(progress['cachedChapterIds'], ['0', '1', '2', '3']);
      } finally {
        await watch.cancel();
      }

      await Hive.close();
      final reopened = ChapterCacheStore();
      expect(await reopened.cachedBookIds(), {'a'});
      expect((await reopened.shelfCatalogueInfo('a', null)).total, 100);
      final stats = await reopened.stats(bookId: 'a');
      expect(stats.chapterCount, 4);
      expect(stats.byteCount, utf8.encode('旧一二three').length);
      expect((await reopened.savedCatalogue('a'))!.toMap(), book.toMap());
      expect(await reopened.cachedChapterIds('a'), {'0', '1', '2', '3'});
      expect((await reopened.books()).single.pinned, isTrue);
      expect(await reopened.read(bookId: 'a', chapterId: '2'), '二');
    },
  );

  test(
    'refresh keeps progress and clearing one book removes it before reuse',
    () async {
      final store = ChapterCacheStore();
      await store.saveBook(_book(100));
      await _write(store, '0', '旧章节');
      await store.saveBook(_book(101));
      await _write(store, '100', '新增');
      await store.saveBook(_book(100, id: 'b'));
      await _write(store, '0', '保留', id: 'b');
      await Hive.close();

      final reopened = ChapterCacheStore();
      expect((await reopened.savedCatalogue('a'))!.chapters.last.itemId, '100');
      expect(await reopened.cachedChapterIds('a'), {'0', '100'});
      await reopened.clear(bookId: 'a');
      final box = Hive.lazyBox<dynamic>(_catalog);
      expect(box.containsKey('meta:a'), isFalse);
      expect(box.containsKey('rev:a'), isFalse);
      expect(await reopened.savedCatalogue('a'), isNull);
      await reopened.saveBook(_book(100));
      await _write(reopened, '1', '新');
      await Hive.close();

      final rebuilt = ChapterCacheStore();
      expect(await rebuilt.cachedChapterIds('a'), {'1'});
      expect(await rebuilt.read(bookId: 'a', chapterId: '0'), isNull);
      expect(
        (await rebuilt.stats(bookId: 'a')).byteCount,
        utf8.encode('新').length,
      );
      expect(await rebuilt.cachedChapterIds('b'), {'0'});
      expect(await rebuilt.read(bookId: 'b', chapterId: '0'), '保留');
    },
  );

  test(
    'switching between short and long catalogues preserves the latest progress',
    () async {
      final store = ChapterCacheStore();
      await store.saveBook(_book(2));
      await _write(store, '0', 'first');
      await store.saveBook(_book(100));
      await _write(store, '1', 'second');
      await Hive.close();

      final reopened = ChapterCacheStore();
      expect((await reopened.savedCatalogue('a'))!.chapters, hasLength(100));
      expect(await reopened.cachedChapterIds('a'), {'0', '1'});
      await reopened.saveBook(_book(2));
      await _write(reopened, '0', 'replacement');
      await Hive.close();

      final short = ChapterCacheStore();
      expect((await short.shelfCatalogueInfo('a', null)).total, 2);
      expect((await short.savedCatalogue('a'))!.toMap(), _book(2).toMap());
      expect(await short.cachedChapterIds('a'), {'0', '1'});
      expect(
        (await short.stats()).byteCount,
        utf8.encode('replacementsecond').length,
      );
    },
  );
}
