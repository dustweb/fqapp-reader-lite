import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_source_store.dart';

const _base = 'https://books.example.test';
const _source = LegadoBookSource(
  bookSourceUrl: _base,
  bookSourceName: '示例',
  bookSourceGroup: '小说',
  searchUrl: '/search',
);
const _book = LegadoBookItem(
  sourceUrl: _base,
  sourceName: '示例',
  bookUrl: '$_base/book',
  name: '书名',
);

LegadoBookService _service(MockClientHandler handler) {
  final service = LegadoBookService(
    client: MockClient(handler),
    tocCacheDirectoryProvider: () async => null,
  );
  addTearDown(service.close);
  return service;
}

http.Response _json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

class _LoopbackHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });
  tearDown(store.resetForTest);

  test('脚本主动移除 Cookie 后可立即写入新偏好，同一脚本仍能更新书源变量', () async {
    final service = _service((_) async => fail('unexpected request'));
    final ctx = LegadoJsContext(source: _source, baseUrl: _base);
    final key = _source.sourceKey;
    await store.mergeCookiesFromHeader(key, 'lang=zh; mode=old');
    final state = await service.jsEngine.eval(r'''
      cookie.removeCookie(baseUrl);
      cookie.setCookie(baseUrl, "mode=dark");
      source.setVariable("novel");
      source.putLoginHeader('{"X-Mode":"dark"}');
      [cookie.getCookie(baseUrl), source.getVariable(), source.getLoginHeader()].join("|")
    ''', ctx);
    expect(state, 'mode=dark|novel|{"X-Mode":"dark"}');
    expect(store.getCookieHeaderSync(key), 'mode=dark');
  });

  test('请求挂起时用户清除书源状态，旧脚本恢复后不能移除或覆盖新状态', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final service = _service((_) async {
      started.complete();
      await release.future;
      return _json({'status': 'ok'});
    });
    final key = _source.sourceKey;
    final pending = service.jsEngine.eval(r'''
      java.ajax("/wait");
      cookie.removeCookie(baseUrl);
      cookie.setCookie(baseUrl, "mode=late");
      source.setVariable("late");
      source.putLoginHeader('{"X-Mode":"late"}');
      "finished"
    ''', LegadoJsContext(source: _source, baseUrl: _base));
    await started.future.timeout(const Duration(seconds: 5));
    try {
      await store.clearSourceSession(key);
      await store.mergeCookiesFromHeader(key, 'mode=fresh');
      await store.setSourceVariable(key, 'fresh');
      await store.putLoginHeader(key, '{"X-Mode":"fresh"}');
    } finally {
      release.complete();
    }
    expect(await pending, 'finished');
    expect(store.getCookieHeaderSync(key), 'mode=fresh');
    expect(store.getSourceVariableSync(key), 'fresh');
    expect(store.getLoginHeaderSync(key), '{"X-Mode":"fresh"}');
    store.resetForTest();
    expect(await store.getCookieHeader(key), 'mode=fresh');
    expect(await store.getSourceVariable(key), 'fresh');
    expect(await store.getLoginHeader(key), '{"X-Mode":"fresh"}');
  });

  test('嵌套规则读取章节、书籍和保留变量，变量中的分隔符保持原样', () async {
    final service = _service((_) async => fail('unexpected request'));
    final ctx = LegadoJsContext(
      source: _source,
      baseUrl: _base,
      variables: {'id': 'a&&b##c', 'title': '旧标题', 'category': ''},
      bookVariables: {'category': '长篇', 'id': '全书'},
      book: {'name': '作品'},
      chapter: {'title': '本章'},
    );
    final text = await service.ruleEngine.evalString(
      r'''@js:[
        java.getString("@get:{title}"),
        java.getString("@get:{bookName}"),
        java.getStringList("@get:{category}&&@get:{id}").join("/"),
        java.getString("类别-@GET:{category}"),
        java.getString("@get:{bookName}##作品##@get:{id}")
      ].join("|")''',
      content: '{}',
      ctx: ctx,
    );
    expect(text, '本章|作品|长篇/a&&b##c|类别-长篇|a&&b##c');
    expect(
      await service.ruleEngine.evalString(
        r'/@get:{category}/{{@get:{title}}}',
        content: '{}',
        ctx: ctx,
      ),
      '/长篇/本章',
    );
  });

  test('setContent 支持对象、链式查询和后继脚本，单次显式查询不覆盖活动页', () async {
    final service = _service((_) async => fail('unexpected request'));
    final ctx = LegadoJsContext(source: _source, baseUrl: _base);
    final first = await service.jsEngine.eval(r'''
      var name = java.setContent({name:"A", paths:["x", "x", "y"]}, baseUrl+"/dir/")
                     .getString("name");
      [name, java.getString("name", {name:"B"}),
       java.getStringList("paths", true).join("|")].join(":")
    ''', ctx);
    expect(first, 'A:B:$_base/dir/x|$_base/dir/y');
    expect(ctx.baseUrl, '$_base/dir/');
    expect(await service.jsEngine.eval('java.getString("name")', ctx), 'A');
  });

  test('动态发现识别来源信息与 -+ 列表，搜索、发现和详情按分类列表拼接', () async {
    final source = _source.copyWith(
      exploreUrl: '''@js:[{
        title:source.bookSourceName+source.getBookSourceGroup()+source.bookSourceType,
        url:source.bookSourceUrl+"/hot"
      }]''',
      ruleExplore: const LegadoExploreRule(bookList: r'-+$.rows'),
      ruleSearch: const LegadoSearchRule(
        bookList: r'+$.rows',
        name: r'@put:{"id":"$.id"}$.name',
        kind: 'tags',
        bookUrl: '/book/@get:{id}',
      ),
      ruleBookInfo: const LegadoBookInfoRule(kind: r'$.tags'),
    );
    final service = _service((request) async {
      if (request.url.path == '/book/1') {
        return _json({
          'tags': ['冒险', '悬疑'],
        });
      }
      return _json({
        'rows': [
          {
            'id': 1,
            'name': 'A',
            'tags': ['冒险', '幻想'],
          },
          {
            'id': 2,
            'name': 'B',
            'tags': ['连载'],
          },
        ],
      });
    });
    final channel = (await service.parseExploreChannels(source)).single;
    expect(channel.title, '示例小说0');
    expect(channel.url, '$_base/hot');
    final books = await service.explore(source, channel.url);
    expect(books.map((book) => book.name), ['B', 'A']);
    expect(books.map((book) => book.kind), ['连载', '冒险,幻想']);
    final found = await service.search(source, 'A');
    expect(found.first.bookUrl, '$_base/book/1');
    expect(found.first.kind, '冒险,幻想');
    expect((await service.bookInfo(source, found.first)).kind, '冒险,悬疑');
  });

  test('列表项省略详情链接时沿用当前页地址', () async {
    final service = _service(
      (_) async => _json({
        'rows': [
          {'name': '直达'},
        ],
      }),
    );
    final source = _source.copyWith(
      ruleSearch: const LegadoSearchRule(bookList: 'rows', name: 'name'),
    );
    final book = (await service.search(source, '直达')).single;
    expect(book.bookUrl, '$_base/search');
  });

  test('真实 HTTP 目录与正文分页跳过重定向别名，末章回绕链接和首屏副正文只处理一次', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final paths = <String>[];
    server.listen((request) async {
      final path = request.uri.path;
      paths.add(path);
      if (path == '/alias') {
        await request.response.redirect(Uri.parse('$base/toc2'));
        return;
      }
      final data = switch (path) {
        '/toc' => {
          'rows': [
            {'name': '首章', 'url': '/first'},
          ],
          'next': ['/alias', '/toc2', '/toc3'],
        },
        '/toc2' => {
          'rows': [
            {'name': '中章', 'url': '/middle'},
          ],
        },
        '/toc3' => {
          'rows': [
            {'name': '末章', 'url': '/last'},
          ],
        },
        '/last' => {'body': '甲', 'note': '初稿', 'heading': '收尾'},
        '/last2' => {'body': '乙', 'note': '后页', 'heading': '忽略'},
        _ => {'body': '意外请求'},
      };
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(data));
      await request.response.close();
    });
    final service = HttpOverrides.runWithHttpOverrides(
      () => LegadoBookService(tocCacheDirectoryProvider: () async => null),
      _LoopbackHttp(),
    );
    addTearDown(service.close);
    final contentRule = LegadoContentRule.fromJson({
      'content': r'''@js:java.put("lastPage",page);
        java.setContent({body:JSON.parse(src).body}).getString("body")''',
      'nextContentUrl':
          '@js:page===1 ? [null,"/last2","/last2"] : [nextChapterUrl]',
      'subContent': r'$.note',
      'title': r'$.heading',
      'replaceRegex': r'''@js:result.replace("初稿", JSON.parse(src).heading)
        + "-" + java.getString("note") + "-" + java.getString("@get:{lastPage}")
        + "-" + nextChapterUrl.split("/").pop()''',
    });
    expect(contentRule.toJson()['subContent'], r'$.note');
    final source = _source.copyWith(
      bookSourceUrl: base,
      ruleToc: const LegadoTocRule(
        chapterList: 'rows',
        chapterName: '@js:java.getString("name")+page',
        chapterUrl: 'url',
        nextTocUrl: 'next',
      ),
      ruleContent: contentRule,
    );
    final book = LegadoBookItem(
      sourceUrl: base,
      sourceName: '示例',
      bookUrl: '$base/book',
      tocUrl: '$base/toc',
      name: '书名',
    );
    final toc = await service.probeToc(source, book);
    expect(toc.map((row) => row.title), ['首章1', '中章2', '末章3']);
    final chapter = await service.content(source, book, toc.last);
    expect(chapter.title, '收尾');
    expect(chapter.paragraphs, ['甲', '乙', '收尾-初稿-2-first']);
    expect(paths, ['/toc', '/alias', '/toc2', '/toc3', '/last', '/last2']);
  });

  test('文本副正文即使像网址也不发请求，其他类型不追加', () async {
    final calls = <String>[];
    final service = _service((request) async {
      calls.add(request.url.path);
      return _json({'body': '正文', 'note': '$_base/more'});
    });
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(content: 'body', subContent: 'note'),
    );
    const row = LegadoChapterItem(index: 0, title: '章节', url: '$_base/read');
    final text = await service.content(source, _book, row);
    final audio = await service.content(
      source.copyWith(bookSourceType: 1),
      _book,
      row,
    );
    expect(text.paragraphs, ['正文', '$_base/more']);
    expect(audio.paragraphs, ['正文']);
    expect(calls, ['/read', '/read']);
  });
}
