import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_source_probe.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('排队中的详情回退', () {
    const source = LegadoBookSource(
      bookSourceName: '同源队列',
      bookSourceUrl: 'https://queued.example.test',
      searchUrl: '/search,{"webView":true}',
      ruleSearch: LegadoSearchRule(bookList: 'li', name: 'text'),
      ruleBookInfo: LegadoBookInfoRule(
        init:
            '@js:source.setVariable("queued");\n'
            'return java.webView(null,"/detail",null)',
        name: 'h1@text',
      ),
    );
    final store = LegadoSourceStore.instance;
    late Completer<void> response;
    late Completer<void> release;
    late Future<void> owner;
    late List<String> requests;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      store.resetForTest();
      response = Completer<void>();
      release = Completer<void>();
      requests = [];
      owner = LegadoBookService.withSession(source, () => release.future);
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
            final path = Uri.parse(url!).path;
            requests.add(path);
            if (path == '/search') response.complete();
            return LegadoWebViewResult(
              url: url,
              html: path == '/search' ? '<p>empty</p>' : '<h1>One</h1>',
            );
          };
    });

    Future<void> waitForQueue() async {
      await response.future.timeout(const Duration(seconds: 5));
      // Drain the completed response and selector's microtasks.
      await Future<void>.delayed(Duration.zero);
      expect(requests, ['/search']);
    }

    tearDown(() async {
      if (!release.isCompleted) release.complete();
      await owner;
      await LegadoBookService.withSession(source, () async {});
      LegadoWebViewClient.debugHandler = null;
      store.resetForTest();
    });

    test('正常释放同源会话后才运行详情脚本并保存命中结果', () async {
      final service = LegadoBookService();
      addTearDown(service.close);
      final search = service.search(source, 'One');
      await waitForQueue();
      release.complete();
      final results = await search;
      expect(requests, ['/search', '/detail']);
      expect(results.single.name, 'One');
      expect(await store.getSourceVariable(source.sourceKey), 'queued');
    });

    test('取消聚合搜索立即释放名额，等候的脚本不再打开 WebView', () async {
      final service = AggregatedNovelSearchService(
        maxConcurrentSources: 1,
        legadoCatalogLoader: () async => [source],
      );
      final token = AggregatedNovelSearchCancellation();
      final search = service.search(
        'One',
        legadoOnly: true,
        cancellation: token,
      );
      await waitForQueue();
      expect(service.activeProviderRequests, 1);
      token.cancel();
      expect((await search).entries, isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(service.activeProviderRequests, 0);
      release.complete();
      await LegadoBookService.withSession(source, () async {});
      expect(requests, ['/search']);
      expect(await store.getSourceVariable(source.sourceKey), isEmpty);
    });

    test('调试停止后即使会话继续可用也不运行旧脚本', () async {
      final probe = LegadoSourceProbe();
      final check = probe.run(
        source,
        LegadoCheckOptions.quick,
        interactive: true,
      );
      await waitForQueue();
      probe.close();
      expect((await check).issue, LegadoCheckIssue.cancelled);
      release.complete();
      await LegadoBookService.withSession(source, () async {});
      expect(requests, ['/search']);
      expect(await store.getSourceVariable(source.sourceKey), isEmpty);
    });

    test('单独清除会话后，已取得的响应不能启动新脚本', () async {
      final service = LegadoBookService();
      addTearDown(service.close);
      final search = service.search(source, 'One');
      await waitForQueue();
      await store.clearSourceSession(source.sourceKey);
      release.complete();
      await expectLater(
        search,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('登录状态已清除'),
          ),
        ),
      );
      expect(requests, ['/search']);
      expect(await store.getSourceVariable(source.sourceKey), isEmpty);
    });
  });
}
