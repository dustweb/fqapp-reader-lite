import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

const _base = 'https://script.example.test';
const _source = LegadoBookSource(
  bookSourceName: '脚本测试',
  bookSourceUrl: _base,
  searchUrl: '/search?q={{key}}',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  late LegadoBookService service;
  late LegadoJsContext ctx;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
    ctx = LegadoJsContext(source: _source, baseUrl: _base);
    service = LegadoBookService();
  });

  tearDown(() {
    LegadoWebViewClient.debugHandler = null;
    service.close();
  });

  test('异步脚本返回整段执行结果，单行语句、分号和显式 return 不重复请求', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      await Future<void>.delayed(Duration.zero);
      return http.Response('value', 200);
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    Future<dynamic> eval(String js) => books.jsEngine.eval(js, ctx);
    expect(
      await eval(
        'java.put("key","a;b"); java.ajax(["/one","/unused"]).toUpperCase();',
      ),
      'VALUE',
    );
    expect(
      await eval(
        'const reply = java.connect("/two"); reply.code() + ":" + reply.body(); // ok',
      ),
      '200:value',
    );
    expect(
      await eval(
        'const text = java.ajax("/three"); return text + java.get("key");',
      ),
      'valuea;b',
    );
    expect(
      await eval(
        'const text = java.ajax("/four");\n'
        '[text, "return;"].map(x => x.toUpperCase()).join("|")',
      ),
      'VALUE|RETURN;',
    );
    expect(paths, ['/one', '/two', '/three', '/four']);
  });

  test('动态请求头中的单行 ajax 只执行一次并返回末尾 JSON', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      if (request.url.path == '/mode') {
        expect(request.headers['X-Mode'], isNull);
        return http.Response('wide', 200);
      }
      expect(request.headers['X-Mode'], 'wide');
      return http.Response('<a>One</a>', 200);
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    final source = _source.copyWith(
      header:
          '@js:const mode=java.ajax("/mode"); JSON.stringify({"X-Mode":mode});',
      ruleSearch: const LegadoSearchRule(bookList: 'a', name: 'text'),
    );
    expect((await books.search(source, 'book')).single.name, 'One');
    expect(paths, ['/mode', '/search']);
  });

  test('只改写真实宿主调用，字符串、注释和同步辅助函数保持原样', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      return http.Response('book', 200);
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    const script = '''
      function upper(value) { return value.toUpperCase(); }
      const sample = 'java.ajax("/literal")'; // java.connect("/unused")
      java.put("a,b", "saved");
      upper(java.ajax("/actual")) + "|" + sample + "|" + java.get("a,b");
    ''';
    expect(
      await books.jsEngine.eval(script, ctx),
      'BOOK|java.ajax("/literal")|saved',
    );
    expect(paths, ['/actual']);
  });

  test('嵌套请求先读取参数，正则中的括号不截断请求或改变辅助函数作用域', () async {
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add(request.url.path);
      return http.Response(
        request.url.path == '/path' ? '/book)' : 'done',
        200,
      );
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    const script = r'''
      function fetchBook() {
        return java.ajax(java.connect("/path").body().replace(/\)/g, ""));
      }
      fetchBook();
    ''';
    expect(await books.jsEngine.eval(script, ctx), 'done');
    expect(calls, ['/path', '/book']);
  });

  test('提升具名函数与其调用链，保留同名同步方法和显式 await', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      return http.Response('book', 200);
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    const script = '''
      function title() { return fetch().toUpperCase(); }
      function fetch() { return java.ajax('/title'); }
      const local = {fetch:function(){ return "sync"; }};
      title().slice(0, 2) + "|" + local.fetch() + "|" + (await fetch());
    ''';
    final lifted = LegadoJsEngine.liftAsyncHostCalls(script);
    expect(lifted, contains('(await fetch()).toUpperCase()'));
    expect(lifted, contains('(await fetch());'));
    expect(lifted, isNot(contains('await local.fetch')));
    expect(LegadoJsEngine.liftAsyncHostCalls(lifted), lifted);
    expect(await books.jsEngine.eval(script, ctx), 'BO|sync|book');
    expect(paths, ['/title', '/title']);
  });

  test('只提升目标对象的 init 调用，保留字符串、注释和其他对象', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      return http.Response('first', 200);
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    const script = '''
      const section = {content: {init:function(){return java.ajax("/init")}}};
      const local = {init: function(){return "second"}};
      const sample = "section.content.init()"; // section.content.init()
      section.content.init().toUpperCase() + "|" + local.init() + "|" + sample;
    ''';
    final lifted = LegadoJsEngine.liftAsyncHostCalls(script);
    expect(lifted, contains('// section.content.init()'));
    expect(lifted, isNot(contains('await local.init')));
    expect(
      await books.jsEngine.eval(script, ctx),
      'FIRST|second|section.content.init()',
    );
    expect(paths, ['/init']);
  });

  test('模板表达式内读取请求地址，模板静态文本和普通插值保持原样', () async {
    final urls = <String>[];
    final client = MockClient((request) async {
      urls.add(request.url.toString());
      return http.Response('result', 200);
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    const script = r'''
      const term = "novel";
      const url = `${java.connect(source.getKey()).raw().request().url()}/search?q=${term}`;
      `java.ajax("literal")|${java.connect(url).body()}`;
    ''';
    expect(
      await books.jsEngine.eval(script, ctx),
      'java.ajax("literal")|result',
    );
    expect(urls, [_base, '$_base/search?q=novel']);
  });

  for (final entry in <String, String>{
    '对象别名':
        "const obj={init:function(){return java.ajax('/title')}}; "
        'const alias=obj; const text=alias.init(); text.trim();',
    '嵌套对象和多级别名':
        "const obj={content:{init:function(){return java.ajax('/title')}}}; "
        'const alias=obj; const nested=alias.content; nested.init().trim();',
    '函数别名':
        "function title(){return java.ajax('/title')} "
        'const alias=title; alias().trim();',
    '表达式箭头': "const title=()=>java.ajax('/title'); title().trim();",
    '块箭头': "const title=()=>{return java.ajax('/title')}; title().trim();",
    '带参数箭头': "const title=url=>java.ajax(url); title('/title').trim();",
    '箭头调用链':
        "const fetch=()=>java.ajax('/title'); "
        'const title=()=>fetch().trim(); title();',
    '对象箭头': "const obj={title:()=>java.ajax('/title')}; obj.title().trim();",
  }.entries) {
    test('异步辅助函数通过${entry.key}读取结果后再调用字符串方法', () async {
      final paths = <String>[];
      final client = MockClient((request) async {
        paths.add(request.url.path);
        await Future<void>.delayed(Duration.zero);
        return http.Response(' Book ', 200);
      });
      addTearDown(client.close);
      final books = LegadoBookService(client: client);
      addTearDown(books.close);
      final lifted = LegadoJsEngine.liftAsyncHostCalls(entry.value);
      expect(LegadoJsEngine.liftAsyncHostCalls(lifted), lifted);
      expect(await books.jsEngine.eval(entry.value, ctx), 'Book');
      expect(paths, ['/title']);
    });
  }

  test('无网络插值保留原文，字符串和正则中的花括号不截断模板', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      return http.Response('body', 200);
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    ctx.variables['title'] = 'Bo}ok';
    const template = r"`${java.get('title').replace(/}/g,'')}|${'}'}`";
    final script = "const body=java.ajax('/x');\n$template";
    expect(LegadoJsEngine.liftAsyncHostCalls(script), contains(template));
    expect(await books.jsEngine.eval(script, ctx), 'Book|}');
    expect(paths, ['/x']);
  });

  test('同步模板插值的注释保持原文，不触发网络改写', () {
    const template = r"`${/* } */ java.get('title')}`";
    final script = "const body=java.ajax('/x');\n$template";
    expect(LegadoJsEngine.liftAsyncHostCalls(script), contains(template));
  });

  test('网络模板正确跨过正则、字符串和注释中的花括号', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      return http.Response('Bo}ok', 200);
    });
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    const script =
        r"`书名：${java.ajax('/title').replace(/}/g, '') /* } */ + '}'}|${'ok'}`";
    expect(await books.jsEngine.eval(script, ctx), '书名：Book}|ok');
    expect(paths, ['/title']);
  });

  for (final helper in [
    "function title(){return java.ajax('/title')}",
    "const title=()=>java.ajax('/title');",
    "const title=()=>{return java.ajax('/title')};",
    "const obj={title:function(){return java.ajax('/title')}}; const alias=obj; "
        'const title=()=>alias.title();',
  ]) {
    test('模板间接读取异步函数并保留其他同步插值：$helper', () async {
      final paths = <String>[];
      final client = MockClient((request) async {
        paths.add(request.url.path);
        return http.Response(' Book ', 200);
      });
      addTearDown(client.close);
      final books = LegadoBookService(client: client);
      addTearDown(books.close);
      final script = helper + r" `书名：${title().trim()}|${'}'}`";
      expect(await books.jsEngine.eval(script, ctx), '书名：Book|}');
      expect(paths, ['/title']);
    });
  }

  for (final method in ['ajax', 'connect']) {
    test('java.$method 的毫秒超时会中断仍在等待的请求', () async {
      final aborted = Completer<void>();
      final client = MockClient.streaming((request, stream) async {
        await stream.drain<void>();
        await (request as http.Abortable).abortTrigger!;
        aborted.complete();
        throw http.RequestAbortedException(request.url);
      });
      addTearDown(client.close);
      final books = LegadoBookService(client: client);
      addTearDown(books.close);
      final args = method == 'ajax' ? '"/slow", 50' : '"/slow", null, 50';
      await expectLater(
        books.jsEngine
            .eval('java.$method($args)', ctx)
            .timeout(const Duration(seconds: 3)),
        throwsA(predicate((e) => e.toString().contains('TimeoutException'))),
      );
      expect(aborted.isCompleted, isTrue);
    });
  }

  test('CSS 的 nth-child(n) 按元素在兄弟节点中的位置匹配书名', () async {
    const html =
        '<div class="main-list-container"><div class="h-36">'
        '<div class="grow"><h2><i>序</i>空白<a href="/a">甲</a>'
        '<a href="/b">乙</a></h2></div></div></div>';
    final rules = service.ruleEngine;
    final row = (await rules.evalElements(
      '@css:.main-list-container>div.h-36',
      content: html,
      ctx: ctx,
    )).single;
    Future<List<String>> select(String index) => rules.evalStringList(
      '@css:.grow h2>a:nth-child($index)@text',
      content: row,
      ctx: ctx,
    );
    expect(await select('n'), ['甲', '乙']);
    expect(await select('2n'), ['甲']);
    expect(await select('odd'), ['乙']);
    expect(await select('-n+2'), ['甲']);
    expect(await select('n+3'), ['乙']);
    expect(await select('3'), ['乙']);
    expect(await select('0n+1'), isEmpty);
  });

  test('正文模板内嵌 CSS 规则先提取指定段落，未命中时回退到父容器', () async {
    Future<String> content(String body) => service.ruleEngine.evalString(
      '{{@css:.text-content1 .c-en@text||.text-content1@text}}',
      content: '<div class="text-content1">$body</div>',
      ctx: ctx,
    );
    expect(
      await content(
        '<p class="c-en">First</p><p>第一</p><p class="c-en">Next</p>',
      ),
      'First\nNext',
    );
    expect(await content('<p>全文</p>'), '全文');
  });

  test('字段脚本和模板中的 java.getString 仅查询当前搜索行', () async {
    final client = MockClient(
      (request) async => http.Response.bytes(
        utf8.encode(
          '<ul><li><a href="/a">甲</a><i>张</i></li>'
          '<li><a href="/b">乙</a><i>李</i></li></ul>',
        ),
        200,
      ),
    );
    addTearDown(client.close);
    final books = LegadoBookService(client: client);
    addTearDown(books.close);
    final source = _source.copyWith(
      ruleSearch: const LegadoSearchRule(
        bookList: 'li',
        name: 'a@text@js:result + java.getString("i@text")',
        author: '{{java.getString("i@text")}}',
        bookUrl: 'a@href',
      ),
    );
    final results = await books.search(source, '测试');
    expect(results.map((item) => item.name), ['甲张', '乙李']);
    expect(results.map((item) => item.author), ['张', '李']);
  });

  test('显式传入的片段和对象只对单次嵌套查询生效，URL 列表去重', () async {
    const markup = '<a href="/1">甲</a><a href="/1">乙</a><a href="/3">丙</a>';
    ctx.content = '<i>原文</i>';
    final value = await service.jsEngine.eval('''
      var html = '$markup';
      [
        java.getString('a@text', html),
        java.getString('name', {name: '书名'}),
        java.getStringList('a@href', html, true).join('|'),
        java.getString('i@text')
      ].join(';')
    ''', ctx);
    expect(value, '甲\n乙\n丙;书名;$_base/1|$_base/3;原文');
  });

  test('脚本可选取当前元素下的链接并读取属性、文字和内部 HTML', () async {
    const markup =
        '<div class="g"><a data-href="ignore" href="/a"><b>甲</b></a></div>'
        '<div class="g"><a href="/b">乙</a></div>';
    final value = await service.ruleEngine.evalString(
      '''
      @js:
      var list = java.getElements('.g');
      var a = list[0].select('a');
      var b = java.getElement('@@class.g.1').select('a');
      [a.text(), a.attr('href'), a.first().html(), b.text(), b.size()].join('|')
    ''',
      content: markup,
      ctx: ctx,
    );
    expect(value, '甲|/a|<b>甲</b>|乙|1');
  });

  test('从脚本返回的元素列表可继续用书源规则解析属性', () async {
    final rules = service.ruleEngine;
    final rows = await rules.evalElements(
      "<js>java.getElements('tbody tr td a')</js>",
      content: '<table><tr><td><a href="/a">甲</a></td></tr></table>',
      ctx: ctx,
    );
    expect(rows, hasLength(1));
    expect(
      await rules.evalString('href', content: rows.single, ctx: ctx),
      '/a',
    );
  });

  test('脚本章号及日期格式与 Legado 的数字、毫秒偏移规则一致', () async {
    final value = await service.jsEngine.eval('''
      [
        java.toNumChapter('卷一 第三十二章 正文'),
        java.toNumChapter('第１２３章'),
        java.toNumChapter('番外'),
        java.timeFormatUTC(0, 'yyyy-MM-dd HH:mm:ss', 28800000),
        java.timeFormatUTC(0, 'yyyy-MM-dd', -3600000)
      ].join('|')
    ''', ctx);
    expect(value, '第32章|第123章|番外|1970-01-01 08:00:00|1969-12-31');
  });

  test('脚本末尾的换行替换规则作用于脚本结果，不切断 JS 内部的井号', () async {
    final rules = service.ruleEngine;
    final title = await rules.evalString(
      r'''$.chapter_name@js:result
        .replace(/第([零一二三四五六七八九十百千]+)章/g,java.toNumChapter(result))
        ##(章)([^\s]+)(\s·)##$1 $2$3''',
      content: '{"chapter_name":"第二十章启程 · 小节"}',
      ctx: ctx,
    );
    expect(title, '第20章 启程 · 小节');
    expect(
      await rules.evalString(
        r'a@href@js:##/book/(\d+)##/detail/$1',
        content: '<a href="/book/123">书名</a>',
        ctx: ctx,
        isUrl: true,
      ),
      '$_base/detail/123',
    );
    expect(
      await rules.evalStringList(
        "@js:['甲##1','乙##2']\n##[0-9]",
        content: '',
        ctx: ctx,
      ),
      ['甲##', '乙##'],
    );
  });

  test('登录表单只提供非按钮默认值，与当前书源登录头隔离', () async {
    final source = _source.copyWith(
      loginUi:
          '[{"name":"排序","default":"最近"},{"name":"备注"},'
          '{"name":"保存","type":"button"}]',
    );
    await store.putLoginHeader(source.sourceKey, '{"X-Mode":"demo"}');
    final prefs = await SharedPreferences.getInstance();
    final initialKeys = prefs.getKeys();
    final value = await service.jsEngine.eval('''
      var form = source.getLoginInfoMap();
      [form['排序'], form['备注'], '保存' in form, 'X-Mode' in form,
       source.getLoginHeaderMap()['X-Mode']].join('|')
    ''', LegadoJsContext(source: source, baseUrl: _base));
    expect(value, '最近||false|false|demo');
    expect(
      await service.jsEngine.eval('source.getLoginInfoMap()', ctx),
      isEmpty,
    );
    final dynamicForm = LegadoJsContext(
      source: source.copyWith(loginUi: '@js:java.put("executed", "yes")'),
      baseUrl: _base,
    );
    expect(
      await service.jsEngine.eval('source.getLoginInfoMap()', dynamicForm),
      isEmpty,
    );
    expect(dynamicForm.variables, isEmpty);
    expect(prefs.getKeys(), initialKeys);
    expect(await store.getLoginHeader(source.sourceKey), '{"X-Mode":"demo"}');
  });

  test('WebView 四参数调用传递脚本和匹配条件，旧三参数保留 HTML 和地址回退', () async {
    final calls = <(String?, String?, String?)>[];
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
          calls.add((url, js, sourceRegex));
          return LegadoWebViewResult(
            url: url!,
            html: '<p>网页</p>',
            overrideUrl: sourceRegex == 'missing' ? '' : '$_base/$sourceRegex',
          );
        };
    final value = await service.jsEngine.eval('''
      var src = java.webViewGetSource(null, "/one", "load()", "page");
      var link = java.webViewGetOverrideUrl(null, "/two", "go()", "book");
      var miss = java.webViewGetSource(null, "/three", null, "missing");
      [src, link, miss].join('|')
    ''', ctx);
    expect(calls, [
      ('$_base/one', 'load()', 'page'),
      ('$_base/two', 'go()', 'book'),
      ('$_base/three', null, 'missing'),
    ]);
    expect(value, '$_base/page|$_base/book|');
    calls.clear();
    final legacy = await service.jsEngine.eval('''
      var page = java.webViewGetSource(null, "/legacy", "load()");
      var link = java.webViewGetOverrideUrl(null, "/legacy", "missing");
      [page, link].join('|')
    ''', ctx);
    expect(calls, [
      ('$_base/legacy', 'load()', null),
      ('$_base/legacy', null, 'missing'),
    ]);
    expect(legacy, '<p>网页</p>|$_base/legacy');
  });
}
