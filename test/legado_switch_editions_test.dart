import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_candidates.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_reader_catalogue.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_switch.dart';
import 'package:fqapp/services/legado_switch_editions.dart';
import 'package:fqapp/services/legado_switch_journal.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/legado_switch_sheet.dart';

import 'support/fakes.dart';

LegadoBookSource _source(String name, String slug) => LegadoBookSource(
  bookSourceName: name,
  bookSourceUrl: 'https://$slug.example.test',
  ruleToc: const LegadoTocRule(chapterList: 'li'),
  ruleContent: const LegadoContentRule(content: 'body'),
);

LegadoBookItem _book(LegadoBookSource source) => LegadoBookItem(
  sourceUrl: source.sourceId,
  sourceName: source.bookSourceName,
  bookUrl: '${source.sourceId}/book',
  name: '山河录',
  author: '林一',
);

final _first = _source('松风书院', 'one');
final _second = _source('青竹书屋', 'two');
final _a = _book(_first);
final _b = _book(_second);
const _text = '天刚蒙亮，行到古渡口，一叶小舟悄然驶过。';
const _prefix = '前言。';
const _title = '初见';

class _Editions extends LegadoBookService {
  String? detailAuthor;
  int reads = 0;

  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => book.copyWith(author: detailAuthor);

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => [
    LegadoChapterItem(index: 0, title: _title, url: '${source.sourceId}/1'),
    LegadoChapterItem(index: 1, title: '归途', url: '${source.sourceId}/2'),
    LegadoChapterItem(index: 2, title: '归途', url: '${source.sourceId}/3'),
  ];

  @override
  Future<List<LegadoChapterItem>> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) => toc(source, book);

  @override
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async {
    reads++;
    final raw = book.sourceUrl == _second.sourceId ? '$_prefix$_text' : _text;
    return LegadoChapterContent(
      title: chapter.title,
      paragraphs: [raw],
      rawText: raw,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sources = LegadoSourceStore.instance;
  final history = LibraryStore.instance;
  final shelf = ShelfStore.instance;
  final groups = ShelfGroupStore.instance;
  final cache = ChapterCacheStore.instance;
  final bookmarks = ReaderBookmarkStore.instance;
  final before = LegadoReaderBridge.toShelfMediaItem(_first, _a);
  final after = LegadoReaderBridge.toShelfMediaItem(_second, _b);
  late Directory root;
  late _Editions service;
  late LegadoSwitch coordinator;
  late ReaderBookmark mark;
  late String group;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('legado-editions-');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    sources.resetForTest();
    await sources.upsertAll([_first, _second]);
    await history.init();
    await shelf.init();
    await groups.init();
    service = _Editions();
    coordinator = LegadoSwitch(service: service);
    final toc = await service.toc(_first, _a);
    await shelf.updateRecord(
      ShelfRecord(
        item: before.copyWith(cover: 'custom.png'),
        addedAt: DateTime.fromMillisecondsSinceEpoch(12),
        editedFields: {'cover'},
      ),
    );
    group = await groups.addGroup('待读');
    await groups.assignMany([before], group);
    expect(
      await LegadoReaderCatalogue.cacheVerifiedChapter(
        _a,
        toc,
        0,
        _text,
        cache.writeToken(before.id),
      ),
      isTrue,
    );
    mark = ReaderBookmark(
      bookId: before.id,
      chapterId: toc.first.chapterId,
      title: _title,
      text: _text,
      sourceOffset: _title.length + 1,
      createdAt: 123,
      note: '渡口',
    );
    await bookmarks.add(mark);
    await history.addHistory({
      'id': before.id,
      'bookId': before.id,
      'contentId': before.id,
      'kind': 'book',
      'source': before.source,
      'title': before.title,
      'time': 15,
      'chapterId': mark.chapterId,
      'positionVersion': 2,
      'textOffset': mark.sourceOffset,
    });
  });
  tearDown(() async {
    LegadoSwitchJournal.checkpoint = null;
    service.close();
    await cache.closeForTesting();
    await bookmarks.drainWritesForTesting();
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<LegadoSwitchTarget> prepare({
    bool reverse = false,
    LegadoBookItem? candidate,
  }) async => (await coordinator.prepare(
    current: reverse ? _b : _a,
    candidate: candidate ?? (reverse ? _a : _b),
    choose: (_, _, _) async => fail('唯一匹配不应打开章节选择'),
  ))!;

  test('书架换源后最近记录唯一，封面、分组、段落和有笔记的书签往返保持', () async {
    final target = await prepare();
    expect(target.preview.textOffset, mark.sourceOffset + _prefix.length);
    await coordinator.commit(_first, _a, target);
    expect(history.historySnapshot().single['id'], after.id);
    expect(history.historySnapshot().single['cover'], 'custom.png');
    expect(shelf.recordOf(after)!.item.cover, 'custom.png');
    expect(groups.groupOf(after), group);
    expect((await LegadoSwitchEditions.load(_b)).previous, before.id);
    expect(await bookmarks.loadBook(before.id), isEmpty);
    final migrated = (await bookmarks.loadBook(after.id)).single;
    expect(migrated.sourceOffset, target.preview.textOffset);
    expect(migrated.chapterId, target.chapters.first.chapterId);
    expect(migrated.note, '渡口');
    expect(migrated.createdAt, mark.createdAt);
    final original = await history.historyEntry(before.id);
    expect(original?['chapterId'], mark.chapterId);
    await coordinator.commit(
      _second,
      _b,
      await prepare(reverse: true),
      expectedProgress: original,
    );
    expect(history.historySnapshot().single['id'], before.id);
    expect((await bookmarks.loadBook(before.id)).single.toMap(), mark.toMap());
    expect((await LegadoSwitchEditions.load(_a)).previous, after.id);
    expect(shelf.recordOf(before)!.item.cover, 'custom.png');
    expect(groups.groupOf(before), group);
    expect(service.reads, 2);
    expect(await cache.cachedChapterCounts([before.id, after.id]), {
      before.id: 1,
      after.id: 1,
    });
  });

  test('试读前后都没有历史时，期间的清空仍阻止换源重建进度', () async {
    await history.clearHistory();
    final target = (await coordinator.prepare(
      current: _a,
      candidate: _b,
      currentChapter: LegadoReaderBridge.readerChaptersOf(
        await service.toc(_first, _a),
      )[1],
      currentToc: await service.toc(_first, _a),
      choose: (_, _, _) async => 1,
    ))!;
    await history.clearHistory();
    await expectLater(coordinator.commit(_first, _a, target), throwsStateError);
    expect(shelf.containsItem(before), isTrue);
    expect(history.historySnapshot(), isEmpty);
    expect(await cache.cachedChapterIds(after.id), isEmpty);
  });

  test('换源写入期间追加的分组修改获胜，旧版本和进度保留', () async {
    final target = await prepare();
    final newer = await groups.addGroup('后来修改');
    LegadoSwitchJournal.checkpoint = (step) async {
      if (step == 'marks') await groups.assignMany([after], newer);
    };
    await expectLater(coordinator.commit(_first, _a, target), throwsStateError);
    expect(groups.groupOf(after), newer);
    expect(shelf.containsItem(before), isTrue);
    expect(history.historySnapshot().single['id'], before.id);
    expect((await bookmarks.loadBook(before.id)).single.toMap(), mark.toMap());
  });

  test('已写入试读正文后又清理目标缓存，书架和书签不跟随失效试读', () async {
    final target = await prepare();
    var cleared = false;
    LegadoSwitchJournal.checkpoint = (step) async {
      if (step != 'both') return;
      expect(await cache.cachedChapterIds(after.id), isNotEmpty);
      await cache.clear(bookId: after.id);
      cleared = true;
    };
    await expectLater(coordinator.commit(_first, _a, target), throwsStateError);
    expect(cleared, isTrue);
    expect(await cache.cachedChapterIds(after.id), isEmpty);
    expect(await cache.cachedChapterIds(before.id), {mark.chapterId});
    expect(shelf.records().single.item.id, before.id);
    expect(history.historySnapshot().single['id'], before.id);
    expect((await bookmarks.loadBook(before.id)).single.note, mark.note);
    expect((await LegadoSwitchEditions.load(_b)).previous, isNull);
  });

  test('未入架书籍恢复时不复活已清空的进度、不覆盖后续保存的笔记', () async {
    await shelf.toggle(before);
    final target = await prepare();
    LegadoSwitchJournal.checkpoint = (step) async {
      if (step == 'swapped') throw StateError('模拟确认写入前退出');
    };
    await expectLater(coordinator.commit(_first, _a, target), throwsStateError);
    LegadoSwitchJournal.checkpoint = null;
    final moved = (await bookmarks.loadBook(after.id)).single;
    await bookmarks.add(
      ReaderBookmark.fromMap({...moved.toMap(), 'note': '重开后修改'})!,
    );
    await history.clearHistory();
    await LegadoSwitchJournal.recover();
    expect(history.historySnapshot(), isEmpty);
    expect(await history.historyEntry(before.id), isNull);
    expect((await bookmarks.loadBook(after.id)).single.note, '重开后修改');
    expect(await bookmarks.loadBook(before.id), isEmpty);
    expect(shelf.records(), isEmpty);
    expect((await LegadoSwitchEditions.load(_b)).previous, isNull);
  });

  test('新旧书架记录并存时退出，冷启动恢复原版；移除原版后保留新版', () async {
    final prefs = await SharedPreferences.getInstance();
    final checkpoints = <String, Map<String, Object>>{};
    LegadoSwitchJournal.checkpoint = (step) async {
      final copy = await Directory('${root.path}/$step').create();
      // Snapshot the actual Hive files while the transaction is still in
      // progress. No rollback/finally block can edit this copy afterwards.
      await for (final file in root.list()) {
        if (file is File && file.path.endsWith('.hive')) {
          await file.copy('${copy.path}/${file.uri.pathSegments.last}');
        }
      }
      checkpoints[step] = {
        for (final key in prefs.getKeys()) key: prefs.get(key)!,
      };
    };
    await coordinator.commit(_first, _a, await prepare());
    expect(checkpoints.keys, [
      'prepared',
      'group',
      'marks',
      'history',
      'previous',
      'both',
      'swapped',
    ]);
    LegadoSwitchJournal.checkpoint = null;
    for (final step in checkpoints.keys) {
      await cache.closeForTesting();
      await bookmarks.drainWritesForTesting();
      await Hive.close();
      Hive.init('${root.path}/$step');
      SharedPreferences.setMockInitialValues(checkpoints[step]!);
      await history.init();
      await shelf.init();
      await groups.init();
      if (step == 'both') {
        expect(shelf.containsItem(before), isTrue);
        expect(shelf.containsItem(after), isTrue);
      }
      final committed = step == 'swapped';
      await LegadoSwitchJournal.recover();
      await LegadoSwitchJournal.recover();
      final current = committed ? after : before;
      expect(shelf.records().single.item.id, current.id, reason: step);
      expect(shelf.recordOf(current)!.item.cover, 'custom.png', reason: step);
      expect(history.historySnapshot().single['id'], current.id, reason: step);
      expect(
        groups.groupOf(after),
        committed ? group : ShelfGroupStore.unfiled,
        reason: step,
      );
      expect(
        (await bookmarks.loadBook(current.id)).single.note,
        '渡口',
        reason: step,
      );
      expect(
        await bookmarks.loadBook(committed ? before.id : after.id),
        isEmpty,
        reason: step,
      );
      expect(
        (await LegadoSwitchEditions.load(_b)).previous,
        committed ? before.id : null,
        reason: step,
      );
    }
  });

  test('同名异作者在搜索和详情两个阶段都不可换源', () async {
    await expectLater(
      prepare(candidate: _b.copyWith(author: '林二')),
      throwsStateError,
    );
    service.detailAuthor = '林二';
    await expectLater(prepare(), throwsStateError);
    expect(service.reads, 0);
    expect(history.historySnapshot().single['id'], before.id);
    expect((await bookmarks.loadBook(before.id)).single.key, mark.key);
    expect(shelf.containsItem(before), isTrue);
  });

  test('试读期间原书进度发生变化，保留新进度和原书签', () async {
    final target = await prepare();
    await history.updateProgress(before.id, 1, 0.5);
    await expectLater(coordinator.commit(_first, _a, target), throwsStateError);
    expect(history.historySnapshot().single['episode'], 1);
    expect((await bookmarks.loadBook(before.id)).single.key, mark.key);
    expect(await cache.cachedChapterIds(after.id), isEmpty);
  });

  test('重复章节无法定位时不猜序号，冲突书签保留两个版本', () async {
    await bookmarks.add(
      ReaderBookmark(
        bookId: before.id,
        chapterId: 'missing',
        title: '归途',
        text: '山河',
        sourceOffset: 0,
        createdAt: 8,
      ),
    );
    final target = await prepare();
    await bookmarks.add(
      ReaderBookmark(
        bookId: after.id,
        chapterId: target.chapters.first.chapterId,
        title: _title,
        text: _text,
        sourceOffset: target.preview.textOffset,
        createdAt: 9,
        note: '保留原有笔记',
      ),
    );
    await coordinator.commit(_first, _a, target);
    expect(coordinator.retainedBookmarks, 2);
    expect(await bookmarks.loadBook(before.id), hasLength(2));
    expect((await bookmarks.loadBook(after.id)).single.note, '保留原有笔记');
  });

  test('迁移途中目标失效时还原书签、历史、上个书源和分组', () async {
    final target = await prepare();
    final snapshot = history.historySnapshot();
    bookmarks.changes.addListener(sources.resetForTest);
    try {
      await expectLater(
        coordinator.commit(_first, _a, target),
        throwsStateError,
      );
    } finally {
      bookmarks.changes.removeListener(sources.resetForTest);
    }
    expect(history.historySnapshot(), snapshot);
    expect(await history.historyEntry(after.id), isNull);
    expect(shelf.containsItem(before), isTrue);
    expect(groups.groupOf(after), ShelfGroupStore.unfiled);
    expect((await bookmarks.loadBook(before.id)).single.key, mark.key);
    expect(await bookmarks.loadBook(after.id), isEmpty);
    expect((await LegadoSwitchEditions.load(_b)).previous, isNull);
  });

  testWidgets('上个书源停用后仍可查看缓存，确认清除只影响指定版本', (tester) async {
    await tester.runAsync(() async {
      await coordinator.commit(_first, _a, await prepare());
      await sources.setEnabled(_first.sourceId, false);
      await LegadoCandidates.save(_b, [_a]);
    });
    await tester.binding.setSurfaceSize(const Size(390, 880));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final closed = showLegadoSwitchSheet(
      tester.element(find.byType(Scaffold)),
      source: _second,
      book: _b,
      service: service,
      search: AggregatedNovelSearchService(legadoCatalogLoader: () async => []),
    );
    Future<void> waitFor(Finder finder) async {
      final timer = Stopwatch()..start();
      while (finder.evaluate().isEmpty &&
          timer.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pumpAndSettle();
      expect(finder, findsWidgets);
    }

    final clear = find.byKey(ValueKey('switch-clear-${before.id}'));
    await waitFor(clear);
    expect(find.textContaining('上个书源'), findsOneWidget);
    expect(find.text('已缓存 1 章'), findsNWidgets(2));
    expect(
      tester
          .widget<ListTile>(find.byKey(ValueKey('switch-${before.id}')))
          .onTap,
      isNull,
    );
    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(clear, findsOneWidget);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认清除'));
    await waitFor(find.text('已缓存 0 章'));
    expect(find.text('已缓存 1 章'), findsOneWidget);
    Navigator.pop(tester.element(find.text('已缓存 1 章')));
    await tester.pumpAndSettle();
    await closed;
    late final Set<String> originalChapters, currentChapters;
    late final List<ReaderBookmark> currentBookmarks;
    late final String currentId;
    await completeReaderIo(tester, () async {
      originalChapters = await cache.cachedChapterIds(before.id);
      currentChapters = await cache.cachedChapterIds(after.id);
      currentId = history.historySnapshot().single['id'] as String;
      currentBookmarks = await bookmarks.loadBook(after.id);
      await cache.closeForTesting();
      await Hive.close();
    });
    expect(originalChapters, isEmpty);
    expect(currentChapters, hasLength(1));
    expect(currentId, after.id);
    expect(currentBookmarks, hasLength(1));
  });
}
