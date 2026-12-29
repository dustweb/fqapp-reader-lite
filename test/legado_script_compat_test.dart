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
