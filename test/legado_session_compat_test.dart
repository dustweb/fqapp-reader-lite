import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:js_interpreter/js_interpreter.dart' show JSInterpreter;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

class _LocalHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

Future<LegadoBookSource> _serve(
  FutureOr<void> Function(HttpRequest) handle,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    await request.drain<void>();
    await handle(request);
    await request.response.close();
  });
  return LegadoBookSource(
    bookSourceUrl: 'http://127.0.0.1:${server.port}',
    bookSourceName: '本地示例',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  late LegadoHttpClient client;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
    client = HttpOverrides.runWithHttpOverrides(
      () => LegadoHttpClient(),
      _LocalHttp(),
    );
  });

  tearDown(() {
    client.close();
    store.resetForTest();
    LegadoWebViewClient.debugHandler = null;
  });

  test('同源跳转逐项应用过期、续期和删除，重读时保留等号及旧格式记录', () async {
    final received = <String?>[];
    final source = await _serve((request) {
      received.add(request.headers.value('Cookie'));
      if (request.uri.path == '/first') {
        request.response.statusCode = 302;
        request.response.headers
          ..set('Location', './second')
          ..add('Set-Cookie', 'old=gone; Expires=Thu, 01 Jan 1970 00:00:00 GMT')
          ..add(
            'Set-Cookie',
            'mode=long; Max-Age=300; Expires=Thu, 01 Jan 1970 00:00:00 GMT',
          )
          ..add('Set-Cookie', 'small=gone; max-age=0; Path=/')
          ..add('Set-Cookie', 'badDate=ok; Expires=wrong')
          ..add('Set-Cookie', 'page=a=b; Path=/');
      }
    });
    final key = source.sourceKey;
    SharedPreferences.setMockInitialValues({
      'fq_legado_cookies_v1_$key': '{"old":"a","small":"b","lang":"zh"}',
    });
    await client.send(
      LegadoRequestSpec(url: '${source.bookSourceUrl}/first'),
      source: source,
      bookStage: '目录',
    );
    expect(received.first, 'old=a; small=b; lang=zh');
    const kept = 'lang=zh; mode=long; badDate=ok; page=a=b';
    expect(received.last, kept);
    store.resetForTest();
    await store.hydrateSourceSession(key);
    expect(store.getCookieHeaderSync(key), kept);
    await store.applySetCookies(key, ['mode=last; Max-Age=-1']);
    expect(store.getCookieHeaderSync(key, key: 'mode'), isEmpty);
  });

  test('WebView 回传相同值不能延长有效期，重新加载与脚本同步读取均剔除过期项', () async {
    const key = 'demo';
    await store.applySetCookies(key, ['view=wide; Max-Age=1', 'lang=zh']);
    await store.mergeCookiesFromHeader(key, 'view=wide; lang=zh');
    expect(store.getCookieHeaderSync(key, key: 'view'), 'wide');
    await Future<void>.delayed(const Duration(milliseconds: 1050));
    expect(store.getCookieHeaderSync(key), 'lang=zh');
    store.resetForTest();
    expect(await store.getCookieHeader(key), 'lang=zh');
  });

  test('java.connect 跳转沿用同源偏好，跨端口不携带状态并保留最终错误响应', () async {
    final seen = <String?>[];
    final target = await _serve((req) {
      seen.add(req.headers.value('Cookie'));
      req.response.statusCode = 404;
      req.response.headers.add('Set-Cookie', 'lang=en');
      req.response.write('missing');
    });
    final source = await _serve((req) {
      seen.add(req.headers.value('Cookie'));
      final first = req.uri.path == '/one';
      req.response.statusCode = first ? 302 : 307;
      if (first) req.response.headers.add('Set-Cookie', 'lang=zh');
      req.response.headers.set(
        'Location',
        first ? 'two' : '${target.bookSourceUrl}/end',
      );
    });
    final api = HttpOverrides.runWithHttpOverrides(
      () => LegadoBookService(),
      _LocalHttp(),
    );
    addTearDown(api.close);
    final base = source.bookSourceUrl;
    final result = await api.jsEngine.eval(
      'const r = java.connect("$base/one"); return r.code()+"|"+r.body();',
      LegadoJsContext(source: source, baseUrl: base),
    );
    expect(result, '404|missing');
    expect(seen, [null, 'lang=zh', null]);
    expect(await store.getCookieHeader(source.sourceKey), 'lang=zh');
  });

  test('脚本仍可读取无跳转地址的 302、304 和原始 POST 302', () async {
    final source = await _serve((req) {
      req.response.statusCode = int.parse(req.uri.path.substring(1));
      if (req.method == 'POST') req.response.headers.set('Location', '/200');
    });
    for (final (method, code) in [('GET', 302), ('GET', 304), ('POST', 302)]) {
      final response = await client.send(
        LegadoRequestSpec(url: '${source.bookSourceUrl}/$code', method: method),
        source: source,
      );
      expect(response.statusCode, code);
    }
  });

  test('清空后，延迟的 HTTP 和 WebView 响应不再覆盖该源新状态', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final source = await _serve((req) async {
      started.complete();
      await release.future;
      req.response.headers.add('Set-Cookie', 'mode=old');
    });
    final key = source.sourceKey;
    await store.putLoginHeader(key, '{"X-Mode":"wide"}');
    await store.setSourceVariable(key, 'wide');
    final pending = client.send(
      LegadoRequestSpec(url: source.bookSourceUrl),
      source: source,
    );
    await started.future;
    final webPage = Completer<LegadoWebViewResult>();
    final webStarted = Completer<void>();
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
        }) {
          webStarted.complete();
          return webPage.future;
        };
    final web = LegadoWebViewClient.fetch(
      source: source,
      url: source.bookSourceUrl,
    );
    await webStarted.future;
    await store.clearSourceSession(key);
    await store.mergeCookiesFromHeader(key, 'mode=new');
    release.complete();
    webPage.complete(
      LegadoWebViewResult(
        url: source.bookSourceUrl,
        html: 'ok',
        cookieHeader: 'mode=late',
      ),
    );
    expect((await web).cookieHeader, isEmpty);
    await pending;
    store.resetForTest();
    expect(await store.getCookieHeader(key), 'mode=new');
    expect(await store.getLoginHeader(key), isEmpty);
    expect(await store.getSourceVariable(key), isEmpty);
  });

  test('清空后才返回的搜索结果不会再启动登录检查脚本', () async {
    final received = Completer<void>();
    final release = Completer<void>();
    final local = await _serve((req) async {
      received.complete();
      await release.future;
      req.response.write('{"rows":[]}');
    });
    final source = local.copyWith(
      searchUrl: '/search',
      ruleSearch: const LegadoSearchRule(
        bookList: r'$.rows',
        name: r'$.name',
        bookUrl: r'$.url',
      ),
      loginCheckJs: 'source.setVariable("stale"); result',
    );
    final api = HttpOverrides.runWithHttpOverrides(
      () => LegadoBookService(),
      _LocalHttp(),
    );
    addTearDown(api.close);
    final searching = api.search(source, 'book');
    await received.future;
    await store.clearSourceSession(source.sourceKey);
    release.complete();
    await expectLater(
      searching,
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('登录状态已清除'),
        ),
      ),
    );
    expect(await store.getSourceVariable(source.sourceKey), isEmpty);
  });

  test('偏好初始化延迟时，先发起的登录状态写入不能覆盖清空结果', () async {
    final prefs = await SharedPreferences.getInstance();
    final delayed = Completer<SharedPreferences>();
    store.preferencesProviderForTest = () => delayed.future;
    final writing = Future.wait([
      store.putLoginHeader('demo', '{"X-Mode":"old"}'),
      store.setSourceVariable('demo', 'old'),
    ]);
    store.preferencesProviderForTest = null;
    await store.clearSourceSession('demo');
    await store.setSourceVariable('demo', 'new');
    delayed.complete(prefs);
    await writing;
    store.resetForTest();
    expect(await store.getLoginHeader('demo'), isEmpty);
    expect(await store.getSourceVariable('demo'), 'new');
  });

  test('动态页面的回调、注释及字符串中的 return 保留脚本最终表达式', () {
    for (final (script, value) in [
      ('var a = [1,2]; a.map(function(x){return x+1;}).join(",");', '2,3'),
      ('// return\n"章节"', '章节'),
      ('"return"', 'return'),
      ('var x = 1; return x + 1;', '2'),
    ]) {
      expect(
        JSInterpreter()
            .eval(LegadoWebViewClient.scriptForEvaluation(script))
            .toString(),
        value,
      );
    }
  });
}
