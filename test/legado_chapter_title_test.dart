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

const _base = 'https://chapter-title.example.test';
const _source = LegadoBookSource(
  bookSourceUrl: _base,
  bookSourceName: '轻说百科规则测试',
  ruleContent: LegadoContentRule(content: 'class.card-body.0@html##{{title}}'),
);

LegadoJsContext _context([String? title]) => LegadoJsContext(
  source: _source,
  baseUrl: '$_base/1',
  chapter: {'title': ?title},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LegadoRuleEngine rules;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
    final client = LegadoHttpClient();
    addTearDown(client.close);
    rules = LegadoRuleEngine(jsEngine: LegadoJsEngine(httpClient: client));
  });
  tearDown(LegadoSourceStore.instance.resetForTest);

  test('JS 和文本模板使用当前章标题，未提供章节时返回空串', () async {
    for (final title in ['第一话 (上)', '第二话', null]) {
      final ctx = _context(title);
      final expected = [title ?? '', title ?? ''].join('|');
      for (final rule in [
        '@js:title + "|" + chapter.title',
        '{{ title }}|{{chapter.title}}',
      ]) {
        expect(await rules.evalString(rule, content: '', ctx: ctx), expected);
      }
    }
  });

  test('章节标题里的正则和规则分隔符只按原文匹配，保留相似句子', () async {
    const title = r'番外.*[甲](上)+?##A||B%%C\D$1';
    final ctx = _context(title);
    const body = '$title 正文：番外甲上，山下风起。';
    for (final token in ['{{title}}', '{{ chapter.title }}']) {
      expect(
        await rules.evalString('##$token', content: body, ctx: ctx),
        '正文：番外甲上，山下风起。',
      );
    }
    expect(
      await rules.evalStringList(
        r'p@text##^{{chapter.title}}\s*',
        content: '<p>第1.2话 开头</p><p>第1X2话 相似标题</p>',
        ctx: _context('第1.2话'),
      ),
      ['开头', '第1X2话 相似标题'],
    );
  });

  test('缺少标题仍提取正文，跳过可能扩大匹配范围的标题清理', () async {
    for (final title in [null, '', '  ']) {
      expect(
        await rules.evalString(
          'class.card-body.0@html##^.*{{title}}',
          content: '<div class="card-body"><p>正文保留</p></div>',
          ctx: _context(title),
        ),
        '<p>正文保留</p>',
      );
    }
  });

  test('替换文本保留标题中的分组符号，同时支持规则本身的捕获组', () async {
    expect(
      await rules.evalString(
        r'p@text##(正文)##{{chapter.title}}：$1',
        content: '<p>正文</p>',
        ctx: _context(r'[外传] $1'),
      ),
      r'[外传] $1：正文',
    );
  });

  test('分页提示与正文挤在同一行时，html 后缀正则仅清理对应段落', () async {
    final client = MockClient((request) async {
      final first = request.url.path == '/1';
      final html = first
          ? '<div id="main">标题(第1/2页)<br><br>首段<br>尾段<br>广告</div>'
                '<a href="/2">下一页</a>'
          : '<div id="main"><h1>小节</h1><script>脚本</script>'
                '<style>.foo{}</style><div>说明内容</div>甲乙<br>丙丁</div>';
      return http.Response(
        html,
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );
    });
    final service = LegadoBookService(client: client);
    addTearDown(service.close);
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: r'id.main@html##.*广告.*|.*\(第\d+/\d+页\)|说明.*',
        nextContentUrl: 'a@href',
      ),
    );
    final content = await service.content(
      source,
      const LegadoBookItem(
        sourceName: '分页',
        sourceUrl: _base,
        bookUrl: '$_base/book',
        name: '测试书',
      ),
      const LegadoChapterItem(index: 0, title: '标题', url: '$_base/1'),
    );
    expect(content.paragraphs, ['首段', '尾段', '小节', '甲乙', '丙丁']);
  });

  test('提取 html 去掉脚本样式，不改动后续 all 规则使用的文档', () async {
    const markup =
        '<div id="a"><p>甲<b>乙</b></p>'
        '<script>run()</script><style>.a{}</style></div>';
    final ctx = _context();
    expect(
      await rules.evalString('id.a@html', content: markup, ctx: ctx),
      '<p>甲<b>乙</b></p>',
    );
    expect(
      await rules.evalString('id.a@all', content: markup, ctx: ctx),
      markup,
    );
  });

  test('正文服务按轻说百科规则选取首个卡片，去掉标题并保留段落', () async {
    const book = LegadoBookItem(
      sourceName: '轻说百科规则测试',
      sourceUrl: _base,
      bookUrl: '$_base/book',
      name: '山海',
    );
    const chapter = LegadoChapterItem(
      index: 0,
      title: '第1.2话 (上) & [番外]',
      url: '$_base/1',
    );
    final client = MockClient((request) async {
      expect(request.url.toString(), chapter.url);
      return http.Response(
        '<div class="card-body"><h2>第1.2话 (上) &amp; [番外]</h2>'
        '<p>第1X2话 上 番。</p><p>第二段正文。</p></div>'
        '<div class="card-body"><p>其他卡片</p></div>',
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );
    });
    addTearDown(client.close);
    final service = LegadoBookService(client: client);
    addTearDown(service.close);
    final result = await service.content(_source, book, chapter);
    expect(result.title, chapter.title);
    expect(result.paragraphs, ['第1X2话 上 番。', '第二段正文。']);
    expect(result.rawText, '第1X2话 上 番。\n\n第二段正文。');
  });
}
