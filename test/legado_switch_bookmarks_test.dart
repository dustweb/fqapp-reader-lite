import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_switch_bookmarks.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';

const _from = 'legado:old';
const _to = 'legado:new';
const _title = '第1章 归途';
const _newTitle = '第一章 归途';
const _line = '潮声沿着窄窄的石阶，一直追到了岸上。';
const _second = '白帆落在岸边，老船工说，天快亮了。';
const _prefix = '旧卷前序。';
const _old = 'old-id';
const _target = LegadoChapterItem(
  index: 0,
  title: _newTitle,
  url: 'https://other.example.test/1',
);
const _preview = LegadoChapterItem(
  index: 1,
  title: '第2章 离港',
  url: 'https://other.example.test/2',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = ReaderBookmarkStore.instance;
  final cache = ChapterCacheStore.instance;
  final original = Chapter(itemId: _old, title: _title, volumeName: '');
  final start = _title.length + 1;
  final newStart = _newTitle.length + 1;
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('legado-switch-bookmarks-');
    Hive.init(root.path);
    ReaderBookmarkStore.hiveReady = true;
  });

  tearDown(() async {
    await cache.closeForTesting();
    await store.drainWritesForTesting();
    ReaderBookmarkStore.hiveReady = false;
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> cacheText(String book, String body) => cache.write(
    bookId: book,
    chapterId: book == _from ? _old : _target.chapterId,
    title: book == _from ? _title : _newTitle,
    text: ChapterContent.fromPlainText(body).toCacheText(),
    pinned: true,
  );

  ReaderBookmark mark(int offset, String excerpt) => ReaderBookmark(
    bookId: _from,
    chapterId: _old,
    title: _title,
    text: excerpt,
    sourceOffset: offset,
    createdAt: 300 + offset,
    note: '第 $offset 字的笔记',
  );

  Future<int> apply({String? preview}) async {
    final plan = await planLegadoBookmarks(
      from: _from,
      to: _to,
      originalChapters: [original],
      chapters: [_target, _preview],
      sampleIndex: preview == null ? 1 : 0,
      sample: preview ?? '第二章内容',
    );
    if (!plan.moves.isEmpty) await store.moveMarks(plan.moves);
    return plan.retained;
  }

  test('非试读章重排段落并增加前序，多条书签按缓存原文迁移，保留笔记和时间', () async {
    final a = mark(start, '替换后的文本');
    final b = mark(start + _line.length + 1, _second);
    await store.add(a);
    await store.add(b);
    await cacheText(_from, '$_line\n$_second');
    await cacheText(_to, '$_prefix\n$_line$_second');
    expect(await apply(), 0);
    expect(await store.loadBook(_from), isEmpty);
    final moved = await store.loadBook(_to);
    final first = newStart + _prefix.length + 1;
    expect(moved.map((m) => m.sourceOffset), [first + _line.length, first]);
    expect(moved.map((m) => m.note), [b.note, a.note]);
    expect(moved.map((m) => m.createdAt), [b.createdAt, a.createdAt]);
    expect(moved.last.text, a.text);
    expect(moved.last.chapterId, _target.chapterId);
  });

  test('试读优先使用最新正文，靠上文区分两处相同摘录', () async {
    final offset = start + _line.length + _second.length;
    await store.add(mark(offset, _line));
    await cacheText(_from, '$_line$_second$_line');
    await cacheText(_to, _line);
    expect(await apply(preview: '$_prefix$_line$_second$_line'), 0);
    expect(
      (await store.loadBook(_to)).single.sourceOffset,
      newStart + _prefix.length + _line.length + _second.length,
    );
  });

  test('原章缓存缺失时用唯一摘录，保留重复、缺失和过短摘录', () async {
    await cacheText(_to, '$_line\n$_second\n$_line');
    await store.add(mark(start, _line));
    await store.add(mark(start + 1, _second));
    await store.add(mark(start + 2, '并未出现在任何一版正文里的句子'));
    await store.add(mark(start + 3, '潮声'));
    expect(await apply(), 3);
    expect(
      (await store.loadBook(_to)).single.sourceOffset,
      newStart + _line.length + 1,
    );
    expect((await store.loadBook(_from)).map((m) => m.text), [
      '潮声',
      '并未出现在任何一版正文里的句子',
      _line,
    ]);
  });

  test('无目标正文不沿用猜测偏移，章首可直接迁移，不产生新缓存', () async {
    final body = mark(start, _line);
    await store.add(body);
    await store.add(mark(0, _line));
    expect(await apply(), 1);
    expect((await store.loadBook(_from)).single.toMap(), body.toMap());
    expect((await store.loadBook(_to)).single.sourceOffset, 0);
    expect(await cache.read(bookId: _to, chapterId: _target.chapterId), isNull);
  });

  test('两条书签重定位到同一偏移时不覆盖笔记，允许按计划撤销', () async {
    final a = mark(start, _line);
    final b = mark(start + 4, _line);
    await store.add(a);
    await store.add(b);
    final plan = await planLegadoBookmarks(
      from: _from,
      to: _to,
      originalChapters: [original],
      chapters: [_target],
      sampleIndex: 0,
      sample: _line,
    );
    expect(plan.retained, 1);
    await store.moveMarks(plan.moves);
    expect((await store.loadBook(_from)).single.note, a.note);
    expect((await store.loadBook(_to)).single.note, b.note);
    await store.moveMarks(plan.moves, undo: true);
    expect((await store.loadBook(_from)).map((m) => m.toMap()), [
      b.toMap(),
      a.toMap(),
    ]);
    expect(await store.loadBook(_to), isEmpty);
  });
}
