import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_source_debug_page.dart';
import 'package:fqapp/services/legado_source_probe.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

const _source = LegadoBookSource(
  bookSourceName: '调试书源',
  bookSourceUrl: 'https://book.test',
  searchUrl: '/search?q={{key}}',
  ruleSearch: LegadoSearchRule(bookList: 'a', name: 'text', bookUrl: 'href'),
  ruleBookInfo: LegadoBookInfoRule(name: 'h1@text'),
);

class _LocalHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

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

  test('域名校验只检查首次 HEAD 响应，搜索仍跟随跳转', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final origin = 'http://127.0.0.1:${server.port}';
    final source = _source.copyWith(bookSourceUrl: '$origin/index');
    final requests = <String>[];
    var status = 302;
    server.listen((request) async {
      requests.add('${request.method} ${request.uri.path}');
      final response = request.response;
      switch (request.uri.path) {
        case '/':
          response.statusCode = status;
          if (status == 302) response.headers.set('location', '/login');
        case '/search':
          response.statusCode = 302;
          response.headers.set('location', '/results');
        case '/results':
          response.write('<a href="/book">Book</a>');
        default:
          response.statusCode = 503;
      }
      await response.close();
    });
    await HttpOverrides.runWithHttpOverrides(() async {
      for (final code in [302, 304]) {
        status = code;
        final result = await LegadoSourceProbe().run(
          source,
          const LegadoCheckOptions(steps: {LegadoCheckStep.domain}),
        );
        expect(result.ok, isTrue);
        expect(result.message, '$origin · HTTP $code');
      }
      final search = await LegadoSourceProbe().run(
        source,
        LegadoCheckOptions.quick,
      );
      expect(search.searchHitCount, 1);
    }, _LocalHttp());
    expect(requests, ['HEAD /', 'HEAD /', 'GET /search', 'GET /results']);
  });

  testWidgets('停止调试中断详情请求，保留搜索日志且不记为失败', (tester) async {
    var aborted = false;
    final client = MockClient.streaming((request, stream) async {
      await stream.drain<void>();
      if (request.url.path == '/search') {
        return http.StreamedResponse(
          Stream.value(utf8.encode('<a href="/book">Book</a>')),
          200,
        );
      }
      await (request as http.Abortable).abortTrigger!;
      aborted = true;
      throw http.RequestAbortedException(request.url);
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(
        const MaterialApp(home: LegadoSourceDebugPage(source: _source)),
      );
      await tester.tap(find.text('开始调试'));
      await tester.pump();
      await tester.pump();
      expect(find.text('正在调试 · 搜索详情'), findsOneWidget);
      await tester.tap(find.text('停止'));
      await tester.pumpAndSettle();
    }, () => client);
    expect(aborted, isTrue);
    expect(find.textContaining('已停止'), findsWidgets);
    expect(find.textContaining('通过 · 搜索'), findsOneWidget);
    expect(find.textContaining('失败'), findsNothing);
    expect(find.text('已取消验证。'), findsNothing);
    expect(find.text('开始调试'), findsOneWidget);
  });

  testWidgets('取消详情 WebView 验证时保留之前的搜索日志', (tester) async {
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
        }) async => throw const LegadoWebViewUnavailableException(
          '用户取消了 WebView 验证抓取',
          cancelled: true,
        );
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(home: LegadoSourceDebugPage(source: _source)),
        );
        await tester.tap(find.text('开始调试'));
        await tester.pumpAndSettle();
      },
      () => MockClient(
        (_) async =>
            http.Response("""<a href='/book,{"webView":true}'>Book</a>""", 200),
      ),
    );
    expect(find.text('已取消验证。'), findsOneWidget);
    expect(find.textContaining('通过 · 搜索'), findsOneWidget);
    expect(find.textContaining('失败'), findsNothing);
    expect(find.text('开始调试'), findsOneWidget);
  });
}
