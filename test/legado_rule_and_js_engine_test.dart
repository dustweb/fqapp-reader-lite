import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
  });

  const dummySource = LegadoBookSource(
    bookSourceUrl: 'https://novel.example.test',
    bookSourceName: '测试规则源',
    jsLib: 'function wrapPrefix(s) { return "[LIB]" + s; }',
  );

  test('默认请求桌面版页面，保留书源和单次请求指定的浏览器标识', () {
    LegadoRequestSpec build(
      String url, [
      Map<String, String> headers = const {},
    ]) => LegadoHttpClient.buildRequestSpec(
      url,
      baseUrl: dummySource.bookSourceUrl,
      sourceHeaders: headers,
    );
    final ua = build('/search').headers['User-Agent']!;
    expect(ua, contains('Windows NT 10.0'));
    expect(ua, isNot(contains('Mobile')));
    const custom = {'User-Agent': 'Custom Mobile'};
    expect(build('/search', custom).headers['User-Agent'], 'Custom Mobile');
    final request = build('/search,{"headers":{"user-agent":"Page"}}', custom);
    expect(request.headers.values, contains('Page'));
    expect(request.headers.values, isNot(contains('Custom Mobile')));
  });

  test('搜索参数名和关键词保持原样，旧版占位符在 URL 和表单中仍可用', () {
    final request = LegadoHttpClient.buildRequestSpec(
      '/find?searchKey={{key}}&searchPage={{page}}&searchKeyType=all,'
      '{"method":"POST","body":"searchKey=searchKey&searchPage=searchPage"}',
      baseUrl: dummySource.bookSourceUrl,
      key: 'a&searchPage',
      page: 3,
    );
    expect(Uri.parse(request.url).queryParameters, {
      'searchKey': 'a&searchPage',
      'searchPage': '3',
      'searchKeyType': 'all',
    });
    expect(request.body, 'searchKey=a%26searchPage&searchPage=3');
  });

  test('带冒号的 contains 选择器按节点文本筛选，不中断同一行的搜索结果', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final rules = service.ruleEngine;
    final ctx = LegadoJsContext(
      source: dummySource,
      baseUrl: dummySource.bookSourceUrl,
    );
    const html =
        '<table><tr><td>作者</td><td>最終更新日: 5月</td>'
        '<td><a href="/a">Read More</a></td></tr></table>';
    expect(
      await rules.evalString(
        'tag.td:contains(最終更新日:)',
        content: html,
        ctx: ctx,
      ),
      '最終更新日: 5月',
    );
    expect(
      await rules.evalString(
        'td:contains(read more)@a@href',
        content: html,
        ctx: ctx,
      ),
      '/a',
    );
    expect(
      await rules.evalString('td:contains(缺失)@text', content: html, ctx: ctx),
      isEmpty,
    );
  });

  test('Jsoup 的属性正则按链接内容筛选目录，保留带引号的 CSS 匹配', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final ctx = LegadoJsContext(
      source: dummySource,
      baseUrl: dummySource.bookSourceUrl,
    );
    const html =
        '<a href="/read/1" class="item now">一</a><a href="/read/list">导航</a>'
        '<a href="https://example.test/read/23.html">二</a><a>无链接</a>';
    Future<List<String>> select(String rule) =>
        service.ruleEngine.evalStringList(rule, content: html, ctx: ctx);
    expect(await select(r'a[href~=/read/\d+]@text'), ['一', '二']);
    expect(await select(r'a[href~=/read/[0-9]+$]@text'), ['一']);
    expect(await select('a[class~="now"]@text'), ['一']);
  });

  test('text. 选择器匹配根节点自身文本，不将子元素文字归给外层链接', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final ctx = LegadoJsContext(
      source: dummySource,
      baseUrl: dummySource.bookSourceUrl,
    );
    final rules = service.ruleEngine;
    expect(
      await rules.evalString(
        'text.查看目录@href',
        content: '<a href="toc/1">查看目录</a>',
        ctx: ctx,
      ),
      'toc/1',
    );
    const html =
        '<a href="/wrong"><b>Next</b></a>'
        '<a href="/one">NeXt   Page<b>尾</b></a>'
        '<a href="/two">Next</a>';
    Future<List<String>> select(String rule) =>
        rules.evalStringList(rule, content: html, ctx: ctx);
    expect(await select('text.next@href'), ['/one', '/two']);
    expect(await select('text.next page@href'), ['/one']);
    expect(await select('text.NEXT.-1@href'), ['/two']);
    expect(await select('tag.a@text.next@href'), ['/one', '/two']);
  });

  test('详情链接只取首个有效匹配，分页列表和普通多行文本保留全部结果', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final rules = service.ruleEngine;
    const base = 'https://novel.example.test/search';
    final ctx = LegadoJsContext(source: dummySource, baseUrl: base);
    const html =
        '<li><a href="">cover</a><a href="/1">first</a>'
        '<a href="/1">again</a><a href="/2">other</a></li>';
    const first = 'https://novel.example.test/1';
    expect(
      await rules.evalString('a@href', content: html, ctx: ctx, isUrl: true),
      first,
    );
    expect(
      rules.evalStringSync('a@href', content: html, baseUrl: base, isUrl: true),
      first,
    );
    expect(
      await rules.evalStringList(
        'a@href',
        content: html,
        ctx: ctx,
        isUrl: true,
      ),
      containsAllInOrder([first, 'https://novel.example.test/2']),
    );
    expect(
      await rules.evalString('a@text', content: html, ctx: ctx),
      'cover\nfirst\nagain\nother',
    );
  });

  test('表格书单在二次解析行和单元格时保留标签、属性与作用范围', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final rules = service.ruleEngine;
    final ctx = LegadoJsContext(
      source: dummySource,
      baseUrl: dummySource.bookSourceUrl,
    );
    const html =
        '<table><tr><th>标题</th></tr>'
        '<tr><td class="odd"><a href="/a">甲</a></td><td class="odd">作者甲</td></tr>'
        '<tr><td class="odd"><a href="/b">乙</a></td><td class="odd">作者乙</td></tr></table>';
    final rows = await rules.evalElements(
      'tag.tbody@tag.tr!0',
      content: html,
      ctx: ctx,
    );
    expect(rows, hasLength(2));
    expect(
      await rules.evalString(
        'class.odd.0@tag.a@text',
        content: rows.first,
        ctx: ctx,
      ),
      '甲',
    );
    expect(
      await rules.evalString('class.odd.1@text', content: rows.last, ctx: ctx),
      '作者乙',
    );
    expect(
      await rules.evalString('//td[1]/a/@href', content: rows.last, ctx: ctx),
      '/b',
    );
    final cells = await rules.evalElements('td', content: rows.first, ctx: ctx);
    expect(
      await rules.evalString('class.odd@text', content: cells.last, ctx: ctx),
      '作者甲',
    );
  });

  test('XPath 单斜杠从当前行的直接子节点取值，完整文档仍支持绝对路径', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final rules = service.ruleEngine;
    final ctx = LegadoJsContext(
      source: dummySource,
      baseUrl: dummySource.bookSourceUrl,
    );
    const html =
        '<html><body><div class="novelslist2"><ul><li>表头</li>'
        '<li><span>类型</span><span><a href="/one">书名</a></span>'
        '<div><span>类型</span><span><a href="/wrong">其他</a></span></div></li>'
        '</ul></div></body></html>';
    final rows = await rules.evalElements(
      '//div[@class="novelslist2"]/ul/li[position() > 1]',
      content: html,
      ctx: ctx,
    );
    expect(rows, hasLength(1));
    expect(
      await rules.evalString(
        '/span[2]/a/text()',
        content: rows.single,
        ctx: ctx,
      ),
      '书名',
    );
    expect(
      await rules.evalString(
        '/span[2]/a/@href',
        content: rows.single,
        ctx: ctx,
      ),
      '/one',
    );
    expect(
      await rules.evalString(
        '/html/body/div/ul/li[1]/text()',
        content: html,
        ctx: ctx,
      ),
      '表头',
    );
    expect(
      await rules.evalString(
        '/body/div/ul/li[1]/text()',
        content: html,
        ctx: ctx,
      ),
      '表头',
    );
  });

  test('XPath 的 text() 按顺序提取直接文本节点，排除嵌套链接和脚本', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final ctx = LegadoJsContext(
      source: dummySource,
      baseUrl: dummySource.bookSourceUrl,
    );
    const html = '<div id="c">甲<br>乙<a>链接</a>丙<script>脚本</script><br>丁</div>';
    const rule = '//div[@id="c"]/text()';
    expect(
      await service.ruleEngine.evalStringList(rule, content: html, ctx: ctx),
      ['甲', '乙', '丙', '丁'],
    );
    expect(
      await service.ruleEngine.evalString(rule, content: html, ctx: ctx),
      '甲\n乙\n丙\n丁',
    );
  });

  test('XPath 的 html() 提取匹配节点内部标记并保留段落边界', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final ctx = LegadoJsContext(
      source: dummySource,
      baseUrl: dummySource.bookSourceUrl,
    );
    const html =
        '<div class="content"><p>甲</p><br>乙<b>丙</b></div><aside>无关</aside>';
    expect(
      await service.ruleEngine.evalString(
        "//div[@class='content']/html()",
        content: html,
        ctx: ctx,
      ),
      '<p>甲</p><br>乙<b>丙</b>',
    );
  });

  test(
    'RuleEngine supports CSS, Legado shorthand, XPath, JSONPath, Regex, combinators, and @put/@get',
    () async {
      final httpClient = LegadoHttpClient(
        client: MockClient((_) async => http.Response('', 200)),
      );
      final js = LegadoJsEngine(httpClient: httpClient);
      final engine = LegadoRuleEngine(jsEngine: js);
      final ctx = LegadoJsContext(
        source: dummySource,
        baseUrl: 'https://novel.example.test/list',
      );

      const html = '''
    <html><body>
      <div class="list">
        <div class="item" data-id="101"><a href="/book/101">广告-第一本书</a><span class="author">张三</span></div>
        <div class="item" data-id="102"><a href="/book/102">第二本书</a><span class="author">李四</span></div>
      </div>
    </body></html>
    ''';

      // Legado shorthand + index exclusion
      final items = await engine.evalElements(
        'class.list@class.item!0',
        content: html,
        ctx: ctx,
      );
      expect(items, hasLength(1));
      expect(
        await engine.evalString('tag.a@text', content: items.first, ctx: ctx),
        '第二本书',
      );

      // Regex stripping + URL resolution
      final firstItem = (await engine.evalElements(
        '.list .item',
        content: html,
        ctx: ctx,
      )).first;
      expect(
        await engine.evalString('a@text##广告-##', content: firstItem, ctx: ctx),
        '第一本书',
      );
      expect(
        await engine.evalString(
          'a@href',
          content: firstItem,
          ctx: ctx,
          isUrl: true,
        ),
        'https://novel.example.test/book/101',
      );

      // XPath
      expect(
        await engine.evalString(
          '//div[@class="item"][2]/span[@class="author"]/text()',
          content: html,
          ctx: ctx,
        ),
        '李四',
      );

      // Combinator `||` fallback + `@put` / `@get`
      final putVal = await engine.evalString(
        '@put:{savedAuthor:.author@text} .missing@text||a@text',
        content: firstItem,
        ctx: ctx,
      );
      expect(putVal, '广告-第一本书');
      expect(
        await engine.evalString('@get:{savedAuthor}', content: '', ctx: ctx),
        '张三',
      );

      // JSONPath + template braces
      const jsonDoc = '{"data":{"books":[{"id":77,"title":"修仙传"}]}}';
      final jsonItems = await engine.evalElements(
        r'$.data.books[*]',
        content: jsonDoc,
        ctx: ctx,
      );
      expect(jsonItems, hasLength(1));
      expect(
        await engine.evalString(
          r'https://novel.example.test/b/{{$.id}}.html',
          content: jsonItems.first,
          ctx: ctx,
          isUrl: true,
        ),
        'https://novel.example.test/b/77.html',
      );
    },
  );

  test(
    'LegadoJsEngine runs full ES6+ JS with java.ajax, crypto, cookie, source vars, and jsLib',
    () async {
      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/token') {
          return http.Response('{"token":"tok_999"}', 200);
        }
        return http.Response('not found', 404);
      });
      final httpClient = LegadoHttpClient(client: mockClient);
      final js = LegadoJsEngine(httpClient: httpClient);
      final engine = LegadoRuleEngine(jsEngine: js);
      final ctx = LegadoJsContext(
        source: dummySource,
        baseUrl: 'https://novel.example.test',
        key: '玄幻',
        page: 2,
      );

      // Sync-style java.ajax (automatically lifted to async) + jsLib + md5 + base64 + AES
      final out = await engine.evalString(
        '''
      @js:
      var raw = java.ajax("https://novel.example.test/api/token");
      var tok = JSON.parse(raw).token;
      var md = java.md5Encode(tok);
      var b64 = java.base64Decode(java.base64Encode("你好世界"));
      var aes = java.createSymmetricCrypto("AES/ECB/PKCS5Padding", "1234567890123456", "");
      var dec = aes.decryptStr(aes.encryptBase64("secret_chapter"));
      cookie.setCookie(baseUrl, "uid=42");
      source.setVariable("v1");
      wrapPrefix(tok + "|" + md.substring(0, 6) + "|" + b64 + "|" + dec + "|" + cookie.getCookie(baseUrl, "uid") + "|" + source.getVariable());
      ''',
        content: '',
        ctx: ctx,
      );

      expect(out, startsWith('[LIB]tok_999|'));
      expect(out, contains('|你好世界|secret_chapter|42|v1'));
    },
  );

  test(
    'LegadoHttpClient encodes/decodes GBK requests & responses accurately',
    () async {
      String? capturedBody;
      final mockClient = MockClient((req) async {
        capturedBody = req.body;
        final gbkHtml = gbk.encode(
          '<html><head><meta charset="gbk"></head><body><h1>凡人修仙传</h1></body></html>',
        );
        return http.Response.bytes(
          Uint8List.fromList(gbkHtml),
          200,
          headers: {'content-type': 'text/html; charset=gbk'},
        );
      });
      final client = LegadoHttpClient(client: mockClient);
      final spec = LegadoHttpClient.buildRequestSpec(
        '/search.php,{"method":"POST","body":"keyword={{key}}&page={{page}}","charset":"gbk"}',
        baseUrl: 'https://gbk.example.test',
        key: '凡人',
        page: 1,
      );
      expect(spec.url, 'https://gbk.example.test/search.php');
      expect(spec.method, 'POST');
      expect(spec.body, contains('keyword=%B7%B2%C8%CB'));

      final resp = await client.send(spec);
      expect(capturedBody, isNotNull);
      expect(resp.body, contains('凡人修仙传'));
    },
  );

  test(
    'LegadoBookService executes full chain with multi-page TOC, multi-page content, and validation',
    () async {
      http.Response utf8Resp(String body, [int status = 200]) =>
          http.Response.bytes(
            utf8.encode(body),
            status,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );

      final mockClient = MockClient((req) async {
        final path = req.url.path;
        if (path == '/search') {
          return utf8Resp(
            '{"books":[{"id":"b1","title":"大奉打更人","author":"卖报小郎君","url":"/book/b1"}]}',
          );
        }
        if (path == '/book/b1') {
          return utf8Resp(
            '<html><body><h1>大奉打更人</h1><p class="intro">这个世界，有儒；有道；有佛。</p><a class="toc" href="/toc/b1/1">目录</a></body></html>',
          );
        }
        if (path == '/toc/b1/1') {
          return utf8Resp(
            '<html><body><ul class="chs"><li><a href="/ch/1">第一章 牢狱之灾</a></li></ul><a class="next-toc" href="/toc/b1/2">下一页</a></body></html>',
          );
        }
        if (path == '/toc/b1/2') {
          return utf8Resp(
            '<html><body><ul class="chs"><li><a href="/ch/2">第二章 税银案</a></li></ul></body></html>',
          );
        }
        if (path == '/ch/1') {
          return utf8Resp(
            '<html><body><div id="content"><p>许七安幽幽醒来。</p><p>【广告请忽略】</p></div><a class="next-page" href="/ch/1_2">下一页</a></body></html>',
          );
        }
        if (path == '/ch/1_2') {
          return utf8Resp(
            '<html><body><div id="content"><p>牢房里一片昏暗。</p></div></body></html>',
          );
        }
        return utf8Resp('err', 500);
      });

      const fullSource = LegadoBookSource(
        bookSourceUrl: 'https://full.example.test',
        bookSourceName: '全链测试书源',
        searchUrl: 'https://full.example.test/search?q={{key}}',
        ruleSearch: LegadoSearchRule(
          bookList: r'$.books[*]',
          name: r'$.title',
          author: r'$.author',
          bookUrl: r'$.url',
        ),
        ruleBookInfo: LegadoBookInfoRule(
          name: 'h1@text',
          intro: '.intro@text',
          tocUrl: '.toc@href',
        ),
        ruleToc: LegadoTocRule(
          chapterList: '.chs li a',
          chapterName: 'text',
          chapterUrl: 'href',
          nextTocUrl: '.next-toc@href',
        ),
        ruleContent: LegadoContentRule(
          content: '#content@html',
          nextContentUrl: '.next-page@href',
          replaceRegex: '##【广告请忽略】##',
        ),
      );

      final svc = LegadoBookService(client: mockClient);
      final books = await svc.search(fullSource, '大奉');
      expect(books, hasLength(1));
      expect(books.first.name, '大奉打更人');

      final info = await svc.bookInfo(fullSource, books.first);
      expect(info.intro, contains('有儒'));
      expect(info.tocUrl, 'https://full.example.test/toc/b1/1');

      final chapters = await svc.toc(fullSource, info);
      expect(chapters.map((c) => c.title), ['第一章 牢狱之灾', '第二章 税银案']);

      final body = await svc.content(fullSource, info, chapters.first);
      expect(body.paragraphs, ['许七安幽幽醒来。', '牢房里一片昏暗。']);

      final checkOk = await svc.validateSource(
        fullSource,
        defaultKeyword: '大奉',
      );
      expect(checkOk.ok, isTrue);
      expect(checkOk.stage, '全链通过');

      const deadSource = LegadoBookSource(
        bookSourceUrl: 'https://dead.example.test',
        bookSourceName: '失效源',
        searchUrl: 'https://dead.example.test/404?q={{key}}',
        ruleSearch: LegadoSearchRule(
          bookList: '.x',
          name: 'a',
          bookUrl: 'a@href',
        ),
      );
      final checkDead = await svc.validateSource(deadSource);
      expect(checkDead.ok, isFalse);
    },
  );
}
