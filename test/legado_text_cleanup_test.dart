import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_text_cleanup.dart';

void main() {
  test('飘然文学简介保留段落并解码实体，不显示标签、脚本或重复空行', () {
    expect(
      cleanLegadoIntro(
        '<p> 机会！<br><br>　第二次<b>机会</b>&nbsp;&amp; 希望。'
        '<p>下一段&#x3002;<script>广告</script><style>p {}</style>',
      ),
      '机会！\n第二次机会 & 希望。\n下一段。',
    );
    expect(cleanLegadoIntro('<p>　<br>&nbsp;</p>'), isEmpty);
    expect(cleanLegadoIntro('<blockquote>简介。</blockquote>'), '简介。');
  });

  test('纯文本简介保留作者原文、字面尖括号与网址', () {
    const intro = '作者的话：<NPC> 也有自己的故事。  1 < 2。\nhttps://example.org/a?q=1&b=2';
    expect(cleanLegadoIntro('　$intro\r\n'), intro);
  });

  test('书源未声明净化时保留独立站名、混合空白、全角字符与零宽空格', () {
    expect(
      cleanLegadoParagraphs(
        '　第一段。\r\n笔%趣%阁www.bi q u ge.info\r\n'
        '　笔％趣％阁　ｗｗｗ．ｂｉ　ｑ　ｕ　ｇｅ．ｉｎｆｏ　\u2028'
        '笔　趣　阁：HTTPS://WWW.BI\u200bQUGE.INFO/\n'
        '　第二段。　',
      ),
      [
        '第一段。',
        '笔%趣%阁www.bi q u ge.info',
        '笔％趣％阁　ｗｗｗ．ｂｉ　ｑ　ｕ　ｇｅ．ｉｎｆｏ',
        '笔　趣　阁：HTTPS://WWW.BI\u200bQUGE.INFO/',
        '第二段。',
      ],
    );
  });

  test('正文及简介中的独立推广文本由用户或源规则决定是否保留', () {
    expect(
      cleanLegadoParagraphs(
        '请记住本书首发域名：www.example.org。手机版阅读网址：m.example.org\n'
        '请收藏本站：https://example.org/\n'
        '本站最新网址：www.example.org',
      ),
      [
        '请记住本书首发域名：www.example.org。手机版阅读网址：m.example.org',
        '请收藏本站：https://example.org/',
        '本站最新网址：www.example.org',
      ],
    );
    expect(
      cleanLegadoIntro('<p>飘然文学 www.example.org</p><p>简介。</p>'),
      '飘然文学 www.example.org\n简介。',
    );
  });

  test('保留网址、作者说明、站名对白和字面 HTML，不跨段猜测广告', () {
    const lines = [
      '笔趣阁',
      'www.biquge.info',
      'https://www.example.org/',
      '作者：笔趣阁',
      '作者主页：www.example.org',
      '请记住本站域名',
      'www.example.org',
      '作者有话说：请收藏本站：https://example.org/',
      '“笔%趣%阁www.bi q u ge.info”是他留下的唯一线索。',
      '笔趣阁www.biquge.info 上的文章是我写的。',
      '笔趣阁 https://example.org/author/123',
      '他在　书里写了 <p> 和 &lt;br&gt;。',
    ];
    expect(cleanLegadoParagraphs(lines.join('\n')), lines);
  });
}
