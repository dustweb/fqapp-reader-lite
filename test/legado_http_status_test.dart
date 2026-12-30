import 'dart:async';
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
import 'package:fqapp/services/legado_source_probe.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

class _LocalHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

Future<String> _serve(
  void Function(HttpRequest request, String body) handle,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    final body = await utf8.decoder.bind(request).join();
    handle(request, body);
    await request.response.close();
  });
  return 'http://127.0.0.1:${server.port}';
}

void _redirect(HttpRequest request, int status, String path) {
  request.response.statusCode = status;
  request.response.headers.set(HttpHeaders.locationHeader, path);
}

LegadoBookSource _source(String origin) => LegadoBookSource(
  bookSourceUrl: origin,
  bookSourceName: '状态测试源',
  searchUrl: '/search?q={{key}}',
  ruleSearch: const LegadoSearchRule(
    bookList: r'$.rows',
    name: r'$.name',
    bookUrl: r'$.url',
  ),
  ruleBookInfo: const LegadoBookInfoRule(name: r'$.name', tocUrl: r'$.toc'),
);

LegadoBookService _bookService() {
  final service = HttpOverrides.runWithHttpOverrides(
    () => LegadoBookService(),
    _LocalHttp(),
  );
  addTearDown(service.close);
  return service;
}

LegadoHttpClient _client() {
  final client = HttpOverrides.runWithHttpOverrides(
    () => LegadoHttpClient(),
    _LocalHttp(),
  );
  addTearDown(client.close);
  return client;
}

Matcher _statusError(int code, String message) => throwsA(
  isA<StateError>().having(
    (e) => e.message,
    '中文提示',
    allOf(contains('HTTP $code'), contains(message)),
  ),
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

  test('搜索 403 明确提示拒绝访问，同一书源 JS 可继续读取原始状态和正文', () async {
    final base = await _serve((request, _) {
      request.response.statusCode = 403;
      request.response.write('denied');
    });
    final source = _source(base);
    final service = _bookService();
    await expectLater(
      service.search(source, 'book'),
      _statusError(403, '拒绝访问'),
    );
    final response = await service.jsEngine.eval(
      'const reply = java.connect("$base/search");\n'
      'return reply.code() + "|" + reply.body();',
      LegadoJsContext(source: source, baseUrl: base),
    );
    expect(response, '403|denied');
  });

  test('登录检查可以读取首个错误响应，原样返回仍报告 HTTP 失败', () async {
    final base = await _serve((request, _) {
      if (request.uri.path == '/available') {
        request.response.write('{"rows":[{"name":"One","url":"/1"}]}');
      } else {
        request.response.statusCode = 401;
        request.response.write('check');
      }
    });
    final service = _bookService();
    for (final url in [
      '/search',
      '/search,{"method":"POST","body":"q={{key}}"}',
    ]) {
      final source = _source(base).copyWith(searchUrl: url);
      for (final script in ['', 'result']) {
        await expectLater(
          service.search(source.copyWith(loginCheckJs: script), 'book'),
          _statusError(401, '搜索失败'),
        );
      }
      final checked = source.copyWith(
        loginCheckJs:
            'result.code() === 401 && result.body() === "check" ? java.connect("/available") : result',
      );
      expect((await service.search(checked, 'book')).single.name, 'One');
    }
  });

  test('搜索 200 空列表仍是有效结果', () async {
    final base = await _serve((request, _) {
      request.response.write('{"rows":[]}');
    });
    expect(await _bookService().search(_source(base), 'missing'), isEmpty);
  });

  test('登录脚本未能处理错误页时保留 HTTP 分类，200 的脚本错误仍可见', () async {
    var status = 401;
    final base = await _serve((request, _) {
      request.response.statusCode = status;
      request.response.write('unavailable');
    });
    final store = LegadoSourceStore.instance;
    for (final script in [
      'result.code() === 200 ? result : null',
      'JSON.parse(result.body())',
    ]) {
      await store.upsertAll([_source(base).copyWith(loginCheckJs: script)]);
      for (final code in [401, 503]) {
        status = code;
        final source = store.sources.single;
        final result = await LegadoSourceProbe(
          service: _bookService(),
        ).run(source, LegadoCheckOptions.quick);
        expect(
          result.issue,
          code == 401
              ? LegadoCheckIssue.verification
              : LegadoCheckIssue.network,
        );
        expect(result.message, contains('HTTP $code'));
        expect(await store.recordCheckResult(result, checked: source), isTrue);
        expect(await store.disableFailedSources(), 0);
        expect(store.sources.single.enabled, isTrue);
      }
    }
    status = 200;
    final invalid = _source(base).copyWith(loginCheckJs: 'null');
    final result = await LegadoSourceProbe(
      service: _bookService(),
    ).run(invalid, LegadoCheckOptions.quick);
    expect(result.issue, LegadoCheckIssue.rule);
    expect(result.message, contains('登录检查未返回有效响应'));
  });

  test('空搜索页不满足详情脚本时保留未命中，明确的详情错误仍要报告', () async {
    var body = '{"rows":[]}';
    final base = await _serve((request, _) => request.response.write(body));
    final source = _source(base).copyWith(
      ruleBookInfo: const LegadoBookInfoRule(
        init:
            '@js:source.setVariable("candidate"); '
            'JSON.stringify(JSON.parse(result).book.metadata)',
        name: r'$.name',
        author: '@js:source.getVariable()',
      ),
    );
    final store = LegadoSourceStore.instance;
    await store.upsertAll([source]);
    await store.setSourceVariable(source.sourceKey, 'original');
    const options = LegadoCheckOptions(
      steps: {LegadoCheckStep.search, LegadoCheckStep.info},
    );
    final result = await LegadoSourceProbe(
      service: _bookService(),
    ).run(source, options);
    expect(result.searchMissed, isTrue);
    expect(result.failedGroups, isEmpty);
    expect(await store.getSourceVariable(source.sourceKey), 'original');
    expect(await store.recordCheckResult(result, checked: source), isTrue);
    expect(await store.disableFailedSources(), 0);
    expect(store.sources.single.enabled, isTrue);

    body = '{"book":{"metadata":{"name":"One"}}}';
    final hit = (await _bookService().search(source, 'One')).single;
    expect(hit.name, 'One');
    expect(hit.author, 'candidate');
    expect(await store.getSourceVariable(source.sourceKey), 'candidate');

    body = '{"rows":[]}';
    final explicit = source.copyWith(bookUrlPattern: r'/search.*');
    final broken = await LegadoSourceProbe(
      service: _bookService(),
    ).run(explicit, options);
    expect(broken.issue, LegadoCheckIssue.rule);
    expect(broken.message, contains('metadata'));
  });

  test('搜索跳转到仅有标题和同页目录的详情时允许部分书名命中', () async {
    final paths = <String>[];
    final base = await _serve((request, _) {
      paths.add(request.uri.path);
      if (request.uri.path == '/search') {
        _redirect(request, 302, '/book/7');
        return;
      }
      request.response.headers.contentType = ContentType.html;
      request.response.write('<h1>山河录</h1><a href="/7/1">第一章</a>');
    });
    final source = _source(base).copyWith(
      ruleSearch: const LegadoSearchRule(bookList: 'li', name: 'a@text'),
      ruleBookInfo: const LegadoBookInfoRule(name: 'h1@text'),
      ruleToc: const LegadoTocRule(
        chapterList: 'a',
        chapterName: 'text',
        chapterUrl: 'href',
      ),
    );
    final service = _bookService();
    final result = (await service.search(source, '山河')).single;
    expect(result.name, '山河录');
    expect(result.bookUrl, '$base/book/7');
    final info = await service.bookInfo(source, result);
    expect((await service.probeToc(source, info)).single.title, '第一章');
    expect(paths, ['/search', '/book/7']);
  });

  test('无跳转的搜索可直返详情，列表选择器为空时复用响应解析同页目录', () async {
    final paths = <String>[];
    final base = await _serve((request, _) {
      paths.add(request.uri.path);
      request.response.headers.contentType = ContentType.html;
      request.response.write('''
        <h1>山河录</h1><span class="author">林一</span>
        <div class="toc"><a href="/read/1">第一章</a></div>
      ''');
    });
    final source = _source(base).copyWith(
      ruleSearch: const LegadoSearchRule(
        bookList: '.results li',
        name: 'a@text',
      ),
      ruleBookInfo: const LegadoBookInfoRule(
        name: 'h1@text',
        author: '.author@text',
      ),
      ruleToc: const LegadoTocRule(
        chapterList: '.toc a',
        chapterName: 'text',
        chapterUrl: 'href',
      ),
    );
    final service = _bookService();
    final result = (await service.search(source, '山河')).single;
    expect(result.name, '山河录');
    expect(result.author, '林一');
    final info = await service.bookInfo(source, result);
    final toc = await service.probeToc(source, info);
    expect(toc.single.url, '$base/read/1');
    expect(paths, ['/search']);
  });

  test('回退仅限无列表元素，普通空页和错误标题不冒充详情', () async {
    final base = await _serve((request, _) {
      request.response.headers.contentType = ContentType.html;
      request.response.write(switch (request.uri.queryParameters['q']) {
        'no-match' => '<h1>搜索结果</h1>',
        'error' => '<h1>404</h1>',
        'row' => '<h1>row</h1><li><span>缺少书名</span></li>',
        _ => '<h1>山河录</h1>',
      });
    });
    final source = _source(base).copyWith(
      ruleSearch: const LegadoSearchRule(bookList: 'li', name: 'a@text'),
      ruleBookInfo: const LegadoBookInfoRule(name: 'h1@text'),
    );
    final service = _bookService();
    for (final key in ['no-match', 'error', 'row']) {
      expect(await service.search(source, key), isEmpty, reason: key);
    }
    final book = (await service.search(source, '山河录')).single;
    expect((await service.bookInfo(source, book)).name, '山河录');
    expect(
      await service.search(source.copyWith(bookUrlPattern: '/book/.+'), '山河录'),
      isEmpty,
    );
  });

  test('旧版校验使用书源关键词并区分服务错误和规则失败', () async {
    final keys = <String?>[];
    final base = await _serve((request, _) {
      keys.add(request.uri.queryParameters['q']);
      request.response.statusCode = 503;
      request.response.write('unavailable');
    });
    final service = _bookService();
    for (final word in ['专用词', '++https://example.test/toc']) {
      final source = _source(base).copyWith(
        ruleSearch: LegadoSearchRule(bookList: 'li', checkKeyWord: word),
      );
      final result = await service.validateSource(
        source,
        defaultKeyword: '默认词',
      );
      expect(result.issue, LegadoCheckIssue.network);
      expect(result.message, contains('HTTP 503'));
      expect(result.failed, isFalse);
    }
    expect(keys, ['专用词', '默认词']);
  });

  test('GET 搜索接受相对跳转，详情地址以跳转后的绝对链接为基准', () async {
    final paths = <String>[];
    final base = await _serve((request, _) {
      paths.add(request.uri.path);
      if (request.uri.path == '/search') {
        _redirect(request, 302, '/result/list.html');
      } else if (request.uri.path == '/result/list.html') {
        request.response.write('{"rows":[{"name":"One","url":"book/1"}]}');
      } else if (request.uri.path == '/result/book/1') {
        request.response.write('{"name":"One","toc":"chapters"}');
      } else {
        request.response.statusCode = 404;
      }
    });
    final source = _source(base);
    final service = _bookService();
    final item = (await service.search(source, 'book')).single;
    expect(item.bookUrl, '$base/result/book/1');
    final book = await service.bookInfo(source, item);
    expect(book.tocUrl, '$base/result/book/chapters');
    expect(paths, ['/search', '/result/list.html', '/result/book/1']);
  });

  test('GET 同源跳转使用途中设置的 Cookie，跨站后只读取公开页面', () async {
    final seen = <String?>[];
    final other = await _serve((request, _) {
      seen.add(request.headers.value('cookie'));
      seen.add(request.headers.value('x-source-option'));
      request.response.headers.add('Set-Cookie', 'lang=foreign');
      request.response.write('public');
    });
    final base = await _serve((request, _) {
      if (request.uri.path == '/start') {
        request.response.headers.add('Set-Cookie', 'lang=zh');
        _redirect(request, 302, '/second');
      } else {
        seen.add(request.headers.value('cookie'));
        _redirect(request, 301, '$other/target');
      }
    });
    final source = _source(base);
    final response = await _client().send(
      LegadoRequestSpec(
        url: '$base/start',
        headers: const {'X-Source-Option': 'local'},
      ),
      source: source,
      bookStage: '搜索',
    );
    expect(response.body, 'public');
    expect(response.url, '$other/target');
    expect(seen, ['lang=zh', null, null]);
    expect(
      await LegadoSourceStore.instance.getCookieHeader(source.sourceKey),
      'lang=zh',
    );
  });

  test('书源直接请求其他来源时不自动附加或保存本地登录状态', () async {
    final source = _source('https://books.example.test');
    final store = LegadoSourceStore.instance;
    await store.mergeCookiesFromHeader(source.sourceKey, 'lang=zh');
    await store.putLoginHeader(source.sourceKey, '{"X-Preference":"source"}');
    final seen = <(String?, String?)>[];
    final mock = MockClient((request) async {
      seen.add((request.headers['Cookie'], request.headers['X-Preference']));
      return http.Response(
        'ok',
        200,
        headers: const {HttpHeaders.setCookieHeader: 'lang=foreign'},
      );
    });
    addTearDown(mock.close);
    final client = LegadoHttpClient(client: mock);
    addTearDown(client.close);
    await client.send(
      const LegadoRequestSpec(
        url: 'https://cdn.example.test/page',
        headers: {'X-Preference': 'page'},
      ),
      source: source,
      bookStage: '详情',
    );
    await client.send(
      LegadoRequestSpec(url: source.bookSourceUrl),
      source: source,
      bookStage: '目录',
    );
    expect(seen, [(null, 'page'), ('lang=zh', 'source')]);
  });

  for (final code in [301, 302, 303]) {
    test('POST $code 同源相对跳转只发 GET，复用最终详情地址解析目录', () async {
      final calls = <(String, String, String, String?)>[];
      final base = await _serve((request, body) {
        calls.add((
          request.method,
          request.uri.path,
          body,
          request.headers.value(HttpHeaders.contentTypeHeader),
        ));
        if (request.uri.path == '/search') {
          _redirect(request, code, 'book/7');
        } else {
          request.response.write('{"name":"Book","toc":"chapters"}');
        }
      });
      final source = _source(base).copyWith(
        searchUrl: '/search,{"method":"POST","body":"q={{key}}"}',
        header: '{"Content-Type":"application/x-www-form-urlencoded"}',
      );
      final result = await _bookService().search(source, 'Book');
      expect(result.single.bookUrl, '$base/book/7');
      expect(result.single.tocUrl, '$base/book/chapters');
      expect(calls, [
        ('POST', '/search', 'q=Book', 'application/x-www-form-urlencoded'),
        ('GET', '/book/7', '', null),
      ]);
    });
  }

  test('POST 301 跨站仍停止，目标不接收表单或请求头', () async {
    var received = 0;
    final other = await _serve((request, _) => received++);
    final base = await _serve((request, _) {
      _redirect(request, 301, '$other/target');
    });
    await expectLater(
      _client().send(
        LegadoRequestSpec(
          url: '$base/start',
          method: 'POST',
          body: 'q=test',
          headers: const {'X-Source-Option': 'local-only'},
        ),
        source: _source(base),
        bookStage: '搜索',
      ),
      _statusError(301, '跨站跳转'),
    );
    expect(received, 0);
  });

  test('普通请求带默认浏览器和缓存控制，保留显式请求头', () async {
    final seen = <HttpHeaders>[];
    final base = await _serve((request, _) => seen.add(request.headers));
    final client = _client();
    await client.send(LegadoRequestSpec(url: base), bookStage: '域名');
    await client.send(
      LegadoRequestSpec(
        url: base,
        headers: const {
          'user-agent': 'Source',
          'cache-control': 'no-store',
          'connection': 'close',
        },
      ),
      bookStage: '搜索',
    );
    expect(seen.first.value('User-Agent'), LegadoHttpClient.defaultUserAgent);
    expect(seen.first.value('Cache-Control'), 'no-cache');
    expect(seen.first.value('Connection')?.toLowerCase(), 'keep-alive');
    expect(seen.first.value('Keep-Alive'), '300');
    expect(seen.last.value('User-Agent'), 'Source');
    expect(seen.last.value('Cache-Control'), 'no-store');
    expect(seen.last.value('Connection'), 'close');
    expect(seen.last.value('Keep-Alive'), isNull);
  });

  test('多条 Set-Cookie 保留各自值，同源临时 Cookie 按名称覆盖且不写回', () async {
    final cookies = <String?>[];
    final base = await _serve((request, _) {
      cookies.add(request.headers.value('Cookie'));
      if (request.uri.path == '/start') {
        request.response.headers
          ..add(
            'Set-Cookie',
            'style=old; Expires=Thu, 01 Jan 2099 00:00:00 GMT; Path=/',
          )
          ..add('Set-Cookie', 'lang=zh; Path=/; HttpOnly');
      }
    });
    final client = _client();
    final source = _source(base);
    Future<void> fetch(
      String path, [
      Map<String, String> headers = const {},
    ]) async {
      await client.send(
        LegadoRequestSpec(url: '$base/$path', headers: headers),
        source: source,
        bookStage: '搜索',
      );
    }

    await fetch('start');
    await fetch('custom', {'cookie': 'style=new; flag=1'});
    await fetch('normal');
    expect(cookies.first, isNull);
    expect(
      cookies[1]?.split('; '),
      unorderedEquals(['style=new', 'lang=zh', 'flag=1']),
    );
    expect(
      cookies.last?.split('; '),
      unorderedEquals(['style=old', 'lang=zh']),
    );
  });

  test('GET 搜索在响应头断流后只恢复一次，第二次用完整响应', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final requests = <String>[];
    server.listen((socket) async {
      try {
        final first = await socket
            .cast<List<int>>()
            .transform(ascii.decoder)
            .transform(const LineSplitter())
            .first;
        requests.add(first);
        if (requests.length == 1) {
          socket.write('HTTP/1.1 200 OK\r\nContent-Ty');
        } else {
          const body = '{"rows":[{"name":"One","url":"/1"}]}';
          socket.write(
            'HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body',
          );
        }
        await socket.flush();
      } finally {
        socket.destroy();
      }
    });
    final source = _source('http://127.0.0.1:${server.port}');
    final results = await _bookService().search(source, 'book');
    expect(results.single.name, 'One');
    expect(requests, [
      'GET /search?q=book HTTP/1.1',
      'GET /search?q=book HTTP/1.1',
    ]);
  });

  test('断流恢复区分显式重试上限、POST、脚本请求与不完整正文', () async {
    var count = 0;
    final mock = MockClient((request) async {
      count++;
      final part = request.url.path == '/body' ? 'body' : 'header';
      throw http.ClientException(
        'Connection closed before full $part was received',
        request.url,
      );
    });
    addTearDown(mock.close);
    final client = LegadoHttpClient(client: mock);
    addTearDown(client.close);
    Future<void> check(String path, int calls, {String? stage = '搜索'}) async {
      count = 0;
      final spec = LegadoHttpClient.buildRequestSpec(
        path,
        baseUrl: 'https://books.example.test',
      );
      await expectLater(
        client.send(spec, bookStage: stage),
        throwsA(isA<http.ClientException>()),
      );
      expect(count, calls, reason: path);
    }

    await check('/default', 2);
    await check('/off,{"retry":0}', 1);
    await check('/configured,{"retry":1}', 2);
    await check('/post,{"method":"POST"}', 1);
    await check('/head,{"method":"HEAD"}', 2);
    await check('/script', 1, stage: null);
    await check('/body', 1);
  });

  test('请求超时实际发出取消信号，迟到的响应体不再被读取', () async {
    var aborted = false;
    var cancelled = false;
    final pending = Completer<http.StreamedResponse>();
    final mock = MockClient.streaming((request, stream) async {
      await stream.drain<void>();
      if (request case http.Abortable(:final abortTrigger?)) {
        unawaited(abortTrigger.then((_) => aborted = true));
      }
      return pending.future;
    });
    addTearDown(mock.close);
    final client = LegadoHttpClient(client: mock);
    addTearDown(client.close);
    await expectLater(
      client.send(
        const LegadoRequestSpec(url: 'https://books.example.test/slow'),
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(isA<TimeoutException>()),
    );
    final body = StreamController<List<int>>(onCancel: () => cancelled = true);
    addTearDown(body.close);
    pending.complete(http.StreamedResponse(body.stream, 200));
    await Future<void>.delayed(Duration.zero);
    expect(aborted, isTrue);
    expect(cancelled, isTrue);
  });

  test('POST 同路径转 GET 合法，允许后续同源跳转，最终 HTTP 错误正常上报', () async {
    final calls = <String>[];
    final base = await _serve((request, _) {
      calls.add('${request.method} ${request.uri.path}');
      if (request.method == 'POST') {
        _redirect(request, 302, '/start');
      } else if (request.uri.path == '/start') {
        _redirect(request, 301, '/later');
      } else {
        request.response.statusCode = 429;
      }
    });
    await expectLater(
      _client().send(
        LegadoRequestSpec(url: '$base/start', method: 'POST'),
        source: _source(base),
        bookStage: '发现',
      ),
      _statusError(429, '请求过于频繁'),
    );
    expect(calls, ['POST /start', 'GET /start', 'GET /later']);
  });

  test('POST 首跳和续跳都检查来源，跨端口的目标收不到请求，独立 GET 仍能跳站', () async {
    final received = <String>[];
    final other = await _serve((request, _) {
      received.add(request.uri.path);
      request.response.write('public');
    });
    final base = await _serve((request, _) {
      if (request.uri.path == '/indirect') {
        _redirect(request, 302, '/second');
      } else {
        _redirect(request, 303, '$other/target');
      }
    });
    final client = _client();
    final source = _source(base);
    for (final path in ['direct', 'indirect']) {
      await expectLater(
        client.send(
          LegadoRequestSpec(
            url: '$base/$path',
            method: 'POST',
            body: 'q=test',
            headers: const {'X-Source-Option': 'local-only'},
          ),
          source: source,
          bookStage: '搜索',
        ),
        _statusError(303, '跨站跳转'),
      );
    }
    expect(received, isEmpty);
    final result = await client.send(
      LegadoRequestSpec(url: '$base/public'),
      source: source,
      bookStage: '搜索',
    );
    expect(result.body, 'public');
    expect(result.url, '$other/target');
    expect(received, ['/target']);
  });

  test('POST 跳转无地址、循环、过多或需要重放表单时不返回空搜索结果', () async {
    final paths = <String>[];
    final base = await _serve((request, _) {
      final path = request.uri.path;
      paths.add(path);
      switch (path) {
        case '/missing':
          request.response.statusCode = 302;
        case '/loop':
          _redirect(request, 302, '/loop');
        case '/repeat':
          _redirect(request, 307, '/unwanted');
        default:
          final n = int.parse(request.uri.pathSegments.last);
          _redirect(request, 302, '/chain/${n + 1}');
      }
    });
    final client = _client();
    Future<LegadoHttpResponse> post(String path) => client.send(
      LegadoRequestSpec(url: '$base/$path', method: 'POST'),
      bookStage: '搜索',
    );
    await expectLater(post('missing'), _statusError(302, '缺少跳转地址'));
    await expectLater(post('loop'), _statusError(302, '循环跳转'));
    await expectLater(post('repeat'), _statusError(307, '无法自动完成'));
    await expectLater(post('chain/0'), _statusError(302, '超过 5 次'));
    expect(paths, [
      '/missing',
      '/loop',
      '/loop',
      '/repeat',
      for (var i = 0; i <= 5; i++) '/chain/$i',
    ]);
  });

  test('WebView 有渲染结果时允许未知状态，明确失败码和无结果的未知状态仍报错', () async {
    var status = 0;
    var rendered = '<article>Book</article>';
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
        }) async =>
            LegadoWebViewResult(url: url!, html: rendered, statusCode: status);
    final client = _client();
    const base = 'https://webview.example.test';
    Future<LegadoHttpResponse> fetch() => client.send(
      const LegadoRequestSpec(url: base, useWebView: true),
      source: _source(base),
      bookStage: '正文',
    );
    expect((await fetch()).body, rendered);
    status = 403;
    await expectLater(fetch(), _statusError(403, '拒绝访问'));
    status = 0;
    rendered = '';
    await expectLater(fetch(), _statusError(0, '未取得有效响应'));
  });
}
