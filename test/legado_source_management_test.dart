import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_source_manager_page.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/legado_source_probe.dart';

const _alpha = LegadoBookSource(
  bookSourceName: '甲站',
  bookSourceUrl: 'https://alpha.test',
  bookSourceGroup: '常用',
);
const _beta = LegadoBookSource(
  bookSourceName: '乙站',
  bookSourceUrl: 'https://beta.test',
  bookSourceGroup: '常用',
);
const _gamma = LegadoBookSource(
  bookSourceName: '丙站',
  bookSourceUrl: 'https://gamma.test',
  bookSourceGroup: '备用',
);

// Count access to an off-screen source instead of timing the test runner.
class _ObservedSource extends LegadoBookSource {
  const _ObservedSource(this.onRead)
    : super(
        bookSourceName: '末站',
        bookSourceUrl: 'https://last.test',
        bookSourceGroup: '备用',
      );

  final VoidCallback onRead;

  @override
  String get sourceId {
    onRead();
    return super.sourceId;
  }

  @override
  String get bookSourceName {
    onRead();
    return super.bookSourceName;
  }

  @override
  String get bookSourceGroup {
    onRead();
    return super.bookSourceGroup;
  }

  @override
  int get weight {
    onRead();
    return super.weight;
  }
}

LegadoSourceCheckResult _failed(LegadoBookSource source) =>
    LegadoSourceCheckResult(
      sourceUrl: source.bookSourceUrl,
      ok: false,
      elapsedMs: 20,
      stage: '目录解析',
      message: '目录为空',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });

  test('源合集解析保留查询参数，过滤循环、无效与重复来源，独立链接失败不影响其他条目', () async {
    const root = 'https://catalogue.test/list?category=a+b&page=2';
    final requests = <String>[];
    final client = MockClient((req) async {
      requests.add(req.url.toString());
      final data = switch (req.url.path) {
        '/list' => {
          'sourceUrls': [
            root,
            'https://catalogue.test/a',
            'https://catalogue.test/b',
            'https://catalogue.test/c',
            'invalid',
          ],
        },
        '/a' => [
          _alpha.toJson(),
          {'bookSourceName': '缺失网址'},
        ],
        '/b' => [
          _alpha.copyWith(bookSourceName: '甲站新版').toJson(),
          _alpha.copyWith(bookSourceComment: '第二份的规则').toJson(),
          _beta.toJson(),
        ],
        _ => null,
      };
      return http.Response.bytes(
        utf8.encode(jsonEncode(data)),
        data == null ? 404 : 200,
      );
    });
    addTearDown(client.close);
    for (final link in [
      'legado://import/bookSource?src=$root',
      'yuedu://bookSource/importOnline?src=${Uri.encodeComponent(root)}',
    ]) {
      requests.clear();
      final result = await LegadoSourceIo.preview(link, client: client);
      expect(requests.first, root);
      expect(requests, hasLength(4));
      expect(result.sources.map((s) => s.bookSourceName), ['甲站', '乙站']);
      expect(result.sources.first.bookSourceComment, '第二份的规则');
      expect(result.skippedReasons['地址重复，使用最后一条'], 2);
      expect(result.skipped, 6);
      expect(result.skippedReasons['链接读取失败'], 1);
      expect(store.sources, isEmpty);
    }
  });

  test('嵌套书源合集共享请求上限', () async {
    var requests = 0;
    final client = MockClient((request) async {
      final n = ++requests;
      return http.Response(
        jsonEncode({
          'sourceUrls': ['https://list.test/$n'],
        }),
        200,
      );
    });
    addTearDown(client.close);
    final result = await LegadoSourceIo.preview(
      'https://list.test/0',
      client: client,
    );
    expect(requests, LegadoSourceIo.maxImportLinks);
    expect(result.skippedReasons['超出合集链接上限'], 1);
  });

  test('更新保留开关与本地分组，批量禁用清除活动源，冷启动可读', () async {
    await store.upsertAll([_alpha, _beta, _gamma]);
    await store.setActiveSource(_alpha.bookSourceUrl);
    final urls = [_alpha.bookSourceUrl, _beta.bookSourceUrl];
    await Future.wait([
      store.setAllEnabled(urls, false),
      store.setGroups(urls, '本地'),
    ]);
    final updated = await store.upsertAll([
      _alpha.copyWith(bookSourceName: '新版本', bookSourceGroup: '服务端'),
    ]);
    expect(updated, (added: 0, updated: 1));
    store.resetForTest();
    await store.init();
    expect(store.activeSourceUrl, isNull);
    expect(store.enabledSources.single.bookSourceUrl, _gamma.bookSourceUrl);
    expect(store.sources.first.bookSourceName, '新版本');
    expect(store.sources.first.bookSourceGroup, '本地');
    expect(store.sources[1].bookSourceGroup, '本地');
  });

  test('只接受本次校验结果，已替换或再次校验的记录不能被旧结果禁用', () async {
    await store.upsertAll([_alpha, _beta, _gamma]);
    final applied = await store.recordCheckResults({
      _alpha: _failed(_alpha),
      _beta: _failed(_beta),
      _gamma: _failed(_gamma),
    });
    expect(applied, hasLength(3));
    await store.upsertAll([_alpha.copyWith(bookSourceName: '新版本')]);
    await store.recordCheckResult(
      _failed(_beta),
      checked: store.findByUrl(_beta.bookSourceUrl)!,
    );
    expect(await store.disableFailedSources(scope: applied), 1);
    expect(store.enabledSources.map((s) => s.bookSourceUrl), [
      _alpha.bookSourceUrl,
      _beta.bookSourceUrl,
    ]);
  });

  Future<void> open(
    WidgetTester tester, {
    LegadoSourceValidator? validator,
  }) async {
    await tester.pumpWidget(
      MaterialApp(home: LegadoSourceManagerPage(validator: validator)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('读取失败显示可重试提示，不显示可覆盖数据的空书源界面', (tester) async {
    await store.upsertAll([_alpha]);
    store.resetForTest();
    store.preferencesProviderForTest = () async => throw StateError('offline');
    await open(tester);
    expect(find.textContaining('读取本地书源失败'), findsOneWidget);
    expect(find.text('还没有书源'), findsNothing);
    expect(find.byTooltip('导入书源'), findsNothing);
    expect(store.exportBackup, throwsStateError);
    store.preferencesProviderForTest = null;
    await tap(tester, find.text('重试'));
    expect(find.text('甲站'), findsOneWidget);
    expect(store.exportBackup(), hasLength(1));
  });

  testWidgets('同址异名按网址导入一条，重新导入同时间规则需手动确认', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final other = _alpha.copyWith(bookSourceName: '甲站备用');
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method != 'Clipboard.getData') return null;
      return {
        'text': jsonEncode([_alpha.toJson(), other.toJson()]),
      };
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await open(tester);
    await tap(tester, find.text('剪贴板导入'));
    expect(find.text('新增 1 · 更新 0 · 跳过 1'), findsOneWidget);
    expect(find.text('地址重复，使用最后一条 · 1'), findsOneWidget);
    await tap(tester, find.text('导入 (1)'));
    expect(store.sources.single.bookSourceName, '甲站备用');
    final savedId = store.sources.single.sourceId;
    await tap(tester, find.byTooltip('导入书源'));
    await tap(tester, find.text('粘贴书源内容'));
    expect(find.text('新增 0 · 更新 0 · 跳过 1'), findsOneWidget);
    expect(find.text('同版本'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '导入 (0)'))
          .onPressed,
      isNull,
    );
    await tap(tester, find.text('全选'));
    await tap(tester, find.text('导入 (1)'));
    expect(store.sources.single.sourceId, savedId);
    expect(store.findByUrl(savedId)?.bookSourceName, '甲站备用');
  });

  testWidgets('外部导入先预览，默认只预选新版和新增，可选择覆盖本地开关、名称和分组', (tester) async {
    await store.upsertAll([
      _alpha.copyWith(lastUpdateTime: 12),
      _beta.copyWith(lastUpdateTime: 10),
    ]);
    final raw = jsonEncode([
      _alpha.copyWith(lastUpdateTime: 11, bookSourceName: '旧名称').toJson(),
      _beta
          .copyWith(
            lastUpdateTime: 11,
            enabled: false,
            enabledExplore: false,
            bookSourceName: '新版',
            bookSourceGroup: '新分组',
          )
          .toJson(),
      _gamma.toJson(),
    ]);
    await tester.pumpWidget(
      MaterialApp(home: LegadoSourceManagerPage(initialImport: raw)),
    );
    await tester.pumpAndSettle();
    expect(find.text('新增 1 · 更新 1 · 跳过 0'), findsOneWidget);
    expect(find.text('导入 (2)'), findsOneWidget);
    expect(store.sources, hasLength(2));
    await tap(tester, find.text('导入设置'));
    for (final text in ['保留本地名称', '保留本地分组', '保留启用和发现开关']) {
      await tap(tester, find.text(text));
    }
    await tap(tester, find.text('导入 (2)'));
    expect(store.sources, hasLength(3));
    expect(store.sources[0].lastUpdateTime, 12);
    expect(store.sources[0].bookSourceName, '甲站');
    expect(store.sources[1].bookSourceName, '新版');
    expect(store.sources[1].enabled, isFalse);
    expect(store.sources[1].enabledExplore, isFalse);
    expect(store.sources[1].bookSourceGroup, '新分组');
  });

  testWidgets('剪贴板导入先预览，取消不落盘，按勾选结果写入', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        return {
          'text': jsonEncode([_alpha.toJson(), _beta.toJson(), null]),
        };
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await open(tester);
    await tap(tester, find.text('剪贴板导入'));
    expect(find.text('新增 2 · 更新 0 · 跳过 1'), findsOneWidget);
    await tap(tester, find.text('取消'));
    store.resetForTest();
    await store.init();
    expect(store.sources, isEmpty);
    await tap(tester, find.text('剪贴板导入'));
    await tap(tester, find.text('乙站'));
    await tap(tester, find.text('导入 (1)'));
    expect(store.sources.single.bookSourceUrl, _alpha.bookSourceUrl);
  });

  testWidgets('组内校验后禁用只影响本次失败项', (tester) async {
    await store.upsertAll([_alpha, _gamma]);
    await open(tester, validator: (s) async => _failed(s));
    for (final group in ['常用', '备用']) {
      await tap(tester, find.widgetWithText(ChoiceChip, group));
      await tap(tester, find.byTooltip('批量校验失效源'));
      expect(find.textContaining('共 1 个，可用 0 个，失效 1 个'), findsOneWidget);
    }
    await tap(tester, find.text('禁用失效源'));
    expect(store.enabledSources.single.bookSourceUrl, _alpha.bookSourceUrl);
    expect(store.findByUrl(_gamma.bookSourceUrl)?.groups, contains('失效'));
  });

  testWidgets('搜索和多选分层返回，保留分组并恢复原查询', (tester) async {
    await store.upsertAll([_alpha, _beta, _gamma]);
    await open(tester);
    expect(find.byType(TextField), findsNothing);
    await tap(tester, find.widgetWithText(ChoiceChip, '常用'));
    await tap(tester, find.byTooltip('搜索书源'));
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
    await tester.enterText(find.byType(TextField), '甲站');
    await tester.pumpAndSettle();
    await tester.longPress(
      find.descendant(
        of: find.byKey(ValueKey(_alpha.sourceId)),
        matching: find.text('甲站'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '甲站',
    );
    expect(find.text('乙站'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('甲站'), findsOneWidget);
    expect(find.text('乙站'), findsOneWidget);
    expect(find.text('丙站'), findsNothing);
  });

  testWidgets('可在导入前修改手动输入的 JSON，取消预览不保存', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var reads = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method != 'Clipboard.getData') return null;
      reads++;
      return {'text': jsonEncode(_alpha.toJson())};
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await open(tester);
    await tap(tester, find.byTooltip('导入书源'));
    await tap(tester, find.text('手动输入书源内容'));
    await tap(tester, find.text('预览'));
    expect(find.text('请输入书源内容'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '[]');
    final field = tester.widget<TextField>(find.byType(TextField)).controller!;
    field.selection = const TextSelection.collapsed(offset: 1);
    expect(reads, 0);
    await tap(tester, find.byTooltip('从剪贴板粘贴'));
    expect(reads, 1);
    expect(field.text, jsonEncode([_alpha.toJson()]));
    expect(field.selection.extentOffset, field.text.length - 1);
    await tap(tester, find.text('预览'));
    expect(find.text('甲站'), findsOneWidget);
    expect(store.sources, isEmpty);
    await tap(tester, find.text('取消'));
    expect(store.sources, isEmpty);
  });

  testWidgets('仅重试当次筛选内的失败源，复测通过后不再提供禁用', (tester) async {
    await store.upsertAll([_alpha, _beta, _gamma]);
    final tested = <String>[];
    await open(
      tester,
      validator: (source) async {
        final first = !tested.contains(source.sourceId);
        tested.add(source.sourceId);
        if (source.sourceId == _beta.sourceId && first) return _failed(source);
        return LegadoSourceCheckResult(
          sourceUrl: source.sourceId,
          ok: true,
          elapsedMs: 30,
          stage: '搜索',
        );
      },
    );
    await tap(tester, find.widgetWithText(ChoiceChip, '常用'));
    await tap(tester, find.byTooltip('批量校验失效源'));
    expect(tested, [_alpha.sourceId, _beta.sourceId]);
    await tap(tester, find.text('重试失败项'));
    expect(tested, [_alpha.sourceId, _beta.sourceId, _beta.sourceId]);
    expect(find.textContaining('共 1 个，可用 1 个'), findsOneWidget);
    expect(find.text('禁用失效源'), findsNothing);
    expect(store.enabledSources, hasLength(3));
  });

  testWidgets('校验自动调整失效分组后，重试和禁用都覆盖原批次的失败源', (tester) async {
    await store.upsertAll([
      _alpha.copyWith(bookSourceGroup: '搜索失效'),
      _beta.copyWith(bookSourceGroup: '搜索失效'),
      _gamma,
    ]);
    await store.recordCheckResult(_failed(_gamma), checked: _gamma);
    final tested = <String>[];
    await open(
      tester,
      validator: (source) async {
        tested.add(source.sourceId);
        final stage = source.sourceId == _alpha.sourceId ? '搜索目录' : '搜索';
        return LegadoSourceCheckResult(
          sourceUrl: source.sourceId,
          ok: false,
          elapsedMs: 30,
          stage: stage,
          checkedGroups: const {'搜索失效', '搜索目录失效'},
          failedGroups: {'$stage失效'},
        );
      },
    );
    await tap(tester, find.widgetWithText(ChoiceChip, '搜索失效'));
    await tap(tester, find.byTooltip('批量校验失效源'));
    expect(tested, [_alpha.sourceId, _beta.sourceId]);
    expect(find.text('甲站'), findsNothing);
    expect(find.text('乙站'), findsOneWidget);
    expect(find.textContaining('失效 2 个'), findsOneWidget);
    tested.clear();
    await tap(tester, find.text('重试失败项'));
    expect(tested, [_alpha.sourceId, _beta.sourceId]);
    await tap(tester, find.text('禁用失效源'));
    expect(store.enabledSources.single.sourceId, _gamma.sourceId);
  });

  testWidgets('重试排除已替换和重新校验的同址书源，用户更改筛选后清除批次操作', (tester) async {
    await store.upsertAll([_alpha, _beta, _gamma]);
    final tested = <String>[];
    await open(
      tester,
      validator: (source) async {
        tested.add(source.sourceId);
        return _failed(source);
      },
    );
    await tap(tester, find.byTooltip('批量校验失效源'));
    await store.upsertAll([_alpha.copyWith(bookSourceName: '新甲站')]);
    await store.recordCheckResult(
      _failed(_beta),
      checked: store.findByUrl(_beta.sourceId)!,
    );
    await tester.pumpAndSettle();
    tested.clear();
    await tap(tester, find.text('重试失败项'));
    expect(tested, [_gamma.sourceId]);
    expect(find.text('禁用失效源'), findsOneWidget);
    await tap(tester, find.widgetWithText(ChoiceChip, '常用'));
    expect(find.text('重试失败项'), findsNothing);
    expect(find.text('禁用失效源'), findsNothing);
    await tap(tester, find.byTooltip('批量校验失效源'));
    expect(find.text('重试失败项'), findsOneWidget);
    await tap(tester, find.byTooltip('搜索书源'));
    await tester.enterText(find.byType(TextField), '乙站');
    await tester.pumpAndSettle();
    expect(find.text('重试失败项'), findsNothing);
    expect(find.text('禁用失效源'), findsNothing);
    expect(store.enabledSources, hasLength(3));
  });

  testWidgets('停止校验保存已完成结果，忽略迟到响应和待处理书源', (tester) async {
    await store.upsertAll([_alpha, _beta, _gamma]);
    await const LegadoCheckOptions(concurrency: 1).save();
    final second = Completer<LegadoSourceCheckResult>();
    final tested = <String>[];
    await open(
      tester,
      validator: (s) async {
        tested.add(s.bookSourceUrl);
        if (s.bookSourceUrl == _beta.bookSourceUrl) return second.future;
        return _failed(s);
      },
    );
    await tester.tap(find.byTooltip('批量校验失效源'));
    await tester.pump();
    await tester.pump();
    expect(find.text('校验 1/3'), findsOneWidget);
    expect(find.text('正在校验'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tap(tester, find.text('停止'));
    second.complete(_failed(_beta));
    await tester.pumpAndSettle();
    expect(tested, [_alpha.bookSourceUrl, _beta.bookSourceUrl]);
    expect(store.checkResultOf(_alpha.bookSourceUrl), isNotNull);
    expect(store.checkResultOf(_beta.bookSourceUrl), isNull);
    expect(find.textContaining('校验已停止'), findsOneWidget);
    expect(find.text('正在校验'), findsNothing);
  });

  testWidgets('窄屏大字下长按、反选和筛选全选不改变其他分组', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await store.upsertAll([_alpha, _beta, _gamma]);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 740),
            textScaler: TextScaler.linear(1.5),
          ),
          child: const LegadoSourceManagerPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    final group = find.widgetWithText(ChoiceChip, '常用').hitTestable();
    expect(group, findsOneWidget);
    await tester.tap(group);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('甲站'));
    await tester.pumpAndSettle();
    await tap(tester, find.text('反选'));
    await tap(tester, find.text('禁用'));
    expect(store.findByUrl(_beta.bookSourceUrl)?.enabled, isFalse);
    expect(store.findByUrl(_alpha.bookSourceUrl)?.enabled, isTrue);
    await tap(tester, find.text('多选'));
    await tap(tester, find.text('全选'));
    await tap(tester, find.text('禁用'));
    expect(store.enabledSources.single.bookSourceUrl, _gamma.bookSourceUrl);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长列表可直接换组和多选，换组回到首条并保留搜索范围', (tester) async {
    await store.upsertAll([
      for (var i = 0; i < 60; i++)
        LegadoBookSource(
          bookSourceName: '候选站$i',
          bookSourceUrl: 'https://source-$i.test',
          bookSourceGroup: i.isEven ? '备用' : '常用',
        ),
      _gamma,
    ]);
    await open(tester, validator: (source) async => _failed(source));
    await tap(tester, find.byTooltip('搜索书源'));
    await tester.enterText(find.byType(TextField), '候选');
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('批量校验失效源'));
    expect(find.text('重试失败项').hitTestable(), findsOneWidget);
    Future<void> scrollDown() async {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -650));
      await tester.pumpAndSettle();
      expect(find.text('候选站0').hitTestable(), findsNothing);
    }

    await scrollDown();
    expect(find.text('重试失败项').hitTestable(), findsNothing);
    // Do not call ensureVisible here. Both controls must remain reachable
    // after scrolling well past the summary and the first row.
    final group = find.widgetWithText(ChoiceChip, '备用').hitTestable();
    expect(group, findsOneWidget);
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.text('候选站0').hitTestable(), findsOneWidget);
    expect(find.text('筛选 30'), findsOneWidget);
    expect(find.text('重试失败项'), findsNothing);
    await scrollDown();
    await tester.tap(find.text('多选').hitTestable());
    await tester.pumpAndSettle();
    await tap(tester, find.text('全选'));
    expect(find.text('已选 30 个'), findsOneWidget);
    await tap(tester, find.text('禁用'));
    expect(store.enabledSources, hasLength(31));
    expect(store.findByUrl(_gamma.sourceId)!.enabled, isTrue);
    expect(
      store.enabledSources.every(
        (s) => s.sourceId == _gamma.sourceId || s.groups.contains('常用'),
      ),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('千条书源同权重按导入顺序展示，多选和追加搜索词不重扫无关源', (tester) async {
    SharedPreferences.setMockInitialValues({
      'fq_legado_manager_sort_v1': ['weight', 'desc'],
    });
    var reads = 0;
    await store.upsertAll([
      for (var i = 0; i < 999; i++)
        LegadoBookSource(
          bookSourceName: '站点$i',
          bookSourceUrl: 'https://site-$i.test',
          bookSourceGroup: '常用，备用',
          weight: 5,
          enabled: i.isEven,
          bookSourceComment: i < 2 ? 'Needle $i' : '',
        ),
      _ObservedSource(() => reads++),
    ]);
    await open(tester);
    expect(find.text('已启用 501 / 1000'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('站点0')).dy,
      lessThan(tester.getTopLeft(find.text('站点1')).dy),
    );
    reads = 0;
    // The pinned controls are already visible. Calling ensureVisible on the
    // button first would scroll the list by the height of the group chips.
    for (final label in ['多选', '站点0', '站点1']) {
      final target = find.text(label).hitTestable();
      expect(target, findsOneWidget);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    expect(find.text('已选 2 个'), findsOneWidget);
    await tap(tester, find.byTooltip('取消多选'));
    await tap(tester, find.byTooltip('搜索书源'));
    expect(reads, 0);

    final field = find.byType(TextField);
    await tester.enterText(field, 'NEED');
    await tester.pumpAndSettle();
    expect(find.text('筛选 2'), findsOneWidget);
    expect(reads, greaterThan(0));
    reads = 0;
    await tester.enterText(field, 'needle 1');
    await tester.pumpAndSettle();
    expect(find.text('筛选 1'), findsOneWidget);
    expect(find.text('站点1'), findsOneWidget);
    expect(reads, 0);
    await tester.enterText(field, 'needle');
    await tester.pumpAndSettle();
    expect(find.text('筛选 2'), findsOneWidget);
    await tap(tester, find.widgetWithText(ChoiceChip, '已启用'));
    expect(find.text('筛选 1'), findsOneWidget);
    expect(find.text('站点0'), findsOneWidget);
  });

  testWidgets('多选期间书源外部更新时刷新分组、选择范围与启禁用状态', (tester) async {
    await store.upsertAll([_alpha, _beta.copyWith(enabled: false), _gamma]);
    await open(tester);
    await tap(tester, find.widgetWithText(ChoiceChip, '常用'));
    await tap(tester, find.text('多选'));
    await tap(tester, find.text('全选'));
    bool active(String label) => tester
        .widget<TextButton>(find.widgetWithText(TextButton, label))
        .enabled;
    expect(active('启用'), isTrue);
    expect(active('禁用'), isTrue);
    await store.setEnabled(_alpha.sourceId, false);
    await tester.pumpAndSettle();
    expect(active('启用'), isTrue);
    expect(active('禁用'), isFalse);
    await store.setGroup(_beta.sourceId, '备用');
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个'), findsOneWidget);
    await tap(tester, find.text('启用'));
    expect(store.findByUrl(_alpha.sourceId)!.enabled, isTrue);
    expect(store.findByUrl(_beta.sourceId)!.enabled, isFalse);
    expect(find.text('已启用 2 / 3'), findsOneWidget);
    await store.setGroup(_alpha.sourceId, '备用');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, '常用'), findsNothing);
    expect(find.text('乙站'), findsOneWidget);
  });

  testWidgets('横屏键盘挤压列表时分组栏可滚出，收起键盘后恢复固定', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(640, 360);
    addTearDown(tester.view.reset);
    await store.upsertAll([
      for (var i = 0; i < 20; i++)
        _alpha.copyWith(bookSourceUrl: 'https://source-$i.test'),
    ]);
    await open(tester);
    await tap(tester, find.byTooltip('搜索书源'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 140);
    await tester.pumpAndSettle();
    expect(find.text('多选').hitTestable(), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -280));
    await tester.pumpAndSettle();
    expect(find.text('多选').hitTestable(), findsNothing);
    expect(find.text('甲站').hitTestable(), findsWidgets);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.text('多选').hitTestable(), findsOneWidget);
    expect(find.text('甲站').hitTestable(), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑名称分组和备注后可按备注搜索，删除需要确认', (tester) async {
    await store.upsertAll([_alpha, _beta]);
    await open(tester);
    await tap(tester, find.text('甲站'));
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), '测试书源');
    await tester.enterText(fields.at(1), '推荐');
    await tester.enterText(fields.at(2), '我的备注');
    await tap(tester, find.text('保存'));
    expect(store.sources.first.bookSourceGroup, '推荐');
    await tap(tester, find.byTooltip('搜索书源'));
    await tester.enterText(find.byType(TextField), '我的备注');
    await tester.pumpAndSettle();
    expect(find.text('测试书源'), findsOneWidget);
    expect(find.text('乙站'), findsNothing);
    await tap(tester, find.text('多选'));
    await tap(tester, find.text('全选'));
    await tap(tester, find.text('删除'));
    await tap(tester, find.text('取消'));
    expect(store.sources, hasLength(2));
    await tap(tester, find.text('删除'));
    await tap(tester, find.widgetWithText(FilledButton, '删除'));
    expect(store.sources.single.bookSourceUrl, _beta.bookSourceUrl);
  });
}
