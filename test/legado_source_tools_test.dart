import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_source_debug_page.dart';
import 'package:fqapp/pages/legado_source_manager_page.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_source_editor.dart';
import 'package:fqapp/services/legado_source_probe.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_webview_client.dart';
import 'package:fqapp/widgets/legado_check_settings.dart';

const _source = LegadoBookSource(
  bookSourceName: 'B 站',
  bookSourceUrl: 'https://book.test',
  searchUrl: '/search?q={{key}}',
  ruleSearch: LegadoSearchRule(bookList: 'a', name: 'text', bookUrl: 'href'),
  ruleBookInfo: LegadoBookInfoRule(name: 'h1@text', tocUrl: '.toc@href'),
  ruleToc: LegadoTocRule(
    chapterList: '.chapter a',
    chapterName: 'text',
    chapterUrl: 'href',
  ),
  ruleContent: LegadoContentRule(content: 'main@text'),
);
final _other = _source.copyWith(
  bookSourceName: 'A 站',
  bookSourceUrl: 'https://other.test',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });

  test('完整表单与 JSON 切换保持扩展字段，错误类型和本地元数据不可写入', () {
    final raw = jsonEncode({
      ..._source.toJson(),
      'extension': {'x': 23},
      'ruleContent': {'content': 'main', 'subContent': 'small', 'x': true},
    });
    final draft = LegadoSourceDraft.parse(raw);
    draft.set('正文', 'content', '#article');
    draft.set('目录', 'chapterUrl', 'data-url');
    draft.set('搜索', 'searchUrl', '/find');
    draft.set('基本', 'weight', '123');
    final source = LegadoSourceDraft.parse(draft.pretty()).source();
    expect(source.weight, 123);
    expect(source.ruleContent!.content, '#article');
    expect(source.ruleContent!.toJson()['subContent'], 'small');
    expect(source.ruleContent!.toJson()['x'], true);
    expect(source.ruleToc!.chapterUrl, 'data-url');
    expect(source.searchUrl, '/find');
    expect(source.toJson()['extension'], {'x': 23});
    for (final invalid in [
      '[]',
      '{',
      '{"_fqVariantName":"冒用"}',
      '{"ruleSearch":[]}',
      '{"weight":"abc"}',
      '{"enabled":0}',
      '{"ruleContent":{"content":[]}}',
      '{}',
    ]) {
      expect(
        () => LegadoSourceDraft.parse(invalid).source(),
        throwsFormatException,
      );
    }
  });

  test('编辑保留旧键，复制与改地址另存，发现开关不影响总开关，阅读器索引按快照更新', () async {
    final variant = _source.copyWith(bookSourceName: '副源', variantName: '副源');
    await store.upsertAll([_source, variant]);
    final id = LegadoBookItem(
      sourceUrl: variant.sourceId,
      sourceName: '副源',
      bookUrl: '/1',
      name: '一',
    ).scopedBookId;
    expect(store.findForBook('other:123'), isNull);
    expect(store.findForBook('legado:invalid'), isNull);
    expect(store.findForBook(id), same(variant));
    await store.saveEdited(
      _source.copyWith(bookSourceName: '编辑后'),
      original: variant,
    );
    final edited = store.findForBook(id)!;
    expect(edited.bookSourceName, '编辑后');
    expect(edited.sourceKey, variant.sourceKey);
    await store.setExploreEnabled(edited.sourceId, false);
    expect(store.findForBook(id)!.enabledExplore, isFalse);
    expect(store.findForBook(id)!.enabled, isTrue);
    await expectLater(store.saveEdited(_source), throwsFormatException);
    await expectLater(
      store.saveEdited(edited, original: edited),
      throwsStateError,
    );
    await store.saveEdited(_other, original: _source);
    expect(store.sources, hasLength(3));
    expect(store.findByUrl(_source.sourceId), same(_source));
    await store.remove(variant.sourceId);
    expect(store.findForBook(id), isNull);
  });

  test('调试经过搜索、详情、目录、正文，失败标记只在复测到该阶段后移除', () async {
    final requests = <String>[];
    final log = <String>[];
    var broken = true;
    final client = MockClient((req) async {
      requests.add(req.url.path);
      final html = switch (req.url.path) {
        '/search' => '<a href="/detail">山海</a>',
        '/detail' => '<h1>山海</h1><a class="toc" href="/list">目录</a>',
        '/list' => '<div class="chapter"><a href="/chapter">第一章</a></div>',
        '/chapter' => broken ? '<main></main>' : '<main>山高水长。</main>',
        _ => throw StateError('意外请求 ${req.url}'),
      };
      return http.Response.bytes(utf8.encode(html), 200);
    });
    addTearDown(client.close);
    await store.upsertAll([_source]);
    Future<LegadoSourceCheckResult> run(LegadoCheckOptions options) async {
      final current = store.sources.single;
      final probe = LegadoSourceProbe(
        service: LegadoBookService(client: client),
      );
      final result = await probe.run(
        current,
        options,
        onLog: (stage, message, ok) => log.add('$stage $message'),
      );
      await store.recordCheckResult(result, checked: current);
      return result;
    }

    final failed = await run(const LegadoCheckOptions());
    expect(failed.ok, isFalse);
    expect(failed.stage, '搜索正文');
    expect(requests, ['/search', '/detail', '/list', '/chapter']);
    expect(store.sources.single.groups, contains('搜索正文失效'));
    expect(store.sources.single.enabled, isTrue);
    expect((await run(LegadoCheckOptions.quick)).ok, isTrue);
    expect(store.sources.single.groups, contains('搜索正文失效'));
    broken = false;
    expect((await run(const LegadoCheckOptions())).ok, isTrue);
    expect(store.sources.single.groups, isEmpty);
    expect(log.last, contains('山高水长。'));
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('调试显示当前步骤和失败阶段，筛选失败不丢日志，清空后保留输入', (tester) async {
    final pending = Completer<http.Response>();
    final paths = <String>[];
    await tester.pumpWidget(
      const MaterialApp(home: LegadoSourceDebugPage(source: _source)),
    );
    await tester.enterText(find.byType(TextField), '山河');
    await tester.pumpAndSettle();
    final start = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '开始调试'),
    );
    http.runWithClient(
      start.onPressed!,
      () => MockClient((request) async {
        final path = request.url.path;
        paths.add(path);
        if (path == '/search') {
          return http.Response.bytes(
            utf8.encode('<a href="/detail">山河</a>'),
            200,
          );
        }
        return pending.future;
      }),
    );
    await tester.pump();
    await tester.pump();
    expect(paths, ['/search', '/detail']);
    expect(find.text('正在调试 · 搜索详情'), findsOneWidget);
    pending.complete(http.Response.bytes(utf8.encode('<h1>山河</h1>'), 200));
    await tester.pumpAndSettle();
    expect(find.textContaining('搜索目录失败 ·'), findsOneWidget);
    expect(find.textContaining('通过 · 搜索详情'), findsOneWidget);
    await tap(tester, find.text('只看失败'));
    expect(find.textContaining('通过 · 搜索详情'), findsNothing);
    expect(find.textContaining('失败 · 搜索目录'), findsOneWidget);
    await tap(tester, find.text('只看失败'));
    expect(find.textContaining('通过 · 搜索详情'), findsOneWidget);
    await tap(tester, find.byTooltip('清空调试结果'));
    expect(find.textContaining('失败 · 搜索目录'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '山河',
    );
  });

  test('超时明确归属具体步骤，无成功误报', () async {
    final pending = Completer<http.Response>();
    final client = MockClient((_) => pending.future);
    addTearDown(client.close);
    final result =
        await LegadoSourceProbe(service: LegadoBookService(client: client)).run(
          _source,
          const LegadoCheckOptions(timeout: Duration(milliseconds: 50)),
        );
    expect(result.ok, isFalse);
    expect(result.stage, '搜索');
    expect(result.message, contains('超时'));
    expect(result.issue, LegadoCheckIssue.network);
    expect(result.canRetry, isTrue);
    expect(result.failed, isFalse);
    expect(result.failedGroups, isEmpty);
    pending.complete(http.Response.bytes(utf8.encode('<a>迟到</a>'), 200));
  });

  test('校验优先合法书源词，调试可手填；调试指令不能成为默认关键词', () async {
    LegadoBookSource withKey(String key) => _source.copyWith(
      ruleSearch: LegadoSearchRule(
        bookList: 'a',
        name: 'text',
        checkKeyWord: key,
      ),
    );
    for (final key in ['HTTPS://book.test', '新书::/hot', '++toc', '--read']) {
      expect(withKey(key).checkKeyword('  山海 '), '山海');
      expect(withKey(key).checkKeyword(''), '我的');
    }
    final source = withKey('  远山  ');
    final words = <String?>[];
    const options = LegadoCheckOptions(
      steps: {LegadoCheckStep.search},
      keyword: '南风',
    );
    await http.runWithClient(
      () async {
        await LegadoSourceProbe().run(source, options);
        await LegadoSourceProbe().run(source, options, interactive: true);
      },
      () => MockClient((request) async {
        words.add(request.url.queryParameters['q']);
        return http.Response('<a>Title</a>', 200);
      }),
    );
    expect(words, ['远山', '南风']);
  });

  test('首页拒绝访问仍然可达，搜索端口和路径按书源设置保留', () async {
    final requests = <String>[];
    final source = _source.copyWith(
      bookSourceUrl: 'https://book.test:9443/index',
    );
    final result = await http.runWithClient(
      () => LegadoSourceProbe().run(
        source,
        const LegadoCheckOptions(
          steps: {LegadoCheckStep.domain, LegadoCheckStep.search},
        ),
      ),
      () => MockClient((request) async {
        requests.add(
          '${request.method} ${request.url.origin}${request.url.path}',
        );
        return request.method == 'HEAD'
            ? http.Response('', 403)
            : http.Response('<a>Title</a>', 200);
      }),
    );
    expect(requests, [
      'HEAD https://book.test:9443',
      'GET https://book.test:9443/search',
    ]);
    expect(result.ok, isTrue);
    expect(result.failedGroups, isEmpty);
  });

  test('站点异常、证书错误和需要登录都保留旧分组、实际耗时与启用状态', () async {
    final original = _source.copyWith(bookSourceGroup: '手动,搜索失效');
    await store.upsertAll([original]);
    for (final code in [401, 403, 404, 429, 503, 0]) {
      final source = store.sources.single;
      final result = await http.runWithClient(
        () => LegadoSourceProbe().run(source, const LegadoCheckOptions()),
        () => MockClient((_) async {
          if (code == 0) throw const HandshakeException('certificate error');
          return http.Response('not available', code);
        }),
      );
      expect(
        result.issue,
        code == 401 ? LegadoCheckIssue.verification : LegadoCheckIssue.network,
      );
      expect(result.message, contains(code == 0 ? '证书' : 'HTTP $code'));
      expect(result.canRetry, isTrue);
      expect(result.failed, isFalse);
      expect(result.checkedGroups, isEmpty);
      expect(result.failedGroups, isEmpty);
      expect(await store.recordCheckResult(result, checked: source), isTrue);
      expect(await store.disableFailedSources(), 0);
      expect(store.sources.single.groups, original.groups);
      expect(store.sources.single.respondTime, result.elapsedMs);
      expect(store.sources.single.enabled, isTrue);
    }
  });

  test('批量校验不弹 WebView，调试取消也不会覆盖原结果', () async {
    final source = _source.copyWith(
      searchUrl: '/search?q={{key}},{"webView":true}',
    );
    await store.upsertAll([source]);
    var calls = 0;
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
        }) async {
          calls++;
          throw const LegadoWebViewUnavailableException(
            '用户取消了验证',
            cancelled: true,
          );
        };
    final pending = await LegadoSourceProbe().run(
      source,
      const LegadoCheckOptions(),
    );
    expect(calls, 0);
    expect(pending.issue, LegadoCheckIssue.verification);
    expect(pending.message, contains('调试页'));
    expect(await store.recordCheckResult(pending, checked: source), isTrue);
    final current = store.sources.single;
    final stopped = await LegadoSourceProbe().run(
      current,
      const LegadoCheckOptions(),
      interactive: true,
    );
    expect(calls, 1);
    expect(stopped.issue, LegadoCheckIssue.cancelled);
    expect(stopped.canRetry, isFalse);
    expect(await store.recordCheckResult(stopped, checked: current), isFalse);
    expect(store.checkResultOf(source.sourceId), same(pending));
    expect(await store.disableFailedSources(), 0);
  });

  test('搜索目录无结果但发现请求受限，保留两个阶段并等待用户重试', () async {
    final result = await http.runWithClient(
      () => LegadoSourceProbe().run(
        _source.copyWith(exploreUrl: '新书::/new'),
        const LegadoCheckOptions(
          steps: {
            LegadoCheckStep.search,
            LegadoCheckStep.explore,
            LegadoCheckStep.toc,
          },
        ),
      ),
      () => MockClient(
        (request) async => switch (request.url.path) {
          '/search' => http.Response('<a href="/book">Title</a>', 200),
          '/book' => http.Response('<p>empty</p>', 200),
          '/new' => http.Response('unavailable', 429),
          _ => throw StateError('意外请求'),
        },
      ),
    );
    expect(result.stage, '搜索目录、发现');
    expect(result.issue, LegadoCheckIssue.network);
    expect(result.message, contains('HTTP 429'));
    expect(result.failedGroups, isEmpty);
  });

  test('批量校验限制并发，保存步骤和超时设置，越界不落盘', () async {
    const options = LegadoCheckOptions(
      steps: {LegadoCheckStep.toc},
      concurrency: 2,
      timeout: Duration(seconds: 5),
      keyword: '山海',
      markGroups: false,
    );
    await options.save();
    await expectLater(
      const LegadoCheckOptions(concurrency: 0).save(),
      throwsFormatException,
    );
    await expectLater(
      const LegadoCheckOptions(steps: {}).save(),
      throwsFormatException,
    );
    final loaded = await LegadoCheckOptions.load();
    expect(loaded.steps, options.steps);
    expect(loaded.timeout, options.timeout);
    expect(loaded.keyword, '山海');
    expect(loaded.concurrency, 2);
    expect(loaded.markGroups, isFalse);
    final gate = Completer<void>();
    final started = <String>[];
    final done = <String>[];
    final job = LegadoCheckBatch().run(
      [_source, _other, _source.copyWith(bookSourceUrl: 'third')],
      loaded,
      validator: (source) async {
        started.add(source.sourceId);
        await gate.future;
        return LegadoSourceCheckResult(
          sourceUrl: source.sourceId,
          ok: true,
          elapsedMs: 1,
        );
      },
      onResult: (s, _) => done.add(s.sourceId),
    );
    await Future<void>.delayed(Duration.zero);
    expect(started, [_source.sourceId, _other.sourceId]);
    gate.complete();
    await job;
    expect(done, hasLength(3));
    expect(started.last, 'third');
  });

  testWidgets('管理页创建书源，拒绝损坏 JSON 后可修复，复制另存并调试', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LegadoSourceManagerPage()));
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('导入书源'));
    await tap(tester, find.text('新建书源'));
    await tap(tester, find.text('JSON'));
    final field = find.byKey(const ValueKey('source-json'));
    await tester.enterText(field, '{');
    await tap(tester, find.text('保存'));
    expect(store.sources, isEmpty);
    expect(find.textContaining('格式错误'), findsOneWidget);
    await tester.enterText(field, jsonEncode(_source.toJson()));
    await tap(tester, find.text('保存'));
    expect(store.sources.single.sourceId, _source.sourceId);
    await tap(tester, find.byTooltip('书源操作'));
    await tap(tester, find.text('复制书源'));
    await tap(tester, find.byTooltip('调试书源'));
    expect(find.text('开始调试'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('保存'));
    expect(store.sources.map((s) => s.sourceId), [
      _source.sourceId,
      'https://book.test#copy',
    ]);
  });

  testWidgets('排序只改变视图，发现开关独立可切换', (tester) async {
    await store.upsertAll([_source, _other]);
    await tester.pumpWidget(const MaterialApp(home: LegadoSourceManagerPage()));
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('更多操作'));
    await tap(tester, find.text('书源排序'));
    await tap(tester, find.text('书源名称'));
    expect(
      tester.getTopLeft(find.text('A 站')).dy,
      lessThan(tester.getTopLeft(find.text('B 站')).dy),
    );
    expect(store.sources.first, same(_source));
    await tap(tester, find.byTooltip('书源操作').first);
    await tap(tester, find.text('关闭发现'));
    expect(store.sources.last.enabledExplore, isFalse);
    expect(store.sources.last.enabled, isTrue);
  });

  testWidgets('深色窄屏大字号下保存校验设置，表单与 JSON 双向切换', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(1.45)),
          child: child!,
        ),
        home: const LegadoSourceManagerPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('更多操作'));
    await tap(tester, find.text('校验设置'));
    final fields = find.descendant(
      of: find.byType(LegadoCheckSettings),
      matching: find.byType(TextFormField),
    );
    // Floating labels must not overlap the preceding helper text.
    for (var i = 1; i < 3; i++) {
      final previous = tester.getRect(fields.at(i - 1));
      final next = tester.getRect(fields.at(i));
      expect(next.top - previous.bottom, greaterThanOrEqualTo(12));
    }
    await tester.ensureVisible(fields.at(1));
    await tester.enterText(fields.at(1), '3');
    await tap(tester, find.text('保存'));
    expect((await LegadoCheckOptions.load()).concurrency, 3);
    await tap(tester, find.byTooltip('导入书源'));
    await tap(tester, find.text('新建书源'));
    await tester.enterText(
      find.byKey(const ValueKey('source-基本-bookSourceName')),
      '草稿',
    );
    await tap(tester, find.text('JSON'));
    final field = find.byKey(const ValueKey('source-json'));
    expect(tester.widget<TextField>(field).controller!.text, contains('草稿'));
    await tester.enterText(field, jsonEncode(_source.toJson()));
    await tap(tester, find.text('基本'));
    expect(find.text('B 站'), findsOneWidget);
    expect(store.sources, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
