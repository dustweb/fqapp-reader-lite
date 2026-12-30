import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_webview_client.dart';

const _spec = LegadoRequestSpec(url: 'https://books.example.test/search');

class _ConnectionProbe extends HttpOverrides {
  _ConnectionProbe(this.configured);

  final Duration? configured;
  late final HttpClient client;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    client = super.createHttpClient(context)..connectionTimeout = configured;
    return client;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('原生客户端仅对连接设置 15 秒上限，并保留平台更短的连接时限', () {
    for (final preset in [null, const Duration(seconds: 5)]) {
      final probe = _ConnectionProbe(preset);
      final client = HttpOverrides.runWithHttpOverrides(
        () => LegadoHttpClient(),
        probe,
      );
      addTearDown(client.close);
      expect(
        probe.client.connectionTimeout,
        preset ?? const Duration(seconds: 15),
      );
    }
  });

  test('普通请求允许已连接的慢站在 21 秒后返回搜索响应', () {
    fakeAsync((time) {
      final mock = MockClient((_) async {
        await Future<void>.delayed(const Duration(seconds: 21));
        return http.Response('ok', 200);
      });
      final client = http.runWithClient(() => LegadoHttpClient(), () => mock);
      String? result;
      client.send(_spec, bookStage: '搜索').then((r) => result = r.body);
      time.elapse(const Duration(seconds: 20));
      expect(result, isNull);
      time.elapse(const Duration(seconds: 1));
      expect(result, 'ok');
      client.close();
    });
  });

  test('设置重试后跳转仍共用时限，只有实际重试才重置计时', () async {
    final paths = <String>[];
    final mock = MockClient((request) async {
      paths.add(request.url.path);
      if (paths.length == 1) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return http.Response('', 302, headers: {'location': '/book'});
      }
      if (paths.length == 2) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return http.Response('late', 200);
      }
      return http.Response('retried', 200);
    });
    addTearDown(mock.close);
    final client = LegadoHttpClient(client: mock);
    addTearDown(client.close);
    final result = await client.send(
      LegadoRequestSpec(url: _spec.url, retry: 1),
      timeout: const Duration(milliseconds: 650),
      bookStage: '搜索',
    );
    expect(paths, ['/search', '/book', '/book']);
    expect(result.body, 'retried');
  });

  test('取消内置书源搜索会中断 HTTP，让下次前台 WebView 搜索立即获得名额', () async {
    SharedPreferences.setMockInitialValues({});
    const source = LegadoBookSource(
      bookSourceName: '慢站',
      bookSourceUrl: 'https://books.example.test',
      searchUrl: '/search?q={{key}}',
      ruleSearch: LegadoSearchRule(
        bookList: r'$.rows',
        name: r'$.name',
        bookUrl: r'$.url',
      ),
    );
    final started = Completer<void>();
    final aborted = Completer<void>();
    final mock = MockClient.streaming((request, stream) async {
      await stream.drain<void>();
      started.complete();
      await (request as http.Abortable).abortTrigger!;
      aborted.complete();
      throw http.RequestAbortedException(request.url);
    });
    addTearDown(mock.close);
    addTearDown(() => LegadoWebViewClient.debugHandler = null);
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
        }) async => LegadoWebViewResult(
          url: url!,
          html: '{"rows":[{"name":"新书","url":"/book"}]}',
        );
    await http.runWithClient(() async {
      var selected = source;
      final service = AggregatedNovelSearchService(
        maxConcurrentSources: 1,
        legadoCatalogLoader: () async => [selected],
      );
      final cancellation = AggregatedNovelSearchCancellation();
      final first = service.search(
        '旧书',
        legadoOnly: true,
        cancellation: cancellation,
      );
      const limit = Duration(seconds: 3);
      await started.future.timeout(limit);
      expect(service.activeProviderRequests, 1);
      cancellation.cancel();
      selected = source.copyWith(
        searchUrl: '/search?q={{key}},{"webView":true}',
      );
      final next = service.search('新书', legadoOnly: true);
      expect((await first).entries, isEmpty);
      await aborted.future.timeout(limit);
      final result = await next.timeout(limit);
      expect(result.failures, isEmpty);
      expect(result.entries.single.title, '新书');
      expect(service.activeProviderRequests, 0);
      expect(service.queuedProviderRequests, 0);
    }, () => mock);
  });

  for (final seconds in [60, 4]) {
    test('响应头和响应体共享 $seconds 秒预算，超时中断读取', () {
      fakeAsync((time) {
        var aborted = false;
        final body = StreamController<List<int>>();
        final mock = MockClient.streaming((request, stream) async {
          await stream.drain<void>();
          final signal = (request as http.Abortable).abortTrigger!;
          unawaited(signal.then((_) => aborted = true));
          await Future<void>.delayed(const Duration(seconds: 2));
          return http.StreamedResponse(body.stream, 200);
        });
        final client = LegadoHttpClient(client: mock);
        final result = seconds == 60
            ? client.send(_spec, bookStage: '搜索')
            : client.send(_spec, timeout: Duration(seconds: seconds));
        Object? failure;
        result.then<void>(
          (_) => fail('超时不应成功'),
          onError: (Object error) {
            failure = error;
          },
        );
        time.elapse(Duration(seconds: seconds - 1));
        expect(body.hasListener, isTrue);
        expect(failure, isNull);
        time.elapse(const Duration(seconds: 1));
        expect(failure, isA<TimeoutException>());
        expect(aborted, isTrue);
        unawaited(body.close());
        time.flushMicrotasks();
        client.close();
        mock.close();
      });
    });
  }

  test('聚合搜索中仅 Legado 使用较长默认时限，显式短时限仍然有效', () {
    const source = LegadoBookSource(
      bookSourceName: '慢站',
      bookSourceUrl: 'https://books.example.test',
      searchUrl: '/search',
      ruleSearch: LegadoSearchRule(bookList: 'li'),
    );
    for (final timeout in [null, const Duration(seconds: 3)]) {
      fakeAsync((time) {
        final service = AggregatedNovelSearchService(
          sourceTimeout: timeout,
          maxConcurrentSources: 2,
          pluginCatalogLoader: () async => const [],
          legadoCatalogLoader: () async => const [source],
          shuqiSearchLoader: (_) async {
            await Future<void>.delayed(const Duration(seconds: 21));
            return {'data': []};
          },
          legadoSearchLoader: (source, query) async {
            await Future<void>.delayed(const Duration(seconds: 21));
            return [
              LegadoBookItem(
                sourceName: source.bookSourceName,
                sourceUrl: source.sourceId,
                name: query,
                bookUrl: '${source.bookSourceUrl}/book',
              ),
            ];
          },
        );
        AggregatedNovelSearchResponse? result;
        service.search('测试').then((r) => result = r);
        time.elapse(const Duration(seconds: 4));
        if (timeout == null) {
          expect(result, isNull);
        } else {
          expect(result!.failures, hasLength(2));
          expect(result!.entries, isEmpty);
        }
        time.elapse(const Duration(seconds: 18));
        if (timeout == null) {
          expect(result!.entries.single.legadoBook!.name, '测试');
          expect(
            result!.failures.single.target!.provider,
            NovelSearchProvider.shuqi,
          );
        }
        expect(service.activeProviderRequests, 0);
      });
    }
  });
}
