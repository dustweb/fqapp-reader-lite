import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_rule_engine.dart';
import 'package:fqapp/services/legado_source_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('目录缓存隔离和主动校验', () {
    const source = LegadoBookSource(
      bookSourceUrl: 'https://row.example.test',
      bookSourceName: '测试',
      searchUrl: 'https://row.example.test/search?q={{key}}',
      ruleSearch: LegadoSearchRule(
        bookList: r'$.books[*]',
        name: r'$.title',
        bookUrl: r'$.url',
      ),
      ruleBookInfo: LegadoBookInfoRule(tocUrl: r'$.toc'),
      ruleToc: LegadoTocRule(
        chapterList: r'$.rows[*]',
        chapterName: r'$.title',
        chapterUrl: r'$.url',
      ),
      ruleContent: LegadoContentRule(content: '#content@html'),
    );
    const book = LegadoBookItem(
      sourceUrl: 'https://row.example.test',
      sourceName: '测试',
      bookUrl: 'https://row.example.test/book/1',
      name: 'Test',
      tocUrl: 'https://row.example.test/toc',
    );
    const body =
        '{"rows":[{"title":"Chapter","url":"/ch/1","newUrl":"/ch/2"}]}';

    test('更新目录规则中的章节地址时，应重新解析链接', () async {
      final svc = LegadoBookService(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      addTearDown(svc.close);
      final updated = source.copyWith(
        ruleToc: const LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.title',
          chapterUrl: r'$.newUrl',
        ),
      );
      expect((await svc.toc(source, book)).single.url, endsWith('/ch/1'));
      expect((await svc.toc(updated, book)).single.url, endsWith('/ch/2'));
    });

    test('共用目录地址但按书籍生成章节地址时，两本书不能串目录', () async {
      final svc = LegadoBookService(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      addTearDown(svc.close);
      final updated = source.copyWith(
        ruleToc: const LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.title',
          chapterUrl: '@js:book.bookUrl + "/ch"',
        ),
      );
      const other = LegadoBookItem(
        sourceUrl: 'https://row.example.test',
        sourceName: '测试',
        bookUrl: 'https://row.example.test/book/2',
        name: 'Test',
        tocUrl: 'https://row.example.test/toc',
      );
      expect((await svc.toc(updated, book)).single.url, endsWith('/book/1/ch'));
      expect(
        (await svc.toc(updated, other)).single.url,
        endsWith('/book/2/ch'),
      );
    });

    test('书源变量改变时不能沿用内存或磁盘中的旧线路', () async {
      final dir = await Directory.systemTemp.createTemp('legado-mirror-');
      addTearDown(() => dir.delete(recursive: true));
      final service = LegadoBookService(
        client: MockClient((_) async => http.Response(body, 200)),
        tocCacheDirectoryProvider: () async => dir,
      );
      addTearDown(service.close);
      final dynamicSource = source.copyWith(
        ruleToc: const LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.title',
          chapterUrl:
              '@js:"https://mirror.test/" + source.getVariable() + "/1"',
        ),
      );
      final store = LegadoSourceStore.instance;
      addTearDown(store.resetForTest);
      await store.setSourceVariable(source.sourceKey, 'east');
      expect(
        (await service.toc(dynamicSource, book)).single.url,
        endsWith('/east/1'),
      );
      await store.setSourceVariable(source.sourceKey, 'west');
      expect(await service.cachedToc(dynamicSource, book), isNull);
      expect(
        (await service.toc(dynamicSource, book)).single.url,
        endsWith('/west/1'),
      );
    });

    test('同来源的详情初始化失败时，不能用另一本书的脚本状态拉取正文', () async {
      final scripted = source.copyWith(
        ruleBookInfo: const LegadoBookInfoRule(
          init:
              '@js:(function(){cache.put("current",book.name);return result;})()',
        ),
        ruleContent: const LegadoContentRule(
          content: '@js:cache.get("current")',
        ),
      );
      const another = LegadoBookItem(
        sourceUrl: 'https://row.example.test',
        sourceName: '测试',
        bookUrl: 'https://row.example.test/book/2',
        name: 'Another',
      );
      var offline = false;
      var contentRequests = 0;
      final service = LegadoBookService(
        client: MockClient((request) async {
          if (request.url.path == '/book/1' && offline) {
            throw StateError('offline');
          }
          if (request.url.path == '/ch/1') contentRequests++;
          return http.Response(body, 200);
        }),
      );
      addTearDown(service.close);
      await service.bookInfo(scripted, book);
      final chapter = (await service.toc(scripted, book)).single;
      await service.bookInfo(scripted, another);
      offline = true;
      await expectLater(
        service.content(scripted, book, chapter),
        throwsStateError,
      );
      expect(contentRequests, 0);
      offline = false;
      expect(
        (await service.content(scripted, book, chapter)).rawText,
        book.name,
      );
    });

    test('重新校验书源应实际请求目录', () async {
      var down = false;
      var requests = 0;
      final svc = LegadoBookService(
        client: MockClient((req) async {
          switch (req.url.path) {
            case '/search':
              return http.Response(
                '{"books":[{"title":"Test","url":"/book/1"}]}',
                200,
              );
            case '/book/1':
              return http.Response('{"toc":"/toc"}', 200);
            case '/toc':
              requests++;
              return down
                  ? http.Response('{"rows":[]}', 200)
                  : http.Response(body, 200);
            case '/ch/1':
              return http.Response('<div id="content"><p>Body</p></div>', 200);
            default:
              return http.Response('failure', 500);
          }
        }),
      );
      addTearDown(svc.close);
      await svc.toc(source, book);
      final initial = await svc.validateSource(source, defaultKeyword: 'test');
      expect(initial.ok, isTrue, reason: initial.message);
      down = true;
      final again = await svc.validateSource(source, defaultKeyword: 'test');
      expect(again.ok, isFalse, reason: again.stage);
      expect(again.stage, '目录解析');
      expect(requests, 3);
    });
  });

  test('simple JSON paths and templates keep row values isolated', () async {
    final httpClient = LegadoHttpClient(
      client: MockClient((_) async => http.Response('', 200)),
    );
    final engine = LegadoRuleEngine(
      jsEngine: LegadoJsEngine(httpClient: httpClient),
    );
    const source = LegadoBookSource(
      bookSourceUrl: 'https://row.example.test',
      bookSourceName: '行解析',
    );
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: 'https://row.example.test',
      variables: {'bid': '9'},
    );

    const rowA =
        '{"id":1001,"title":"第一章","url":"https://row.example.test/c/1001",'
        '"nested":{"name":"甲"},"tags":["a","b"]}';
    const rowB =
        '{"id":1002,"title":"第二章","url":"https://row.example.test/c/1002"}';

    expect(await engine.evalString(r'$.title', content: rowA, ctx: ctx), '第一章');
    expect(
      await engine.evalString(r'$.nested.name', content: rowA, ctx: ctx),
      '甲',
    );
    expect(await engine.evalString(r'$.missing', content: rowA, ctx: ctx), '');
    expect(
      await engine.evalString(
        r'https://row.example.test/read?bid={{@get:bid}}&cid={{$.id}}',
        content: rowA,
        ctx: ctx,
      ),
      'https://row.example.test/read?bid=9&cid=1001',
    );
    expect(await engine.evalString(r'$.title', content: rowB, ctx: ctx), '第二章');
    expect(await engine.evalElements(r'$.tags', content: rowA, ctx: ctx), [
      'a',
      'b',
    ]);
  });

  test(
    'TOC cache avoids refetching large directories until book changes',
    () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'rows': [
                {
                  'id': 1 + requests * 10,
                  'title': '第1章',
                  'url': 'https://toc.example.test/1',
                },
                {
                  'id': 2 + requests * 10,
                  'title': '第2章',
                  'url': 'https://toc.example.test/2',
                },
              ],
            }),
          ),
          200,
        );
      });
      final service = LegadoBookService(client: client);
      addTearDown(service.close);

      const source = LegadoBookSource(
        bookSourceUrl: 'https://toc.example.test',
        bookSourceName: '目录缓存测试',
        ruleToc: LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.title',
          chapterUrl: r'$.url',
        ),
      );
      const book = LegadoBookItem(
        sourceUrl: 'https://toc.example.test',
        sourceName: '目录缓存测试',
        bookUrl: 'https://toc.example.test/book/1',
        tocUrl: 'https://toc.example.test/toc/1',
        name: '帝霸',
        lastChapter: '第2章',
      );

      final first = await service.toc(source, book);
      final second = await service.toc(source, book);
      expect(first.map((c) => c.title), ['第1章', '第2章']);
      expect(second.map((c) => c.title), ['第1章', '第2章']);
      expect(requests, 1);

      final changed = await service.toc(
        source,
        LegadoBookItem(
          sourceUrl: book.sourceUrl,
          sourceName: book.sourceName,
          bookUrl: book.bookUrl,
          tocUrl: book.tocUrl,
          name: book.name,
          lastChapter: '第3章',
        ),
      );
      expect(requests, 2);
      expect(changed.first.index, 0);
    },
  );

  test(
    'TOC disk cache survives service restarts and serves cachedToc offline',
    () async {
      final dir = await Directory.systemTemp.createTemp('fqapp-toc-disk-');
      addTearDown(() async {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      });
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'rows': [
                {
                  'id': 1,
                  'title': '第1章',
                  'url': 'https://toc.example.test/disk/1',
                },
                {
                  'id': 2,
                  'title': '第2章',
                  'url': 'https://toc.example.test/disk/2',
                },
              ],
            }),
          ),
          200,
        );
      });
      const source = LegadoBookSource(
        bookSourceUrl: 'https://toc.example.test',
        bookSourceName: '磁盘缓存测试',
        ruleToc: LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.title',
          chapterUrl: r'$.url',
        ),
      );
      const book = LegadoBookItem(
        sourceUrl: 'https://toc.example.test',
        sourceName: '磁盘缓存测试',
        bookUrl: 'https://toc.example.test/book/2',
        tocUrl: 'https://toc.example.test/toc/2',
        name: '磁盘目录',
        lastChapter: '第2章',
      );

      final first = LegadoBookService(
        client: client,
        tocCacheDirectoryProvider: () async => dir,
      );
      expect((await first.toc(source, book)).length, 2);
      expect(requests, 1);
      first.close();

      var offlineRequests = 0;
      final second = LegadoBookService(
        client: MockClient((_) async {
          offlineRequests++;
          return http.Response('offline', 500);
        }),
        tocCacheDirectoryProvider: () async => dir,
      );
      addTearDown(second.close);

      // A restart must not make another book or a changed extraction rule
      // eligible for this cache file, even when URL and metadata agree.
      final other = LegadoBookItem(
        sourceUrl: book.sourceUrl,
        sourceName: book.sourceName,
        bookUrl: 'https://toc.example.test/book/3',
        tocUrl: book.tocUrl,
        name: book.name,
        lastChapter: book.lastChapter,
      );
      expect(await second.cachedToc(source, other), isNull);
      final changedRule = source.copyWith(
        ruleToc: const LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.name',
          chapterUrl: r'$.url',
        ),
      );
      expect(await second.cachedToc(changedRule, book), isNull);
      final cached = await second.cachedToc(source, book);
      expect(cached?.map((c) => c.title).toList(), ['第1章', '第2章']);
      final loaded = await second.toc(source, book);
      expect(loaded.map((c) => c.title).toList(), ['第1章', '第2章']);
      expect(loaded.first.index, 0);
      expect(offlineRequests, 0);

      final changed = await second.cachedToc(
        source,
        LegadoBookItem(
          sourceUrl: book.sourceUrl,
          sourceName: book.sourceName,
          bookUrl: book.bookUrl,
          tocUrl: book.tocUrl,
          name: book.name,
          lastChapter: '第3章',
        ),
      );
      expect(changed, isNull);
    },
  );
}
