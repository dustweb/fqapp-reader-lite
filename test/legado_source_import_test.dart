import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/widgets/legado_import_preview.dart';

const _book = LegadoBookSource(
  bookSourceUrl: 'https://book.test/#a',
  bookSourceName: '书站',
  bookSourceGroup: ' 古典 文学；小说,热门；热门，长篇; 短篇 ',
  customOrder: 7,
  enabledExplore: false,
  lastUpdateTime: 22,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() {
    store.resetForTest();
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('预览按状态筛选，全选只影响当前分类，确认保留原顺序和其他分类的勾选', (t) async {
    LegadoBookSource source(String name, int time) => _book.copyWith(
      bookSourceName: name,
      bookSourceUrl: 'https://book.test/$name',
      lastUpdateTime: time,
    );
    await store.upsertAll([source('甲', 2), source('乙', 2), source('丙', 2)]);
    final data = jsonEncode([
      source('甲', 1).toJson(),
      source('乙', 2).toJson(),
      source('丙', 3).toJson(),
      source('丁', 2).toJson(),
    ]);
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    final selection = showLegadoImportPreview(
      t.element(find.byType(Scaffold)),
      read: () async => data,
    );
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      final target = find.text(label);
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    expect(find.text('导入 (2)'), findsOneWidget);
    expect(find.text('较旧 1'), findsOneWidget);
    expect(find.text('更新 1'), findsOneWidget);
    await tap('同版本 1');
    expect(find.text('乙'), findsOneWidget);
    expect(find.text('丁'), findsNothing);
    expect(find.text('其他分类已选 2 个，将一起导入'), findsOneWidget);
    await tap('全选当前');
    expect(find.text('导入 (3)'), findsOneWidget);
    await tap('新增 1');
    await tap('全选当前');
    await tap('全部 4');
    expect(find.text('全选'), findsOneWidget);
    expect(find.textContaining('其他分类已选'), findsNothing);
    await tap('同版本 1');
    await tap('导入 (2)');
    final result = (await selection)!;
    expect(result.rows.map((row) => row.incoming.bookSourceName), ['乙', '丙']);
    expect(store.sources.last.lastUpdateTime, 2);
    await store.importSelected(result.rows, result.options);
    expect(store.sources.map((s) => s.lastUpdateTime), [2, 2, 3]);
  });

  testWidgets('订阅预览只显示域名，失败重试重新读取，取消不导入', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    var attempts = 0;
    final requests = <Uri>[];
    final selection = http.runWithClient(
      () => showLegadoImportPreview(
        t.element(find.byType(Scaffold)),
        read: () async => ++attempts == 1
            ? 'legado://import/bookSource?src=https://catalogue.test/list?key=private'
            : jsonEncode(_book.toJson()),
      ),
      () => MockClient((request) async {
        requests.add(request.url);
        return http.Response('', 503);
      }),
    );
    await t.pump();
    // The HTTP error cancels the response stream. Allow real asynchronous
    // callbacks to run while the loading indicator is still animating.
    final retry = find.text('重试');
    final clock = Stopwatch()..start();
    while (retry.evaluate().isEmpty &&
        clock.elapsed < const Duration(seconds: 3)) {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(requests.single.host, 'catalogue.test');
    expect(find.textContaining('HTTP 503'), findsOneWidget);
    expect(find.text('catalogue.test'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(retry);
    await t.pumpAndSettle();
    expect(find.text('catalogue.test'), findsNothing);
    expect(find.text('导入 (1)'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(await selection, isNull);
    expect(store.sources, isEmpty);
  });

  testWidgets('窄屏大字输入统一分组时仍可从底部全选和确认', (t) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 560);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    final selection = showLegadoImportPreview(
      t.element(find.byType(Scaffold)),
      read: () async => jsonEncode(_book.toJson()),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('导入设置'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), '书单');
    t.view.viewInsets = const FakeViewPadding(bottom: 230);
    await t.pumpAndSettle();
    for (final count in [0, 1]) {
      await t.tap(find.text('全选').hitTestable());
      await t.pumpAndSettle();
      expect(find.text('导入 ($count)').hitTestable(), findsOneWidget);
    }
    await t.tap(find.text('导入 (1)'));
    await t.pumpAndSettle();
    expect((await selection)!.options.group, '书单');
    expect(t.takeException(), isNull);
  });

  test('分组内可有空格，按中英文逗号分号拆分、去空、去重', () {
    expect(_book.groups, ['古典 文学', '小说', '热门', '长篇', '短篇']);
  });

  test('同址书源导入重载后采用最后一份搜索规则，仅无发现地址时兼容空数组占位', () async {
    final record = {
      ..._book.toJson(),
      'searchUrl': '/search?q={{key}}',
      'ruleSearch': {'bookList': 'article'},
    };
    final preview = await LegadoSourceIo.preview(
      jsonEncode([
        record,
        {
          ...record,
          'bookSourceUrl': '  ${_book.bookSourceUrl} ',
          'ruleSearch': {'bookList': '.results li'},
          'ruleExplore': [],
        },
        {...record, 'exploreUrl': '榜单::/new', 'ruleExplore': []},
        {
          ...record,
          'ruleExplore': ['invalid'],
        },
      ]),
    );
    expect(preview.skippedReasons, {'地址重复，使用最后一条': 1, 'ruleExplore 格式无效': 2});
    await store.importSelected(
      store.prepareImport(preview.requireSources()),
      const LegadoImportOptions(),
    );
    store.resetForTest();
    await store.init();
    final saved = store.sources.single;
    expect(saved.bookSourceUrl, _book.bookSourceUrl);
    expect(saved.ruleSearch?.bookList, '.results li');
    expect(saved.supportsSearch, isTrue);
    expect(saved.ruleExplore, isNull);
    expect(saved.supportsExplore, isFalse);
  });

  test('无效规则不能覆盖同址书源，导入跳过坏行，备份拒绝整批替换', () async {
    final local = _book.copyWith(
      ruleSearch: const LegadoSearchRule(bookList: 'article'),
    );
    await store.upsertAll([local]);
    final valid = _book.copyWith(bookSourceUrl: 'https://other.test').toJson();
    final invalid = [
      for (final value in [[], '{broken', '[]', 7, false])
        {..._book.toJson(), 'lastUpdateTime': 23, 'ruleSearch': value},
    ];
    final preview = await LegadoSourceIo.preview(
      jsonEncode([valid, ...invalid]),
    );
    expect(preview.skippedReasons, {'ruleSearch 格式无效': invalid.length});
    final plan = store.prepareImport(preview.sources);
    expect(plan.single.local, isNull);
    await store.importSelected(plan, const LegadoImportOptions());
    for (final bad in invalid) {
      await expectLater(
        store.restoreBackup([valid, bad], replace: true),
        throwsFormatException,
      );
    }
    store.resetForTest();
    await store.init();
    expect(store.sources, hasLength(2));
    expect(store.findByUrl(local.sourceId)!.ruleSearch!.bookList, 'article');
  });

  test('空规则、缺失字段和字符串编码的规则对象兼容导入与恢复', () async {
    final valid = {
      ..._book.toJson(),
      'ruleSearch': ' {"bookList":"a"} ',
      'ruleExplore': '  ',
      'ruleBookInfo': null,
      'ruleToc': {},
      'ruleContent': 'null',
    };
    final preview = await LegadoSourceIo.preview(jsonEncode(valid));
    expect(preview.skipped, 0);
    expect(preview.sources.single.ruleSearch!.bookList, 'a');
    await store.restoreBackup([valid], replace: true);
    expect(store.sources.single.ruleSearch!.bookList, 'a');
    expect(store.sources.single.ruleExplore, isNull);
    expect(store.sources.single.ruleContent, isNull);
  });

  test('损坏记录不会被当作空表备份或覆盖，修复后可重试', () async {
    const key = 'fq_legado_book_sources_v1';
    final prefs = await SharedPreferences.getInstance();
    for (final broken in [
      '',
      '{"broken"',
      'null',
      jsonEncode([_book.toJson(), null]),
    ]) {
      await prefs.setString(key, broken);
      await expectLater(store.init(), throwsFormatException);
      expect(store.exportBackup, throwsStateError);
      await expectLater(
        store.restoreBackup([], replace: true),
        throwsFormatException,
      );
      expect(prefs.getString(key), broken);
    }
    await prefs.setString(key, jsonEncode([_book.toJson()]));
    await store.init();
    expect(store.exportBackup().single['bookSourceUrl'], _book.bookSourceUrl);
  });

  test('订阅 URL 只移除请求片段，保留查询参数、书源标识片段与不同类型', () async {
    const target = 'https://site.test/list?v=1+2&k=c#requestWithoutUA';
    const link = 'legado://import/bookSource?src=$target';
    expect(LegadoSourceIo.unwrap(link), target);
    final client = MockClient((req) async {
      expect(req.url.toString(), 'https://site.test/list?v=1+2&k=c');
      expect(req.headers['user-agent'], 'null');
      return http.Response.bytes(
        utf8.encode(
          jsonEncode([
            {..._book.toJson(), '_fqVariantName': '伪造身份'},
            _book
                .copyWith(
                  bookSourceUrl: 'https://book.test/#b',
                  bookSourceType: 1,
                )
                .toJson(),
          ]),
        ),
        200,
      );
    });
    addTearDown(client.close);
    final preview = await LegadoSourceIo.preview(link, client: client);
    expect(preview.sources.map((s) => s.sourceId), [
      _book.sourceId,
      'https://book.test/#b',
    ]);
    expect(preview.sources.last.bookSourceType, 1);
    expect(preview.sources.first.toJson(), isNot(contains('_fqVariantName')));
  });

  test('导入保留原开关与排序，指定追加分组不会拆分空格，新旧日期可手选', () async {
    await store.upsertAll([_book]);
    final updated = _book.copyWith(
      bookSourceName: '上游新名',
      lastUpdateTime: 23,
      enabled: false,
      enabledExplore: true,
      customOrder: 8,
      bookSourceGroup: '别组',
    );
    final plan = store.prepareImport([_book, updated]);
    expect(plan.single.selectedByDefault, isTrue);
    expect(
      await store.importSelected(
        plan,
        const LegadoImportOptions(group: '热门；收藏', appendGroup: true),
      ),
      (added: 0, updated: 1),
    );
    store.resetForTest();
    await store.init();
    final result = store.sources.single;
    expect(result.groups, [..._book.groups, '收藏']);
    expect(result.bookSourceName, '书站');
    expect(result.customOrder, 7);
    expect(result.enabledExplore, isFalse);
    expect(result.enabled, isTrue);
    expect(result.lastUpdateTime, 23);
    expect(store.prepareImport([updated]).single.selectedByDefault, isFalse);
    final older = store.prepareImport([_book]);
    expect(older.single.selectedByDefault, isFalse);
    await store.importSelected(older, const LegadoImportOptions(group: '历史'));
    expect(store.sources.single.groups, ['历史']);
    expect(store.sources.single.lastUpdateTime, 22);
  });

  test('预览后其他操作已更新记录时不覆盖', () async {
    await store.upsertAll([_book]);
    final plan = store.prepareImport([_book]);
    await store.setGroup(_book.sourceId, '刚刚修改');
    await expectLater(
      store.importSelected(plan, const LegadoImportOptions()),
      throwsStateError,
    );
    expect(store.sources.single.bookSourceGroup, '刚刚修改');
  });

  test('按原 ID 刷新历史分支，不改动同址主记录；备份可恢复旧别名且不带会话', () async {
    final other = _book.copyWith(
      variantName: '导入名',
      importedName: '导入名',
      bookSourceName: '本地名',
    );
    await store.upsertAll([_book, other]);
    await store.setActiveSource(other.sourceId);
    await store.putLoginHeader(other.sourceKey, 'local-secret');
    await store.setSourceVariable(other.sourceKey, 'local-variable');
    final plan = store.prepareImport([
      _book.copyWith(bookSourceName: '导入名', weight: 45),
    ]);
    expect(plan.single.local?.sourceId, other.sourceId);
    await store.importSelected(plan, const LegadoImportOptions());
    expect(store.activeSource!.sourceKey, other.sourceKey);
    expect(store.activeSource!.weight, 45);
    expect(store.findByUrl(_book.sourceId)!.weight, 0);
    final snapshot = store.exportBackup();
    expect(jsonEncode(snapshot), isNot(contains('local-secret')));
    expect(jsonEncode(snapshot), isNot(contains('local-variable')));
    await store.remove(other.sourceId);
    final extra = _book.copyWith(bookSourceUrl: 'https://extra.test');
    await store.upsertAll([extra]);
    await store.setSourceVariable(extra.sourceKey, 'removed');
    expect(await store.restoreBackup(snapshot), (added: 1, updated: 1));
    expect(store.sources, hasLength(3));
    expect(await store.getSourceVariable(other.sourceKey), isEmpty);
    expect(await store.restoreBackup(snapshot, replace: true), (
      added: 0,
      updated: 2,
    ));
    store.resetForTest();
    await store.init();
    expect(store.sources, hasLength(2));
    expect(store.sources.last.sourceId, other.sourceId);
    expect(store.sources.last.importedName, '导入名');
    expect(store.sources.last.bookSourceName, '本地名');
    expect(await store.getSourceVariable(extra.sourceKey), isEmpty);
    expect(await store.getLoginHeader(other.sourceKey), isEmpty);
  });

  test('拒绝异常元数据及重复身份，整批失败不覆盖现有备份', () async {
    await store.upsertAll([_book]);
    for (final row in [
      _book.toJson(),
      <String, dynamic>{},
      {..._book.toJson(), '_fqVariantName': true},
      {..._book.toJson(), '_fqImportedName': ''},
    ]) {
      await expectLater(
        store.restoreBackup([_book.toJson(), row], replace: true),
        throwsFormatException,
      );
      expect(store.sources.single, same(_book));
    }
  });
}
