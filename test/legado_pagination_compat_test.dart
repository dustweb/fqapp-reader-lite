import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_source_store.dart';

const _base = 'https://pages.example.test';
const _source = LegadoBookSource(
  bookSourceName: '分页',
  bookSourceUrl: _base,
  ruleToc: LegadoTocRule(
    chapterList: r'$.rows',
    chapterName: r'$.title',
    chapterUrl: r'$.url',
    nextTocUrl: r'$.next',
  ),
  ruleContent: LegadoContentRule(content: r'$.body', nextContentUrl: r'$.next'),
);

const _book = LegadoBookItem(
  sourceName: '分页',
  sourceUrl: _base,
  bookUrl: '$_base/book',
  tocUrl: '$_base/toc/1',
  name: '示例',
);
const _chapter = LegadoChapterItem(index: 0, title: 'A', url: '$_base/ch/1');

http.Response _json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

LegadoBookService _service(MockClientHandler handler, {Directory? directory}) {
  final service = LegadoBookService(
    client: MockClient(handler),
    tocCacheDirectoryProvider: () async => directory,
  );
  addTearDown(service.close);
  return service;
}

class _LoopbackHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });
  tearDown(store.resetForTest);

  test('旧版全链校验搜索无结果不报告书源失效', () async {
    final service = _service((_) async => _json({'rows': []}));
    final result = await service.validateSource(
      _source.copyWith(
        searchUrl: '/search?key={{key}}',
        ruleSearch: const LegadoSearchRule(
          bookList: 'rows',
          name: 'title',
          bookUrl: 'url',
        ),
      ),
    );
    expect(result.ok, isFalse);
    expect(result.searchHitCount, 0);
    expect(result.failed, isFalse);
  });

  test('真实 HTTP 目录与校验共享同页导航过滤，卷名、分页和章节锚点保持原样', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final origin = 'http://127.0.0.1:${server.port}';
    final paths = <String>[];
    server.listen((request) async {
      final path = request.uri.path;
      paths.add(path);
      request.response.headers.contentType = ContentType.html;
      request.response.write(switch (path) {
        '/book' =>
          '''
          <div class="row">
            <ul>
              <li><a href="#footer">直达底部</a></li>
              <li><a href="javascript:;" onclick="mark()">加入书架</a></li>
              <li><a href="#" onclick="readbook()">点击阅读</a></li>
              <li><a href="/chapter/2">更新栏重复项</a></li>
            </ul>
          </div>
          <ul class="row">
            <li><a data-volume="true" href="#footer">卷一</a></li>
            <li><a href="/chapter/1">首章</a></li>
            <li><a href="#part">同页章节</a></li>
          </ul>
          <section id="part">第一节</section><div id="footer">页脚</div>
          <a class="next" href="/page2">下页</a>
        ''',
        '/page2' =>
          '''
          <nav id="menu">菜单</nav>
          <ul class="row">
            <li><a href="#menu">返回菜单</a></li>
            <li><a href="/chapter/2">第二章</a></li>
            <li><a href="/chapter/3#footer">直达底部</a></li>
            <li><a href="#footer">尾声</a></li>
          </ul>
          <section id="footer">尾声正文</section>
        ''',
        '/chapter/1' => '<div class="text">开篇正文</div>',
        _ => throw StateError('意外请求 $path'),
      });
      await request.response.close();
    });
    final source = LegadoBookSource(
      bookSourceUrl: origin,
      bookSourceName: '目录导航',
      ruleToc: const LegadoTocRule(
        chapterList: 'class.row@li',
        chapterName: 'a@text',
        chapterUrl: 'a@href',
        isVolume: 'a@data-volume',
        nextTocUrl: 'class.next@href',
      ),
      ruleContent: const LegadoContentRule(content: 'class.text@text'),
    );
    final book = LegadoBookItem(
      sourceName: source.bookSourceName,
      sourceUrl: origin,
      name: '测试',
      bookUrl: '$origin/book',
    );
    final service = HttpOverrides.runWithHttpOverrides(
      () => LegadoBookService(tocCacheDirectoryProvider: () async => null),
      _LoopbackHttp(),
    );
    addTearDown(service.close);
    final probe = await service.probeToc(source, book);
    expect(probe.map((c) => c.title), [
      '卷一',
      '首章',
      '同页章节',
      '第二章',
      '直达底部',
      '尾声',
    ]);
    expect(probe.first.isVolume, isTrue);
    expect(probe[1].nextChapterUrl, '$origin/book#part');
    expect(probe[4].url, '$origin/chapter/3#footer');
    expect(probe.last.url, '$origin/page2#footer');
    final first = probe.firstWhere((c) => !c.isVolume);
    expect((await service.content(source, book, first)).rawText, '开篇正文');
    expect(await service.cachedToc(source, book), isNull);
    final normal = await service.toc(source, book);
    expect(normal.map((c) => c.chapterId), probe.map((c) => c.chapterId));
    expect(await service.toc(source, book), normal);
    expect(paths, ['/book', '/page2', '/chapter/1', '/book', '/page2']);
  });

  test('JSON 目录按规则保留同页片段 URL', () async {
    final service = _service(
      (_) async => _json({
        'rows': [
          {'title': '开篇', 'url': '#header'},
          {'title': '尾声', 'url': '#footer'},
        ],
      }),
    );
    final result = await service.probeToc(_source, _book);
    expect(result.map((c) => c.url), [
      '$_base/toc/1#header',
      '$_base/toc/1#footer',
    ]);
  });

  test('发现频道保留单个 & 并区分 && 与换行，空发现规则回退到搜索规则', () async {
    final source = _source.copyWith(
      exploreUrl: '新书::/list?sort=new&page={{page}}&&推荐::/hot\n全部::/all',
      ruleExplore: const LegadoExploreRule(),
      ruleSearch: const LegadoSearchRule(
        bookList: r'$.rows',
        name: r'$.title',
        bookUrl: r'$.url',
      ),
    );
    final service = _service((request) async {
      expect(request.url.queryParameters, {'sort': 'new', 'page': '2'});
      return _json({
        'rows': [
          {'title': 'Book', 'url': '/book'},
        ],
      });
    });
    expect(source.supportsExplore, isTrue);
    final channels = await service.parseExploreChannels(source);
    expect(channels.map((c) => c.title), ['新书', '推荐', '全部']);
    final books = await service.explore(source, channels.first.url, page: 2);
    expect(books.single.bookUrl, _book.bookUrl);
  });

  test('真实 HTTP 重定向后对详情页复用最终地址，相对目录链接正确且不重复请求', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final calls = <String>[];
    server.listen((request) async {
      calls.add(request.uri.path);
      if (request.uri.path == '/search') {
        await request.response.redirect(Uri.parse('$base/book/7'));
        return;
      }
      request.response.write('<h1>Book</h1><a href="toc">Contents</a>');
      await request.response.close();
    });
    final service = HttpOverrides.runWithHttpOverrides(
      () => LegadoBookService(),
      _LoopbackHttp(),
    );
    addTearDown(service.close);
    final source = _source.copyWith(
      bookSourceUrl: base,
      searchUrl: '/search?q={{key}}',
      ruleSearch: const LegadoSearchRule(bookList: '.no-search-items'),
      ruleBookInfo: const LegadoBookInfoRule(name: 'h1@text', tocUrl: 'a@href'),
    );
    final books = await service.search(source, 'Book');
    expect(books.single.bookUrl, '$base/book/7');
    expect(books.single.name, 'Book');
    expect(books.single.tocUrl, '$base/book/toc');
    expect(calls, ['/search', '/book/7']);
  });

  test('书籍地址匹配详情模式时使用详情，详情直达源也可参与搜索', () async {
    final service = _service((_) async => _json({'name': 'Detail'}));
    final direct = _source.copyWith(
      searchUrl: '/book/{{key}}',
      bookUrlPattern: r'/book/\d+$',
      ruleBookInfo: const LegadoBookInfoRule(name: r'$.name'),
    );
    expect(direct.supportsSearch, isTrue);
    expect((await service.search(direct, '7')).single.name, 'Detail');
    final withList = direct.copyWith(
      ruleSearch: const LegadoSearchRule(bookList: r'$.rows'),
    );
    expect((await service.search(withList, '7')).single.name, 'Detail');
  });

  test('跳转后的搜索地址只匹配详情正则前缀时仍解析列表，空列表不冒充图书', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/find') {
        await request.response.redirect(
          Uri.parse('/results/?id=${request.uri.query}'),
        );
        return;
      }
      request.response.write('<h1>Search</h1>');
      if (request.uri.queryParameters['id'] == 'one') {
        request.response.write('<li><a href="/book/1/">First</a></li>');
      }
      await request.response.close();
    });
    final service = HttpOverrides.runWithHttpOverrides(
      () => LegadoBookService(),
      _LoopbackHttp(),
    );
    addTearDown(service.close);
    final source = _source.copyWith(
      bookSourceUrl: base,
      searchUrl: '/find?{{key}}',
      bookUrlPattern: '$base/.*/',
      ruleSearch: const LegadoSearchRule(
        bookList: 'li',
        name: 'a@text',
        bookUrl: 'a@href',
      ),
      ruleBookInfo: const LegadoBookInfoRule(name: 'h1@text'),
    );
    final one = (await service.search(source, 'one')).single;
    expect(one.name, 'First');
    expect(one.bookUrl, '$base/book/1/');
    expect(await service.search(source, 'none'), isEmpty);
  });

  test('无效可选地址正则不影响正常搜索，重复结果只返回一本', () async {
    final service = _service(
      (_) async => _json({
        'rows': [
          {'name': 'First', 'url': '/book'},
          {'name': 'Duplicate', 'url': '/book'},
        ],
      }),
    );
    final source = _source.copyWith(
      searchUrl: '/search?q={{key}}',
      bookUrlPattern: '[',
      ruleSearch: const LegadoSearchRule(
        bookList: r'$.rows',
        bookUrl: r'$.url',
        name: r'$.name',
      ),
    );
    expect((await service.search(source, 'book')).single.name, 'First');
  });

  test('按父节点分别取 children[0]，倒序章节合并后保留最后一条重复链接', () async {
    final service = _service(
      (_) async => http.Response('''
<section class="full_chapters">
  <div><a href="/b">B-old</a><a href="/a">A</a></div>
  <div><a href="/ad">skip</a></div>
</section>
<section class="full_chapters">
  <div><a href="/c">C</a><a href="/b">B</a></div>
</section>''', 200),
    );
    final source = _source.copyWith(
      ruleToc: const LegadoTocRule(
        chapterList: 'class.full_chapters@children[0]@tag.a[-1:0]',
        chapterName: 'text',
        chapterUrl: 'href',
      ),
    );
    final chapters = await service.probeToc(source, _book);
    expect(chapters.map((c) => c.title), ['A', 'B', 'C']);
    expect(chapters.map((c) => c.index), [0, 1, 2]);
    expect(chapters.first.nextChapterUrl, '$_base/b');
  });

  test('单个点号索引与 children 点号索引逐个父节点选直接子元素', () async {
    final service = _service(
      (_) async => http.Response('''
<section><a href="/a">A</a><a href="/b">B</a></section>
<section><a href="/c">C</a><a href="/d">D</a></section>''', 200),
    );
    for (final prefix in ['', 'children']) {
      Future<Iterable<String>> load(int index) async {
        final source = _source.copyWith(
          ruleToc: LegadoTocRule(
            chapterList: 'section@$prefix.$index',
            chapterName: 'text',
            chapterUrl: 'href',
          ),
        );
        return (await service.probeToc(source, _book)).map((c) => c.title);
      }

      expect(await load(0), ['A', 'C'], reason: '$prefix.0');
      expect(await load(-1), ['B', 'D'], reason: '$prefix.-1');
      expect(await load(2), isEmpty, reason: '$prefix.2');
    }
  });

  test('非数字排除索引明确报错，备用规则和属性值中的叹号仍可用', () async {
    final service = _service(
      (_) async => http.Response(
        '<section id="list"><dl><dd><a data-tag="!ok" href="/a">A</a></dd></dl></section>',
        200,
      ),
    );
    Future<List<LegadoChapterItem>> load(String list) => service.probeToc(
      _source.copyWith(
        ruleToc: LegadoTocRule(
          chapterList: list,
          chapterName: 'a@text',
          chapterUrl: 'a@href',
        ),
      ),
      _book,
    );
    await expectLater(
      load('id.list@dl@dd!td'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('数字索引'),
        ),
      ),
    );
    expect(await load('id.list@dl@dt'), isEmpty);
    final rows = await load('id.list@dl@dd!td||dd a[data-tag="!ok"]');
    expect(rows.single.title, 'A');
  });

  test('正文选取支持包含两端的索引区间、排除与按首次出现顺序去重', () async {
    final service = _service(
      (_) async => http.Response(
        '<article><p>A</p><p>B</p><p>C</p><p>D</p><p>E</p></article>',
        200,
      ),
    );
    Future<List<String>> read(String indices) async {
      final source = _source.copyWith(
        ruleContent: LegadoContentRule(content: 'article@tag.p$indices@text'),
      );
      return (await service.content(source, _book, _chapter)).paragraphs;
    }

    expect(await read('[1:-1]'), ['B', 'C', 'D', 'E']);
    expect(await read('[-1:-6:2]'), ['E', 'C', 'A']);
    expect(await read('[0:4:2,3,0]'), ['A', 'C', 'E', 'D']);
    expect(await read('[!1,-1]'), ['A', 'C', 'D']);
    expect(await read('[!0:1]'), ['C', 'D', 'E']);
    expect(await read('.2:0:-1:0'), ['C', 'A', 'E']);
    expect(await read('!0:2'), ['B', 'D', 'E']);
    expect(await read('[-9]'), isEmpty);
  });

  test('正文标题规则失败保留目录标题与正文，标题请求失败仍上报', () async {
    final paths = <String>[];
    final service = _service((request) async {
      paths.add(request.url.path);
      if (request.url.path == '/title') {
        throw http.ClientException('offline', request.url);
      }
      return _json({'body': '正文'});
    });
    Future<LegadoChapterContent> read(String title) => service.content(
      _source.copyWith(
        ruleContent: LegadoContentRule(content: r'$.body', title: title),
      ),
      _book,
      _chapter,
    );
    final result = await read('@js:throw new Error("bad title")');
    expect(result.title, _chapter.title);
    expect(result.rawText, '正文');
    await expectLater(
      read('@js:java.ajax("/title")'),
      throwsA(predicate<Object>((e) => e.toString().contains('offline'))),
    );
    expect(paths, ['/ch/1', '/ch/1', '/title']);
  });

  test('逐页目录先过滤当前页再选续页，跨页去重后按真实链接设置章节边界', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final paths = <String>[];
    server.listen((request) async {
      final path = request.uri.path;
      paths.add(path);
      request.response.headers.contentType = ContentType.html;
      request.response.write(switch (path) {
        '/toc/1' => '<a href="/a">A</a><link href="1"><link href="2">',
        '/toc/2' =>
          '<a href="/b">B-old</a><link href="2"><link href="3"><link href="ad">',
        '/toc/3' =>
          '<a href="/b">B</a><a href="/c">C</a><link href="3"><link href="1">',
        _ => '<a href="/unexpected">unexpected</a>',
      });
      await request.response.close();
    });
    final service = HttpOverrides.runWithHttpOverrides(
      () => LegadoBookService(tocCacheDirectoryProvider: () async => null),
      _LoopbackHttp(),
    );
    addTearDown(service.close);
    final source = _source.copyWith(
      bookSourceUrl: base,
      ruleToc: const LegadoTocRule(
        chapterList: 'tag.a',
        chapterName: 'text',
        chapterUrl: 'href',
        nextTocUrl: 'link@href',
      ),
    );
    final book = _book.copyWith(tocUrl: '$base/toc/1');
    final rows = await service.probeToc(source, book);
    expect(paths, ['/toc/1', '/toc/2', '/toc/3']);
    expect(rows.map((c) => c.title), ['A', 'B', 'C']);
    expect(rows[1].nextChapterUrl, '$base/c');
  });

  test('最新章节置顶时按完整目录中的最后一次出现保留顺序和属性', () async {
    final source = _source.copyWith(
      ruleToc: const LegadoTocRule(
        chapterList: r'$.rows',
        chapterName: r'$.title',
        chapterUrl: r'$.url',
        isVip: r'$.vip',
        nextTocUrl: r'$.next',
        formatJs: 'index + "." + title',
      ),
    );
    final service = _service((request) async {
      if (request.url.path == '/toc/1') {
        return _json({
          'rows': [
            {'title': '最新 C', 'url': '/c'},
            {'title': '最新 B', 'url': '/b'},
            {'title': 'A', 'url': '/a'},
            {'title': 'B', 'url': '/b'},
          ],
          'next': '/toc/2',
        });
      }
      return _json({
        'rows': [
          {'title': 'C', 'url': '$_base/c', 'vip': true},
        ],
      });
    });
    final chapters = await service.probeToc(source, _book);
    expect(chapters.map((c) => c.title), ['1.A', '2.B', '3.C']);
    expect(chapters.first.url, '$_base/a');
    expect(chapters.first.nextChapterUrl, '$_base/b');
    expect(chapters.last.isVip, isTrue);
    expect(chapters.last.nextChapterUrl, isEmpty);
  });

  test('跨页目录合并去重后整本反转，分卷、VIP 与下一章边界可从磁盘恢复', () async {
    final dir = await Directory.systemTemp.createTemp('legado-toc-pages-');
    addTearDown(() => dir.delete(recursive: true));
    final source = _source.copyWith(
      ruleToc: const LegadoTocRule(
        chapterList: r'-$.rows',
        chapterName: r'$.title',
        chapterUrl: r'$.url',
        isVolume: r'$.volume',
        isVip: r'$.vip',
        nextTocUrl: r'$.next',
      ),
    );
    final calls = <String>[];
    final service = _service((request) async {
      calls.add(request.url.path);
      if (request.url.path == '/toc/1') {
        return _json({
          'rows': [
            {'title': 'C', 'url': '/c', 'vip': true},
            {'title': 'B', 'url': '/b', 'vip': 0},
          ],
          'next': ['/toc/2', '/toc/2'],
        });
      }
      return _json({
        'rows': [
          {'title': 'B', 'url': '/b'},
          {'title': 'Volume', 'volume': true},
          {'title': 'A', 'url': '/a', 'volume': false},
        ],
        'next': '/toc/1',
      });
    }, directory: dir);
    void verify(List<LegadoChapterItem> chapters) {
      expect(chapters.map((c) => c.title), ['A', 'Volume', 'B', 'C']);
      expect(chapters.map((c) => c.index), [0, 1, 2, 3]);
      expect(chapters.first.nextChapterUrl, '$_base/b');
      expect(chapters[1].isVolume, isTrue);
      expect(chapters[2].isVip, isFalse);
      expect(chapters[2].nextChapterUrl, '$_base/c');
      expect(chapters.last.isVip, isTrue);
      expect(chapters.last.nextChapterUrl, isEmpty);
    }

    verify(await service.toc(source, _book));
    expect(calls, ['/toc/1', '/toc/2']);
    final offline = _service(
      (_) async => throw StateError('offline'),
      directory: dir,
    );
    verify((await offline.cachedToc(source, _book))!);
  });

  test('共享目录地址时不同章节和同名章节各自有稳定缓存键，普通 URL 沿用原键', () async {
    final dir = await Directory.systemTemp.createTemp('legado-shared-url-');
    addTearDown(() => dir.delete(recursive: true));
    final source = _source.copyWith(
      ruleToc: const LegadoTocRule(
        chapterList: r'$.rows',
        chapterName: r'$.title',
      ),
    );
    final service = _service(
      (_) async => _json({
        'rows': [
          {'title': 'A'},
          {'title': 'B'},
          {'title': 'A'},
        ],
      }),
      directory: dir,
    );
    final chapters = await service.toc(source, _book);
    expect(chapters.map((c) => c.url).toSet(), {_book.tocUrl});
    final ids = chapters.map((c) => c.chapterId).toList();
    expect(ids.toSet(), hasLength(3));
    final offline = _service(
      (_) async => throw StateError('offline'),
      directory: dir,
    );
    final restored = await offline.cachedToc(source, _book);
    expect(restored!.map((c) => c.chapterId), ids);
    final normal = _service(
      (_) async => _json({
        'rows': [
          {'title': 'Another', 'url': '/ch/1'},
        ],
      }),
    );
    expect(
      (await normal.toc(_source, _book)).single.chapterId,
      _chapter.chapterId,
    );
  });

  test('正文按顺序获取多个分页，跳过已访问页和下一章', () async {
    final calls = <String>[];
    final service = _service((request) async {
      final path = request.url.path;
      calls.add(path);
      if (path == '/toc/1') {
        return _json({
          'rows': [
            {'title': 'A', 'url': '/a'},
            {'title': 'B', 'url': '/b'},
          ],
        });
      }
      return _json({
        'body': path,
        'next': path == '/a' ? ['/a/2', '/a/3', '/a/2', '/b'] : ['/a', '/b'],
      });
    });
    final chapters = await service.toc(_source, _book);
    final body = await service.content(_source, _book, chapters.first);
    expect(body.paragraphs, ['/a', '/a/2', '/a/3']);
    expect(calls, ['/toc/1', '/a', '/a/2', '/a/3']);
  });

  test('逐页目录与末章只跟随续页首个链接，整章不串入导航或开篇', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final calls = <String>[];
    server.listen((request) async {
      final path = request.uri.path;
      calls.add(path);
      final data = switch (path) {
        '/toc1' => {
          'rows': [
            {'title': '卷首', 'volume': true},
            {'title': '第一章 起', 'url': '/opening'},
          ],
          'next': '/toc2',
        },
        '/toc2' => {
          'rows': [
            {'title': '第二章 承', 'url': '/middle'},
          ],
          'next': ['/toc3', '/unrelated'],
        },
        '/toc3' => {
          'rows': [
            {'title': '第三章 合', 'url': '/end1'},
            {'title': '下卷', 'volume': true},
          ],
        },
        '/end1' => {'body': '一页第一段<br>一页末段', 'next': '/end2'},
        '/end2' => {
          'body': '二页第一段<br>二页末段',
          'next': ['/end3', '/other'],
        },
        '/end3' => {'body': '三页第一段<br>全书完', 'next': '/opening'},
        _ => {
          'body': '不属于本章',
          'rows': [
            {'title': '其他目录', 'url': '/elsewhere'},
          ],
        },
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
    final source = _source.copyWith(
      bookSourceUrl: base,
      ruleToc: const LegadoTocRule(
        chapterList: r'$.rows',
        chapterName: r'$.title',
        chapterUrl: r'$.url',
        isVolume: r'$.volume',
        nextTocUrl: r'$.next',
      ),
    );
    final book = LegadoBookItem(
      sourceName: '分页',
      sourceUrl: base,
      bookUrl: '$base/book',
      tocUrl: '$base/toc1',
      name: '示例',
    );
    final rows = await service.toc(source, book);
    final end = rows.singleWhere((row) => row.url == '$base/end1');
    expect(end.nextChapterUrl, isEmpty);
    final content = await service.content(source, book, end);
    expect(content.rawText, '一页第一段\n\n一页末段\n\n二页第一段\n\n二页末段\n\n三页第一段\n\n全书完');
    expect(rows.map((c) => c.title), ['卷首', '第一章 起', '第二章 承', '第三章 合', '下卷']);
    expect(calls, ['/toc1', '/toc2', '/toc3', '/end1', '/end2', '/end3']);
  });

  test('text 按元素合并块间空白并忽略脚本，textNodes 只分行保留直接文本节点', () async {
    final service = _service((_) async => _json({}));
    const html =
        '<div class="js-novel-text">开始<b>甲</b>乙'
        '<p>第一   段<em>！</em></p>\n<p>第二段<br>续</p>'
        '<script>run()</script><style>body{}</style>结束</div>'
        '<div class="js-novel-text">尾声</div>';
    String select(String rule) =>
        service.ruleEngine.evalStringSync(rule, content: html, baseUrl: _base);
    expect(
      select('class.js-novel-text@text||class.p-novel__text@text'),
      '开始甲乙 第一 段！ 第二段 续 结束\n尾声',
    );
    expect(select('class.js-novel-text@textNodes'), '开始\n乙\n结束\n尾声');
    expect(select('class.js-novel-text@tag.p@text'), '第一 段！\n第二段 续');
  });

  test('@html 折叠行内标签间的排版换行，保留块、显式换行和预排版', () async {
    const html =
        '<div class="body"><h1>标题</h1>\r\n'
        '<span>甲</span> \r\n\t<b>乙</b><i>丙</i><br>'
        '<span>丁</span>\n<p>戊</p>'
        '<pre><span>己</span>\n<span>庚</span></pre></div>';
    final service = _service(
      (_) async => http.Response.bytes(
        utf8.encode(html),
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      ),
    );
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(content: '.body@html'),
    );
    final result = await service.content(source, _book, _chapter);
    expect(result.paragraphs, ['标题', '甲 乙丙', '丁', '戊', '己', '庚']);
    final original = service.ruleEngine.evalStringSync(
      '.body@all',
      content: html,
      baseUrl: _base,
    );
    expect(original, contains('</span> \n\t<b>'));
  });

  test('源正文保留行内 BOM，显示时再等长替换，控制字符仍被清理', () async {
    final service = _service(
      (_) async => _json({'body': '甲\ufeff乙\u0001丙\n丁\u200b戊'}),
    );
    final content = await service.content(_source, _book, _chapter);
    expect(content.rawText, '甲\ufeff乙\u200b丙\n\n丁\u200b戊');
    final shown = ChapterContent.fromPlainText(content.rawText);
    expect(shown.legacyText, '甲\u200b乙\u200b丙\n丁\u200b戊');
  });

  test('单独的 data 属性读取当前行，缺少属性时仍能选择同名标签', () {
    final service = _service((_) async => _json({}));
    String read(String markup) => service.ruleEngine.evalStringSync(
      'data-volume',
      content: markup,
      baseUrl: _base,
    );
    expect(read('<a data-volume="1">第二卷</a>'), '1');
    expect(read('<a href="/ch">正文</a>'), isEmpty);
    expect(read('<div><data-volume>分卷</data-volume></div>'), '分卷');
  });

  test('整章正则执行前相邻段落之间只保留一个换行', () async {
    final service = _service(
      (_) async => _json({'body': '<p>甲</p><p>乙</p><p>丙</p>'}),
    );
    final source = _source.copyWith(
      ruleContent: const LegadoContentRule(
        content: r'$.body',
        replaceRegex: r'##甲\n乙##甲乙',
      ),
    );
    expect((await service.content(source, _book, _chapter)).paragraphs, [
      '甲乙',
      '丙',
    ]);
  });

  test('正文格式化识别块边界和 HTML 实体，保留正文中的比较符号', () async {
    final service = _service(
      (_) async => _json({
        'body':
            '引子<article>小节<h2>标题</h2>1 < 2 且 3 > 2'
            '<hr>续段&#x3002;<dl><dd>甲</dd><dd>乙</dd></dl></article>结束',
      }),
    );
    final result = await service.content(_source, _book, _chapter);
    expect(result.paragraphs, [
      '引子',
      '小节',
      '标题',
      '1 < 2 且 3 > 2',
      '续段。',
      '甲',
      '乙',
      '结束',
    ]);
  });

  test('目录和正文均能连续读取 21 页，超限不返回残缺结果也不覆盖上次完整缓存', () async {
    var total = 21;
    final service = _service((request) async {
      final prefix = request.url.pathSegments.first;
      final page = int.parse(request.url.pathSegments.last);
      return _json({
        'rows': [
          {'title': 'Title $page', 'url': '/part/$page'},
        ],
        'body': 'Page $page',
        if (page < total) 'next': '/$prefix/${page + 1}',
      });
    });
    expect(await service.toc(_source, _book), hasLength(21));
    final text = await service.content(_source, _book, _chapter);
    expect(text.paragraphs, hasLength(21));
    expect(text.paragraphs.last, 'Page 21');

    total = LegadoBookService.maxPaginationPages + 1;
    final error = throwsA(
      isA<StateError>().having((e) => e.message, 'message', contains('未能完整加载')),
    );
    await expectLater(service.refreshToc(_source, _book), error);
    expect(await service.cachedToc(_source, _book), hasLength(21));
    final other = _book.copyWith(lastChapter: 'updated');
    await expectLater(service.toc(_source, other), error);
    expect(await service.cachedToc(_source, other), isNull);
    await expectLater(service.content(_source, _book, _chapter), error);
  });

  test('中途 HTTP 失败不保存不完整目录', () async {
    final service = _service((request) async {
      if (request.url.path.endsWith('/2')) return http.Response('error', 503);
      return _json({
        'rows': [
          {'title': 'A', 'url': '/a'},
        ],
        'next': '/toc/2',
      });
    });
    await expectLater(service.toc(_source, _book), throwsStateError);
    expect(await service.cachedToc(_source, _book), isNull);
  });

  test('已启用源被用户停用后，不请求正文下一页', () async {
    await store.upsertAll([_source]);
    var calls = 0;
    final service = _service((request) async {
      calls++;
      await store.setEnabled(_base, false);
      return _json({'body': 'A', 'next': '/part/2'});
    });
    await expectLater(
      service.content(_source, _book, _chapter),
      throwsStateError,
    );
    expect(calls, 1);
  });

  test('不同 HTTP 客户端按同一书源共享配额，其他源独立，支持两种频率写法', () async {
    final a = _source.copyWith(
      concurrentRate: '2/100',
      enabledCookieJar: false,
    );
    final b = a.copyWith(
      bookSourceUrl: 'https://second.example.test',
      concurrentRate: '30',
    );
    await store.getLoginHeader(a.sourceKey);
    await store.getLoginHeader(b.sourceKey);
    final calls = <String>[];
    final mock = MockClient((request) async {
      calls.add(request.url.path);
      return _json({});
    });
    final one = LegadoHttpClient(client: mock);
    final two = LegadoHttpClient(client: mock);
    addTearDown(one.close);
    addTearDown(two.close);
    fakeAsync((time) {
      var completed = 0;
      void send(LegadoHttpClient client, LegadoBookSource src, String path) {
        client
            .send(
              LegadoRequestSpec(url: '${src.bookSourceUrl}/$path'),
              source: src,
            )
            .then((_) => completed++);
      }

      send(one, a, 'a1');
      send(two, a, 'a2');
      send(one, a, 'a3');
      send(two, b, 'b1');
      send(two, b, 'b2');
      time.flushMicrotasks();
      expect(calls, ['/a1', '/a2', '/b1']);
      time.elapse(const Duration(milliseconds: 30));
      expect(calls.last, '/b2');
      time.elapse(const Duration(milliseconds: 69));
      expect(completed, 4);
      time.elapse(const Duration(milliseconds: 1));
      expect(calls.last, '/a3');
      expect(completed, 5);
      time.elapse(const Duration(milliseconds: 100));
    });
  });
}
