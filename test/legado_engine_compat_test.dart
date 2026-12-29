import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

const _base = 'https://rules.example.test';
const _source = LegadoBookSource(
  bookSourceUrl: _base,
  bookSourceName: '引擎测试',
  searchUrl: '/search?q={{key}}',
  ruleSearch: LegadoSearchRule(
    bookList: r'$.rows',
    name: r'$.name',
    bookUrl: r'$.url',
    author: r'$.author',
  ),
  ruleBookInfo: LegadoBookInfoRule(name: r'$.name', author: r'$.author'),
  ruleToc: LegadoTocRule(
    chapterList: r'+$.rows',
    chapterName: r'$.name',
    chapterUrl: r'$.url',
    nextTocUrl: r'$.next',
  ),
  ruleContent: LegadoContentRule(content: r'$.text', nextContentUrl: r'$.next'),
);

const _book = LegadoBookItem(
  sourceUrl: _base,
  sourceName: '引擎测试',
  bookUrl: '$_base/book',
  name: 'Search',
  author: 'Writer',
  tocUrl: '$_base/toc',
);
const _chapter = LegadoChapterItem(
  index: 0,
  title: 'A',
  url: '$_base/ch',
  nextChapterUrl: '$_base/next',
);

LegadoBookService _service(MockClientHandler handler) {
  final client = MockClient(handler);
  addTearDown(client.close);
  final service = LegadoBookService(
    client: client,
    tocCacheDirectoryProvider: () async => null,
  );
  addTearDown(service.close);
  return service;
}

http.Response _json(Object value, {Map<String, String> headers = const {}}) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(value)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8', ...headers},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
  });
  tearDown(() {
    LegadoSourceStore.instance.resetForTest();
    LegadoWebViewClient.debugHandler = null;
  });

  test('发现频道允许末尾逗号，保留网址和标题内的标点，跳过空分组', () async {
    final service = _service((_) async => fail('解析频道不应发送请求'));
    Future<List<LegadoExploreChannel>> parse(String raw) =>
        service.parseExploreChannels(
          LegadoBookSource(
            bookSourceName: '频道',
            bookSourceUrl: _base,
            exploreUrl: raw,
          ),
        );
    final channels = await parse(r'''[
      {"title":"全部","url":"/books?page={{page}}","style":{"grow":1,}},
      {"title":"分组","url":""},
      {"title":"甲,]\"乙","url":"/q?a=,}&b=,]"},
    ]''');
    expect(channels.map((c) => c.title), ['全部', '甲,]"乙']);
    expect(channels.map((c) => c.url), [
      '/books?page={{page}}',
      '/q?a=,}&b=,]',
    ]);
    expect((await parse("@JS:'推荐::/hot'")).single.url, '/hot');
    await expectLater(parse('[{"title":bad}]'), throwsFormatException);
  });

  test('请求头支持 JSON、@js、<js>，URL 选项按名称覆盖且不区分大小写', () async {
    final calls = <String>[];
    final service = _service((request) async {
      calls.add(request.headers['X-Source']!);
      expect(request.headers['X-Page'], '3');
      expect(request.headers['user-agent'], 'SourceBrowser');
      expect(
        request.headers.keys.where((k) => k.toLowerCase() == 'x-page'),
        hasLength(1),
      );
      return _json({'rows': []});
    });
    for (final header in [
      '{"X-Source":"static","X-Page":"old","user-agent":"SourceBrowser"}',
      '@js:JSON.stringify({"X-Source":key,"X-Page":"old","User-Agent":"SourceBrowser"})',
      '<js>({"X-Source":"page"+page,"user-agent":"SourceBrowser"})</js>',
    ]) {
      await service.search(
        _source.copyWith(
          header: header,
          searchUrl: '/find,{"headers":{"x-page":"{{page}}"}}',
        ),
        'dynamic',
        page: 3,
      );
    }
    expect(calls, ['static', 'dynamic', 'page3']);
  });

  test('URL js 获取解析后的地址，bodyJs 转换结果，loginCheckJs 读取标准响应并参与解析', () async {
    var calls = 0;
    final service = _service((request) async {
      expect(request.url.toString(), '$_base/final?q=key&page=2');
      if (++calls == 1) return http.Response('busy', 503);
      return _json(
        {
          'data': {
            'rows': [
              {'name': 'Book', 'url': '/1'},
            ],
          },
        },
        headers: {'x-label': 'ok'},
      );
    });
    final options = jsonEncode({
      'js': 'result.replace("lookup","final") + "&page=" + page',
      'bodyJs': 'JSON.parse(result).data',
      'retry': 1,
    });
    final source = _source.copyWith(
      searchUrl: '/lookup?q={{key}},$options',
      loginCheckJs: '''
if (!result.isSuccessful() || result.code() !== 200 || result.body().indexOf("Book") < 0) throw new Error("bad");
java.put("label",result.header("X-Label"));
result;
''',
      ruleSearch: const LegadoSearchRule(
        bookList: r'$.rows',
        name: r'$.name',
        bookUrl: r'$.url',
        author: '@get:{label}',
      ),
    );
    final item = (await service.search(source, 'key', page: 2)).single;
    expect(item.author, 'ok');
    expect(item.bookUrl, '$_base/1');
    expect(calls, 2);
  });

  test('登录检查能返回同源响应，失败状态仍按当前步骤报告', () async {
    final paths = <String>[];
    final service = _service((request) async {
      paths.add(request.url.path);
      if (request.url.path == '/blocked') return http.Response('denied', 403);
      if (request.url.path == '/ok') {
        return _json({
          'rows': [
            {'name': 'After', 'url': '/book'},
          ],
        });
      }
      return http.Response('original', 200);
    });
    final source = _source.copyWith(
      loginCheckJs:
          'result.body() === "original" ? java.connect("/ok") : result',
    );
    expect((await service.explore(source, '/discover')).single.name, 'After');
    await expectLater(
      service.search(
        source.copyWith(loginCheckJs: 'java.connect("/blocked")'),
        'q',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('搜索失败（HTTP 403）'),
        ),
      ),
    );
    expect(paths, ['/discover', '/ok', '/search', '/blocked']);
  });

  test('重试有上限，拒绝访问、限流、POST 和 URL 跨站改写不会触发重复访问', () async {
    final counts = <String, int>{};
    final service = _service((request) async {
      final path = request.url.path;
      counts.update(path, (count) => count + 1, ifAbsent: () => 1);
      if (path == '/exception') throw http.ClientException('offline');
      return http.Response('', int.parse(path.substring(1)));
    });
    Future<void> check(String template, Matcher failure) async {
      await expectLater(
        service.search(_source.copyWith(searchUrl: template), 'q'),
        throwsA(failure),
      );
    }

    for (final code in [403, 429, 503]) {
      await check('/$code,{"retry":100}', isA<StateError>());
    }
    await check('/exception,{"retry":"1"}', isA<http.ClientException>());
    await check('/500,{"method":"POST","retry":2}', isA<StateError>());
    await check(
      '/200,{"js":"\'https://other.example.test/\'"}',
      isA<StateError>(),
    );
    expect(counts, {
      '/403': 1,
      '/429': 1,
      '/503': 4,
      '/exception': 2,
      '/500': 1,
    });
  });

  test('正则列表按 && 缩小范围，捕获组可拼接 URL、回退、替换并作为 JS 数组', () async {
    final service = _service(
      (_) async =>
          http.Response('B9:Other;<books>B1:One;B2:Two;</books>B8:More;', 200),
    );
    final source = _source.copyWith(
      ruleSearch: const LegadoSearchRule(
        bookList: r':<books>.*?</books>&&B(\d+):([^;]+);',
        name: r'$9||$2',
        author: r'$2##^(.)(.*)##$2$1',
        bookUrl: r'/entry/$1',
        kind: '@js:result[1] + "-" + result[2]',
      ),
    );
    final items = await service.search(source, 'test');
    expect(items.map((item) => item.name), ['One', 'Two']);
    expect(items.map((item) => item.author), ['neO', 'woT']);
    expect(items.map((item) => item.bookUrl), [
      '$_base/entry/1',
      '$_base/entry/2',
    ]);
    expect(items.map((item) => item.kind), ['1-One', '2-Two']);
  });

  test('支持混合组合规则、引号内分隔符以及不区分大小写的规则前缀', () async {
    final rules = _service((_) async => throw StateError('unused')).ruleEngine;
    final ctx = LegadoJsContext(source: _source, baseUrl: _base);
    const html = '<p data-key="a||b">P</p><i>I</i><b>B</b><i>J</i>';
    expect(
      await rules.evalStringList(
        '.missing@text||@CSS:p[data-key="a||b"]@text&&i@text%%b@text',
        content: html,
        ctx: ctx,
      ),
      ['P', 'I', 'B', 'J'],
    );
    expect(
      await rules.evalString(
        r'@json:$.name',
        content: '{"name":"Book"}',
        ctx: ctx,
      ),
      'Book',
    );
  });

  test('同一书源和地址的搜索结果保留首个标题并补全作者，跨源独立', () async {
    final service = _service(
      (_) async => _json({
        'rows': [
          {'name': 'First', 'url': '/book'},
          {'name': 'Later', 'author': 'Writer', 'url': '/book'},
        ],
      }),
    );
    final item = (await service.search(_source, 'book')).single;
    expect(item.name, 'First');
    expect(item.author, 'Writer');
    const other = LegadoBookItem(
      sourceUrl: 'other',
      sourceName: 'Other',
      bookUrl: '$_base/book',
      name: 'First',
    );
    expect(mergeLegadoSearchBooks([item, other]), hasLength(2));
  });

  test('详情遵循 canReName，保留已有书名和作者，同时仍可填空', () async {
    final service = _service(
      (_) async => _json({'name': 'Detail', 'author': 'Author'}),
    );
    final rename = _source.copyWith(
      ruleBookInfo: const LegadoBookInfoRule(
        name: r'$.name',
        author: r'$.author',
        canReName: '1',
      ),
    );
    final preserved = await service.bookInfo(_source, _book);
    expect([preserved.name, preserved.author], ['Search', 'Writer']);
    final changed = await service.bookInfo(rename, _book);
    expect([changed.name, changed.author], ['Detail', 'Author']);
    expect(
      (await service.bookInfoWithOptions(rename, _book, canReName: false)).name,
      'Search',
    );
    const empty = LegadoBookItem(
      sourceUrl: _base,
      sourceName: 'Test',
      bookUrl: '$_base/book',
      name: '',
    );
    expect((await service.bookInfo(_source, empty)).author, 'Author');
  });

  test('目录页和正文页使用完整列表，忽略子页多余导航，分页上下文中的页码连续', () async {
    final paths = <String>[];
    final service = _service((request) async {
      final path = request.url.path;
      paths.add(path);
      final index = request.headers['x-index']!;
      final root = path.startsWith('/toc') ? '/toc' : '/ch';
      return _json({
        'rows': [
          {'name': 'Chapter $index', 'url': '/read/$index'},
        ],
        'text': 'Line $index',
        'next': path == root ? ['$root/2', '$root/3'] : ['/unrelated'],
      });
    });
    final source = _source.copyWith(
      header: '@js:JSON.stringify({"x-index":String(page)})',
    );
    final toc = await service.probeToc(source, _book);
    expect(toc.map((row) => row.title), [
      'Chapter 1',
      'Chapter 2',
      'Chapter 3',
    ]);
    expect(await service.cachedToc(source, _book), isNull);
    final content = await service.content(source, _book, _chapter);
    expect(content.paragraphs, ['Line 1', 'Line 2', 'Line 3']);
    expect(paths, ['/toc', '/toc/2', '/toc/3', '/ch', '/ch/2', '/ch/3']);
  });

  test('相对分页地址保留 POST 选项，正文合并后只执行一次全文正则和 JS', () async {
    final service = _service((request) async {
      if (request.url.path == '/ch') {
        return _json({
          'text': 'Start 1',
          'name': 'First',
          'next': 'part,{"method":"POST","body":{"page":"{{page}}"}}',
        });
      }
      expect(request.url.path, '/part');
      expect(request.method, 'POST');
      expect(jsonDecode(request.body), {'page': '2'});
      return _json({'text': 'End 2', 'name': 'Second', 'next': '/next'});
    });
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: r'$.text',
        title: r'$.name',
        nextContentUrl: r'$.next',
        replaceRegex:
            r'##(Start) (\d)\s+(End) (\d)##$1$2-$3$4<js>result + "-" + title</js>',
      ),
    );
    final result = await service.content(source, _book, _chapter);
    expect(result.paragraphs, ['Start1-End2-A']);
    expect(result.title, 'First');
  });

  test('多行替换和标题模板在正文规则中保持兼容', () async {
    final service = _service((_) async => _json({'text': 'A discard Body'}));
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: r'$.text',
        replaceRegex: '##{{title}}##\n##discard##',
      ),
    );
    expect((await service.content(source, _book, _chapter)).paragraphs, [
      'Body',
    ]);
    final multiline = _service(
      (_) async => _json({'text': 'Before\nRemove this line\nAfter'}),
    );
    final replaceLine = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: r'$.text',
        replaceRegex: r'##^Remove.*$##X&&Y',
      ),
    );
    expect((await multiline.content(replaceLine, _book, _chapter)).paragraphs, [
      'Before',
      'X&&Y',
      'After',
    ]);
  });

  test('URL 和正文 WebView 选项合并，匹配的资源地址作为响应正文', () async {
    final service = _service((_) async => throw StateError('unexpected HTTP'));
    const resource = '$_base/resource/42';
    final calls = <String?>[];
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
          calls.add(js);
          expect(sourceRegex, r'resource/\d+');
          return LegadoWebViewResult(
            url: url!,
            html: 'html',
            jsResult: 'script',
            overrideUrl: resource,
          );
        };
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: '@js:result',
        webJs: 'default()',
        sourceRegex: r'resource/\d+',
      ),
    );
    for (final options in [
      '{"webView":true}',
      '{"webView":"true","webJs":"override()"}',
    ]) {
      final chapter = LegadoChapterItem(
        index: 0,
        title: 'T',
        url: '$_base/ch,$options',
      );
      final content = await service.content(source, _book, chapter);
      expect(content.rawText, resource);
    }
    expect(calls, ['default()', 'override()']);
    final spec = LegadoHttpClient.buildRequestSpec(
      '/view,{"webView":1,"webViewDelayTime":"1234"}',
      baseUrl: _base,
    );
    expect(spec.useWebView, isTrue);
    expect(spec.webViewDelayTime, 1234);
  });

  test('目录初始化先于动态请求头，全部分页排序后再按共享序号格式化', () async {
    final requests = <String>[];
    final service = _service((request) async {
      requests.add(request.headers['x-ready']!);
      final first = request.url.path == '/toc';
      return _json({
        'rows': [
          {'name': first ? 'B' : 'A', 'url': first ? '/two' : '/one'},
        ],
        if (first) 'next': '/toc2',
      });
    });
    final source = _source.copyWith(
      header: '@js:JSON.stringify({"X-Ready":java.get("ready")})',
      ruleToc: const LegadoTocRule(
        preUpdateJs: 'java.put("ready",String(page))',
        chapterList: r'-$.rows',
        chapterName: r'$.name',
        chapterUrl: r'$.url',
        nextTocUrl: r'$.next',
        formatJs: '(++gInt) + "/" + index + "/" + chapter.index + "/" + title',
      ),
    );
    final chapters = await service.toc(source, _book);
    expect(chapters.map((c) => c.title), ['1/1/0/A', '2/2/1/B']);
    expect(requests, ['1', '1']);
    expect((await service.cachedToc(source, _book))!.first.title, '1/1/0/A');
  });

  test('单行标题脚本出错时保留原题，后续行继续使用共享计数器', () async {
    final service = _service(
      (_) async => _json({
        'rows': [
          {'name': 'A', 'url': '/a'},
          {'name': '序章', 'url': '/intro'},
          {'name': 'B', 'url': '/b'},
        ],
      }),
    );
    final source = _source.copyWith(
      ruleToc: const LegadoTocRule(
        chapterList: r'$.rows',
        chapterName: r'$.name',
        chapterUrl: r'$.url',
        formatJs: 'if (index === 2) throw new Error("skip"); (++gInt) + title',
      ),
    );
    final chapters = await service.toc(source, _book);
    expect(chapters.map((item) => item.title), ['1A', '序章', '2B']);
    expect((await service.cachedToc(source, _book))![1].title, '序章');
  });

  test('保留旧 preUpdateJs 对已读取目录的逐页转换', () async {
    final service = _service(
      (request) async => _json({
        'data': {
          'rows': [
            {'name': 'Row', 'url': '/chapter'},
          ],
        },
      }),
    );
    final source = _source.copyWith(
      ruleToc: const LegadoTocRule(
        preUpdateJs: '@js:JSON.parse(result).data',
        chapterList: r'$.rows',
        chapterName: r'$.name',
        chapterUrl: r'$.url',
      ),
    );
    expect((await service.probeToc(source, _book)).single.title, 'Row');
  });

  test('JSON 列表允许省略根前缀，支持数组通配和单花括号拼接详情、章节链接', () async {
    final paths = <String>[];
    final service = _service((request) async {
      paths.add(request.url.path);
      switch (request.url.path) {
        case '/find':
          return _json({
            'data': {
              'list': [
                {'id': 12, 'title': 'Book'},
              ],
            },
          });
        case '/directory':
          expect(request.method, 'POST');
          expect(request.body, 'bookId=12');
          return _json({
            'result': {
              'volumes': [
                {
                  'chapters': [
                    {'bookId': 12, 'id': 31, 'name': 'A'},
                  ],
                },
                {
                  'chapters': [
                    {'bookId': 12, 'id': 32, 'name': 'B'},
                  ],
                },
              ],
            },
          });
        case '/read/12/31':
          return _json({
            'chapter': {'text': '首章内容'},
          });
        default:
          fail('请求了非预期地址');
      }
    });
    const source = LegadoBookSource(
      bookSourceUrl: _base,
      bookSourceName: '目录接口',
      searchUrl: '/find?q={{key}}',
      ruleSearch: LegadoSearchRule(
        bookList: 'data.list',
        name: 'title',
        bookUrl: r'/directory,{"method":"POST","body":"bookId={$.id}"}',
      ),
      ruleToc: LegadoTocRule(
        chapterList: 'result.volumes[*].chapters[*]',
        chapterName: 'name',
        chapterUrl: r'/read/{$.bookId}/{$.id}',
      ),
      ruleContent: LegadoContentRule(content: 'chapter.text'),
    );
    final book = (await service.search(source, 'book')).single;
    final toc = await service.probeToc(source, book);
    expect(toc.map((c) => c.url), ['$_base/read/12/31', '$_base/read/12/32']);
    expect((await service.content(source, book, toc.first)).rawText, '首章内容');
    expect(paths, ['/find', '/directory', '/read/12/31']);
    final ctx = LegadoJsContext(source: source, baseUrl: _base);
    final elements = await service.ruleEngine.evalElements(
      'chapterList',
      content: '{"chapterList":[{"id":7}]}',
      ctx: ctx,
    );
    expect(elements, ['{"id":7}']);
    expect(
      await service.ruleEngine.evalString(
        r'{$.id}',
        content: elements.single,
        ctx: ctx,
      ),
      '7',
    );
  });

  test('JSON 裸页码保留数值类型，字符串页码和搜索词分别编码', () async {
    final service = _service((request) async {
      expect(request.method, 'POST');
      expect(request.url.toString(), '$_base/find');
      expect(jsonDecode(request.body), {'q': 'a"b', 'p': 2, 's': '2'});
      return _json({'rows': []});
    });
    final source = _source.copyWith(
      searchUrl:
          '/find,{"method":"POST","body":{"q":"{{key}}","p":{{page}},"s":"{{page}}"}}',
    );
    expect(await service.search(source, 'a"b', page: 2), isEmpty);
    final relative = LegadoHttpClient.resolveUrl(
      '$_base/book/1',
      'more,{"method":"POST","body":{"p":{{page}}}}',
    );
    final spec = LegadoHttpClient.buildRequestSpec(
      relative,
      baseUrl: _base,
      page: 3,
    );
    expect(spec.url, '$_base/book/more');
    expect(spec.method, 'POST');
    expect(jsonDecode(spec.body!), {'p': 3});
  });

  test('未跳转的 POST 直达详情独立持久化，复用同页目录并按当前规则重放', () async {
    final calls = <(String, int, String)>[];
    Future<http.Response> lookup(http.Request request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/lookup');
      final body = jsonDecode(utf8.decode(request.bodyBytes)) as Map;
      final key = body['q'] as String;
      calls.add((key, body['p'] as int, request.headers['x-mode']!));
      return _json({
        'name': '书-$key',
        if (key == '乙') 'toc': '/lookup',
        'next': '/lookup',
        'rows': [
          {'name': '第一章-$key', 'url': 'read'},
        ],
      });
    }

    final service = _service(lookup);
    const source = LegadoBookSource(
      bookSourceName: '直达',
      bookSourceUrl: _base,
      header: '{"X-Mode":"initial-secret"}',
      searchUrl:
          '/lookup,{"method":"POST","headers":{"X-Local":"local-secret"},'
          '"body":{"q":"{{key}}","p":{{page}},"extra":"form-secret"}}',
      ruleBookInfo: LegadoBookInfoRule(name: r'$.name', tocUrl: r'$.toc'),
      ruleToc: LegadoTocRule(
        chapterList: r'$.rows',
        chapterName: r'$.name',
        chapterUrl: r'$.url',
        nextTocUrl: r'$.next',
      ),
    );
    const firstKey = '甲 +&"';
    final a = (await service.search(source, firstKey, page: 2)).single;
    final b = (await service.search(source, '乙', page: 2)).single;
    expect(a.scopedBookId, isNot(b.scopedBookId));
    for (final result in [a, b]) {
      final info = await service.bookInfo(source, result);
      final toc = await service.toc(source, info);
      expect(toc.single.url, '$_base/read');
      expect(toc.single.title, '第一章-${info.name.substring(2)}');
      expect(await LegadoReaderBridge.rememberBook(source, info), isTrue);
    }
    expect(calls, [
      (firstKey, 2, 'initial-secret'),
      ('乙', 2, 'initial-secret'),
    ]);
    final saved = await LegadoReaderBridge.savedBooksForBackup();
    expect(saved, hasLength(2));
    expect(jsonEncode(saved), isNot(contains('secret')));
    final restored = await LegadoReaderBridge.loadRememberedBook(
      a.scopedBookId,
    );
    expect(restored!.name, '书-$firstKey');
    final cold = _service(lookup);
    final changed = source.copyWith(header: '{"X-Mode":"fresh"}');
    final info = await cold.bookInfo(changed, restored);
    expect(info.scopedBookId, a.scopedBookId);
    expect((await cold.toc(changed, info)).single.title, '第一章-$firstKey');
    expect(calls, hasLength(3));
    expect(calls.last, (firstKey, 2, 'fresh'));
    final other = await LegadoReaderBridge.loadRememberedBook(b.scopedBookId);
    expect((await cold.probeToc(changed, other!)).single.title, '第一章-乙');
    expect(calls.last, ('乙', 2, 'fresh'));
    final refresh = await cold.bookInfo(changed, info);
    await cold.toc(changed, refresh);
    await cold.refreshToc(changed, refresh);
    expect(calls, hasLength(6));
    expect(calls.last, (firstKey, 2, 'fresh'));
  });

  test('URL 串联脚本支持 @result，多分支页码，保留 JSON 请求体中的引号', () async {
    final service = _service((request) async {
      expect(request.url.path, '/folder/last');
      expect(jsonDecode(request.body), {'q': 'a"b'});
      return _json({'rows': []});
    });
    final source = _source.copyWith(
      searchUrl:
          '/FOLDER<js>result.toLowerCase()</js>@result/<first,middle,last>,{"method":"POST","body":{"q":"{{key}}"}}',
    );
    expect(await service.search(source, 'a"b', page: 4), isEmpty);
  });
}
