import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_download_source.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

import 'support/fakes.dart';

/// 详情页默认 loader 实际请求过的路径，按发生顺序记录。
final _paths = <String>[];

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<http.Response> _handle(http.Request request) async {
  final path = request.url.path;
  _paths.add(path);
  if (path.startsWith('/api/v1/chapters/title-') && path.endsWith('/novel')) {
    final id = request.url.pathSegments[3];
    final code = int.tryParse(id.substring('title-'.length));
    return _json({
      'code': ?code,
      'data': {'content_decrypted': true, 'content': '<p>第一章</p>'},
    });
  }
  if (path == '/api/v1/chapters/empty/novel') {
    return _json({
      'code': 0,
      'data': {'content_decrypted': true, 'content': '<p> </p>'},
    });
  }
  if (path == '/api/v1/chapters/c0/novel') {
    return _json({
      'code': 0,
      'data': {'content_decrypted': true, 'content': '<p>第一章</p><p>下载正文</p>'},
    });
  }
  if (path == '/api/v1/chapters/c1/novel') {
    // 图文源失败时，下载必须保留真实原因，而不是退到旧正文接口。
    return _json({'code': 500, 'message': '正文源不可用'}, status: 500);
  }
  // 旧正文接口的陷阱：HTTP 200 + 空正文正是旧链路“下载完成但 0 章”的来源。
  // 任何一次落到这里都说明下载回退了。
  return _json({
    'code': 200,
    'data': {'content': ''},
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 80 && !done(); i++) {
    await tester.pump();
    // ApiClient 在后台 isolate 里解析正文，这里要让真实异步有机会完成。
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(done(), isTrue, reason: '等待整书下载结束超时');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // 详情页默认 loader 走 ApiClient.instance；在 mock 客户端所在的 Zone 里
    // 先把单例建出来，之后它的请求就都经过 _handle。
    http.runWithClient(() => ApiClient.instance, () => MockClient(_handle));
  });

  tearDown(WholeBookDownload.resetForTest);

  for (final code in [0, 200, 403, 429, 1301008, null]) {
    test('整书下载只在接口明确成功时跳过仅含章名的章节（$code）', () async {
      _paths.clear();
      final id = 'title-$code';
      final chapter = Chapter(itemId: id, title: '第一章', volumeName: '');
      final expected = code == 0 || code == 200
          ? isA<EmptyChapterException>()
          : allOf(isA<ApiException>(), isNot(isA<EmptyChapterException>()));
      await expectLater(loadChapterForDownload(chapter), throwsA(expected));
      expect(_paths, ['/api/v1/chapters/$id/novel']);
    });
  }

  testWidgets('详情页跳过已解密的空正文，点补下载只请求缺章', (tester) async {
    SharedPreferences.setMockInitialValues({});
    _paths.clear();
    final cache = MemoryChapterCache();
    final chapters = [
      Chapter(itemId: 'empty', title: '第一章', volumeName: ''),
      Chapter(itemId: 'c0', title: '第二章', volumeName: ''),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(
          item: _book,
          chapterCache: cache,
          readerStore: MemoryReaderStore(),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [chapters],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail_download_all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
    await _pumpUntil(
      tester,
      () => WholeBookDownload.active?.value.incomplete == true,
    );
    await tester.pumpAndSettle();
    expect(await cache.cachedChapterIds('book'), {'c0'});
    expect(
      _paths,
      unorderedEquals([
        '/api/v1/chapters/empty/novel',
        '/api/v1/chapters/c0/novel',
      ]),
    );
    _paths.clear();
    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看缺失章节（1）'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('retry-missing-text-empty')));
    await _pumpUntil(
      tester,
      () => WholeBookDownload.active?.value.incomplete == true,
    );
    expect(_paths, ['/api/v1/chapters/empty/novel']);
    expect(WholeBookDownload.active!.value.completed, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('整书下载默认 loader 只走图文正文接口，失败也不回退旧正文接口', (tester) async {
    SharedPreferences.setMockInitialValues({});
    _paths.clear();
    final cache = MemoryChapterCache();
    final chapters = [
      for (var i = 0; i < 2; i++)
        Chapter(itemId: 'c$i', title: '第$i章', volumeName: ''),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(
          item: _book,
          chapterCache: cache,
          readerStore: MemoryReaderStore(),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [chapters],
          // chapterLoader 故意不传：这里要覆盖详情页自己的默认 loader。
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail_download_all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
    await _pumpUntil(
      tester,
      () => find.textContaining('缓存未完成').evaluate().isNotEmpty,
    );

    expect(
      _paths,
      unorderedEquals([
        '/api/v1/chapters/c0/novel',
        '/api/v1/chapters/c1/novel',
      ]),
      reason: '默认 loader 必须走 chapterContent 的图文接口',
    );
    expect(
      _paths.where(
        (path) => RegExp(r'^/api/v1/chapters/[^/]+$').hasMatch(path),
      ),
      isEmpty,
      reason: '整书下载不得回退到旧 /api/v1/chapters/{id} 接口',
    );
    // 第 1 章成功，第 2 章的失败保留图文源的真实原因。
    expect(find.textContaining('已保存 1/2 章'), findsOneWidget);
    expect(find.textContaining('正文源不可用'), findsOneWidget);
    final first = await cache.read(bookId: 'book', chapterId: 'c0');
    expect(first, isNotNull);
    expect(ChapterContent.isStructuredCache(first!), isTrue);
    expect(await cache.read(bookId: 'book', chapterId: 'c1'), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

final _book = MediaItem(
  id: 'book',
  title: '测试书',
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: 'book',
);
