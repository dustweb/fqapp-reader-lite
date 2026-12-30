import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:js_interpreter/js_interpreter.dart' show JSInterpreter;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

const _base = 'https://books.example.test';
const _source = LegadoBookSource(
  bookSourceUrl: _base,
  bookSourceName: '作用域',
  searchUrl: '/search?key={{key}}&page={{page}}',
);
const _book = LegadoBookItem(
  sourceUrl: _base,
  sourceName: '作用域',
  bookUrl: '$_base/book',
  name: 'One',
  tocUrl: '$_base/toc',
);

LegadoBookService _service(MockClientHandler handler, [Directory? directory]) {
  final service = LegadoBookService(
    client: MockClient(handler),
    tocCacheDirectoryProvider: () async => directory,
  );
  addTearDown(service.close);
  return service;
}

http.Response _json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<Directory> _directory() async {
  final dir = await Directory.systemTemp.createTemp('legado-rule-scope-');
  addTearDown(() => dir.delete(recursive: true));
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });
  tearDown(() {
    store.resetForTest();
    LegadoWebViewClient.debugHandler = null;
  });

  test('搜索与动态发现页逐行隔离变量，先按书籍链接去重再反序', () async {
    final source = _source.copyWith(
      exploreUrl: '@js:[{title:"热门",url:"/hot?page={{page}}"}]',
      ruleExplore: const LegadoExploreRule(bookList: r'-$.rows'),
      ruleSearch: const LegadoSearchRule(
        bookList: r'$.rows',
        name:
            r'$.name@js:(function(){if(result==="A")java.put("note","first");return result;})()',
        author: '@js:book.name + ":" + java.get("note")',
        kind: r'@put:{"id":"$.id"}$.kind',
        bookUrl: '/books/{{@get:{id}}}',
      ),
      ruleBookInfo: const LegadoBookInfoRule(
        tocUrl: '@js:"/toc/"+java.get("id")',
      ),
    );
    final service = _service((request) async {
      if (request.url.path.startsWith('/books/')) return _json({});
      expect(request.url.queryParameters['page'], '2');
      return _json({
        'rows': [
          {'name': 'A', 'id': 1},
          {'name': 'B', 'id': 2},
          {'name': 'duplicate', 'id': 1},
        ],
      });
    });
    final found = await service.search(source, 'one', page: 2);
    expect(found.map((b) => b.name), ['A', 'B']);
    expect(found.map((b) => b.author), ['A:first', 'B:']);
    expect((await service.bookInfo(source, found.last)).tocUrl, '$_base/toc/2');
    final channel = (await service.parseExploreChannels(source)).single;
    expect(channel.title, '热门');
    final hot = await service.explore(source, channel.url, page: 2);
    expect(hot.map((b) => b.name), ['B', 'A']);
    expect(hot.map((b) => b.author), ['B:', 'A:first']);
    expect((await service.bookInfo(source, hot.last)).tocUrl, '$_base/toc/1');
  });

  test('JSON @put 保留值内逗号、冒号、引号和右花括号', () async {
    final service = _service((_) async => fail('unexpected request'));
    final vars = jsonEncode({'label': '@js:"a,b:c}d"', 'row': r'$.id'});
    final text = await service.ruleEngine.evalString(
      '@put:$vars{{@get:{label}}}-{{@get:{row}}}',
      content: '{"id":7}',
      ctx: LegadoJsContext(source: _source, baseUrl: _base),
    );
    expect(text, 'a,b:c}d-7');
  });

  test('目录分页与章节各有作用域，正文继承详情变量，内存命中保留变量且不写入目录文件', () async {
    final dir = await _directory();
    final source = _source.copyWith(
      ruleBookInfo: const LegadoBookInfoRule(
        name: r'@put:{"topic":"$.tag"}$.title',
      ),
      ruleToc: const LegadoTocRule(
        preUpdateJs: 'book.putVariable("pre","before")',
        chapterList: r'$.rows',
        chapterName:
            r'$.name@js:(function(){if(result==="A")java.put("topic","local");return result;})()',
        chapterUrl: '/read/{{@get:{title}}}',
        isVip: '@js:chapter.title==="B"',
        isPay: '@js:chapter.isVip',
        nextTocUrl: '@js:page===1 ? "/toc/"+java.get("topic") : ""',
        formatJs: 'title+"-"+index',
      ),
      ruleContent: const LegadoContentRule(
        content:
            '@js:[java.get("topic"), book.getVariable("topic"), chapter.getVariable("topic"), java.get("title"), java.get("bookName"), java.get("pre"), chapter.isPay].join("|")',
      ),
    );
    final calls = <String>[];
    final service = _service((request) async {
      calls.add(request.url.path);
      return switch (request.url.path) {
        '/book' => _json({'tag': 'default', 'title': 'One'}),
        '/toc' => _json({
          'rows': [
            {'name': 'A'},
          ],
        }),
        '/toc/default' => _json({
          'rows': [
            {'name': 'B'},
          ],
        }),
        '/read/A' || '/read/B' => _json({}),
        _ => fail('unexpected URL ${request.url}'),
      };
    }, dir);
    final info = await service.bookInfo(source, _book);
    await service.toc(source, _book);
    final toc = (await service.cachedToc(source, _book))!;
    expect(toc.map((c) => c.title), ['A-1', 'B-2']);
    expect(toc.map((c) => c.isPay), [false, true]);
    expect(
      (await service.content(source, _book, toc.first)).rawText,
      'local|default|local|A-1|One|before|false',
    );
    expect(
      (await service.content(source, _book, toc.last)).rawText,
      'default|default||B-2|One|before|true',
    );
    expect(calls, ['/book', '/toc', '/toc/default', '/read/A', '/read/B']);
    final cacheDir = await dir.list().single as Directory;
    expect(await cacheDir.list().toList(), isEmpty);
    final reopened = _service((_) async => fail('unexpected request'), dir);
    expect(await reopened.cachedToc(source, info), isNull);
  });

  test('普通章节、分卷和付费标记按 Legado isTrue 处理，重开目录保持结果', () async {
    final dir = await _directory();
    final source = _source.copyWith(
      ruleToc: const LegadoTocRule(
        chapterList: r'$.rows',
        chapterName: r'$.name',
        chapterUrl: r'$.url',
        isVip: r'$.vip',
        isVolume: r'$.volume',
        isPay: r'$.paid',
      ),
    );
    final service = _service(
      (request) async => _json({
        'rows': [
          {'name': 'preview', 'url': '/one'},
          {'name': 'Part', 'volume': 'yes'},
          {
            'name': 'One',
            'url': '/one',
            'volume': 'No',
            'vip': 'Not',
            'paid': '0.0',
          },
          {
            'name': 'Two',
            'url': '/two',
            'volume': '0.0',
            'vip': 'true',
            'paid': '1',
          },
        ],
      }),
      dir,
    );
    void check(List<LegadoChapterItem> toc) {
      expect(toc.map((c) => c.title), ['Part', 'One', 'Two']);
      expect(toc.map((c) => c.isVolume), [true, false, false]);
      expect(toc.map((c) => c.isVip), [false, false, true]);
      expect(toc.map((c) => c.isPay), [false, false, true]);
      expect(toc[1].nextChapterUrl, '$_base/two');
    }

    check(await service.toc(source, _book));
    final reopened = _service((_) async => fail('unexpected request'), dir);
    check((await reopened.cachedToc(source, _book))!);
  });

  test('正文拼页后再展开替换变量，空的第四段同样只返回首个匹配', () async {
    final service = _service(
      (req) async => req.url.path == '/a'
          ? _json({'text': 'A', 'next': '/b'})
          : _json({'text': 'B'}),
    );
    const chapter = LegadoChapterItem(
      index: 0,
      title: 'One',
      url: '$_base/a',
      ruleVariables: {'label': 'AB'},
    );
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: r'$.text',
        nextContentUrl: r'$.next',
        replaceRegex: r'##A\s+B##{{@get:{label}}}!',
      ),
    );
    expect((await service.content(source, _book, chapter)).rawText, 'AB!');
    for (final end in ['##', '###']) {
      final rule = r'##a(\d)##<$1>' + end;
      expect(
        await service.ruleEngine.evalString(
          rule,
          content: 'x a1 a2',
          ctx: LegadoJsContext(source: _source, baseUrl: _base),
        ),
        '<1>',
      );
    }
  });

  test('WebView 完整 IIFE 保留返回值，多句脚本按函数体且只执行一次', () {
    for (final expression in [
      '(function(){ document.calls++; return document.title.trim(); })();',
      '(() => { document.calls++; return document.title.trim(); })();',
      '(() => (document.calls++, document.title.trim()))();',
      '(function(){ document.calls++; return document.title.trim(); })(); // end',
    ]) {
      final js = JSInterpreter();
      js.eval('var document = {title: " 正文 ", calls: 0};');
      final script = LegadoWebViewClient.scriptForEvaluation(expression);
      expect(script, expression);
      expect(js.eval('document.calls').toString(), '0');
      expect(js.eval(script).toString(), '正文');
      expect(js.eval('document.calls').toString(), '1');
    }
    for (final body in [
      '(function(){ document.title = "正文"; })(); return document.title.trim();',
      '(function(){ document.calls++; })(); return document.title.trim();',
      '(() => { document.calls++; })(); return document.title.trim();',
    ]) {
      final js = JSInterpreter();
      js.eval('var document = {title: " 正文 ", calls: 0};');
      final script = LegadoWebViewClient.scriptForEvaluation(body);
      expect(script, '(function(){\n$body\n})()');
      expect(js.eval('document.calls').toString(), '0');
      expect(js.eval(script).toString(), '正文');
      expect(
        js.eval('document.calls').toString(),
        body.contains('calls++') ? '1' : '0',
      );
    }
  });

  test('WebView 保留立即执行函数的返回值，同源偏好不跨端口或重定向共享', () async {
    const expression = '(function(){return "x";})()';
    expect(LegadoWebViewClient.scriptForEvaluation(expression), expression);
    expect(
      LegadoWebViewClient.scriptForEvaluation('return "x";'),
      '(function(){\nreturn "x";\n})()',
    );
    final seen = <String>[];
    LegadoWebViewClient.debugHandler =
        ({
          required source,
          url,
          html,
          method,
          body,
          js,
          sourceRegex,
          title,
          headers = const {},
          initialCookie = '',
          interactive = false,
        }) async {
          seen.add(initialCookie);
          return LegadoWebViewResult(
            url: url == '$_base/redirect' ? 'https://other.example.test' : url!,
            html: 'body',
            cookieHeader: url == '$_base/prefs' ? 'lang=zh' : 'lang=en',
          );
        };
    await LegadoWebViewClient.fetch(source: _source, url: '$_base/prefs');
    for (final url in [
      '$_base:8443/prefs',
      '$_base/redirect',
      '$_base/nojar',
    ]) {
      final result = await LegadoWebViewClient.fetch(
        source: _source.copyWith(enabledCookieJar: !url.endsWith('/nojar')),
        url: url,
      );
      expect(result.cookieHeader, isEmpty);
      expect(result.html, 'body');
    }
    expect(seen, ['', '', 'lang=zh', '']);
    expect(await store.getCookieHeader(_source.sourceKey), 'lang=zh');
  });
}
