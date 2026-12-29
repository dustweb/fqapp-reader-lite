import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_switch.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';

// Mirrors two public source templates with invented HTML and no live hosts.
// Their paragraph breaks differ, so compare the text after removing whitespace.
const _first = LegadoBookSource(
  bookSourceName: '甲',
  bookSourceUrl: 'https://first.test',
  searchUrl: '/search?q={{key}}',
  ruleSearch: LegadoSearchRule(
    bookList: '//ul/li[position()>1]',
    bookUrl: '/a/@href',
    name: '/a/text()',
    author: '/span/text()',
  ),
  ruleBookInfo: LegadoBookInfoRule(tocUrl: '//a/@href'),
  ruleToc: LegadoTocRule(
    chapterList: '//dl/dd[position()>1]',
    chapterName: '/a/text()',
    chapterUrl: '/a/@href',
  ),
  ruleContent: LegadoContentRule(content: '//div[@id="content"]/text()'),
);

const _second = LegadoBookSource(
  bookSourceName: '乙',
  bookSourceUrl: 'https://second.test',
  searchUrl: '/search?q={{key}}',
  ruleSearch: LegadoSearchRule(
    bookList: '.cover@.line',
    bookUrl: 'a.1@href',
    name: 'a.1@text',
    author: 'a.2@text',
  ),
  ruleBookInfo: LegadoBookInfoRule(tocUrl: 'text.查看目录@href'),
  ruleToc: LegadoTocRule(
    chapterList: '.chapter@li',
    chapterName: 'a@text',
    chapterUrl: 'a@href',
    nextTocUrl: 'text.下一页@href',
  ),
  ruleContent: LegadoContentRule(
    content: '#nr1@html',
    nextContentUrl: 'text.下一页@href',
  ),
);

MockClient _fixtures(List<String> calls, {bool login = false}) {
  return MockClient((request) async {
    final url = request.url;
    calls.add(url.path);
    if (url.path == '/search') {
      expect(url.queryParameters, {'q': '山河'});
      return http.Response(
        '',
        301,
        headers: {
          'location': 'https://books.test/${url.host.split('.').first}/results',
        },
      );
    }
    expect(url.host, 'books.test');
    if (login && url.path == '/second/read/2') {
      return http.Response('', 302, headers: {'location': '/login'});
    }
    final html = switch (url.path) {
      '/first/results' =>
        '<ul><li>书名</li><li><a href="book">山河录</a><span>林一</span></li></ul>',
      '/first/book' => '<a href="toc">目录</a>',
      '/first/toc' =>
        '<dl><dd>最新</dd><dd><a href="1">第一章 春</a></dd><dd><a href="2">第二章 秋</a></dd></dl>',
      '/first/2' => '<div id="content">天色渐晚。小舟靠岸。渔火亮了。</div>',
      '/second/results' =>
        '<div class="cover"><div class="line"><a>小说</a><a href="book">山河录</a><a>林一</a></div></div>',
      '/second/book' => '<a href="toc/1">查看目录</a>',
      '/second/toc/1' =>
        '<ul class="chapter"><li><a href="../read/1">第一章 春</a></li></ul><a href="2">下一页</a>',
      '/second/toc/2' =>
        '<ul class="chapter"><li><a href="../read/2">第二章 秋</a></li><li><a href="../read/3">第三章 冬</a></li></ul>',
      '/second/read/2' => '<div id="nr1">天色渐晚。</div><a href="2b">下一页</a>',
      '/second/read/2b' => '<div id="nr1">小舟靠岸。</div><a href="2c">下一页</a>',
      '/second/read/2c' => '<div id="nr1">渔火亮了。</div><a href="3">下一页</a>',
      '/login' => '<p>请先登录</p>',
      _ => fail('意外请求 $url'),
    };
    return http.Response(
      html,
      200,
      headers: {'content-type': 'text/html; charset=utf-8'},
    );
  });
}

String _digest(String text) =>
    sha256.convert(utf8.encode(text.replaceAll(RegExp(r'\s+'), ''))).toString();

Future<void> _verifyPair(
  http.Client client,
  List<LegadoBookSource> pair, {
  required String keyword,
  required String name,
  required String author,
  required String expectedDigest,
  bool login = false,
}) async {
  expect(pair, hasLength(2));
  final store = LegadoSourceStore.instance;
  await store.upsertAll(pair);
  final service = LegadoBookService(
    client: client,
    tocCacheDirectoryProvider: () async => null,
  );
  addTearDown(service.close);
  final from = pair.first;
  final to = pair.last;
  Future<LegadoBookItem> lookup(LegadoBookSource source) async {
    final results = await service.search(source, keyword);
    final match = results.where((b) => b.name == name && b.author == author);
    expect(match, hasLength(1), reason: '搜索结果中应有唯一同名同作者版本');
    return match.single;
  }

  final book = await service.bookInfo(from, await lookup(from));
  final chapters = await service.toc(from, book);
  final readable = LegadoReaderBridge.readerChaptersOf(chapters);
  expect(readable.length, greaterThanOrEqualTo(2), reason: '原书源没有第 2 章');
  final chapter = readable[1];
  final content = await service.content(
    from,
    book,
    chapters.singleWhere((c) => c.chapterId == chapter.itemId),
  );
  expect(content.rawText.trim(), isNotEmpty);
  expect(_digest(content.rawText), expectedDigest, reason: '原书源第 2 章与参考正文不同');

  final candidate = await lookup(to);
  final switcher = LegadoSwitch(service: service);
  final preview = switcher.prepare(
    current: book,
    candidate: candidate,
    currentChapter: chapter,
    choose: (_, _, _) async => fail('同书同章应当自动匹配'),
  );
  final cache = ChapterCacheStore.instance;
  final history = LibraryStore.instance;
  final id = candidate.scopedBookId;
  if (login) {
    await expectLater(
      preview,
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', contains('正文为空')),
      ),
    );
    expect(await cache.cachedChapterIds(id), isEmpty);
    expect(await history.historyEntry(id), isNull);
    return;
  }
  final target = (await preview)!;
  final matched = target.chapters[target.index];
  expect(matched.title, chapter.title);
  await switcher.commit(from, book, target);
  await cache.closeForTesting();
  final progress = await history.historyEntry(id);
  expect(progress?['chapterId'], matched.chapterId);
  expect(progress?['episode'], 1);
  final text = await cache.read(bookId: id, chapterId: matched.chapterId);
  expect(text, isNotNull);
  expect(
    _digest(ChapterContent.fromCacheText(text!).legacyText),
    expectedDigest,
    reason: '换源后离线回读应保留所有分页，不能串入下一章',
  );
}

// For a manual check, export exactly two trusted, enabled text sources in
// order. Both editions must have the same title, author and second chapter.
// Use the SHA-256 of Legado's second chapter body without whitespace (UTF-8).
// flutter test --dart-define=LEGADO_PAIR=build/pair.json \
//   --dart-define=LEGADO_KEY=... --dart-define=LEGADO_TITLE=... \
//   --dart-define=LEGADO_AUTHOR=... --dart-define=LEGADO_SHA256=... \
//   test/legado_source_roundtrip_test.dart
class _LiveHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('legado-pair-');
    Hive.init(dir.path);
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
  });
  tearDown(() async {
    await ChapterCacheStore.instance.closeForTesting();
    await Hive.close();
    await dir.delete(recursive: true);
  });
  for (final login in [false, true]) {
    test(
      login ? '换源试读跳转到登录页时不写入空正文或进度' : '跨站跳转后按书名和作者换源，合并两页目录和三页正文，再离线回读',
      () async {
        final calls = <String>[];
        await _verifyPair(
          _fixtures(calls, login: login),
          [_first, _second],
          keyword: '山河',
          name: '山河录',
          author: '林一',
          expectedDigest: _digest('天色渐晚。小舟靠岸。渔火亮了。'),
          login: login,
        );
        expect(calls, [
          '/search',
          '/first/results',
          '/first/book',
          '/first/toc',
          '/first/2',
          '/search',
          '/second/results',
          '/second/book',
          '/second/toc/1',
          '/second/toc/2',
          '/second/read/2',
          if (login) '/login' else ...['/second/read/2b', '/second/read/2c'],
        ]);
      },
    );
  }
  const path = String.fromEnvironment('LEGADO_PAIR');
  if (path.isNotEmpty) {
    test('手动对照 Legado 第二章并验证两份书源的换源结果', () async {
      const keyword = String.fromEnvironment('LEGADO_KEY');
      const title = String.fromEnvironment('LEGADO_TITLE');
      const author = String.fromEnvironment('LEGADO_AUTHOR');
      const digest = String.fromEnvironment('LEGADO_SHA256');
      expect([keyword, title, author], everyElement(isNotEmpty));
      expect(digest, matches(RegExp(r'^[0-9a-f]{64}$')));
      final pair = LegadoBookSource.parseJsonText(
        await File(path).readAsString(),
      );
      await HttpOverrides.runWithHttpOverrides(() async {
        final client = http.Client();
        try {
          await _verifyPair(
            client,
            pair,
            keyword: keyword,
            name: title,
            author: author,
            expectedDigest: digest,
          );
        } finally {
          client.close();
        }
      }, _LiveHttp());
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}
