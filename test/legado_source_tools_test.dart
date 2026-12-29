import 'dart:async';
import 'dart:convert';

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
    pending.complete(http.Response.bytes(utf8.encode('<a>迟到</a>'), 200));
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
