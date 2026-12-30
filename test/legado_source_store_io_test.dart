import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_source_manager_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:fqapp/services/legado_source_store.dart';

img.Image _renderCode(QrCode qrCode) {
  final qrImage = QrImage(qrCode);
  const scale = 6;
  const margin = 4;
  final dim = (qrImage.moduleCount + margin * 2) * scale;
  final raster = img.Image(width: dim, height: dim);
  img.fill(raster, color: img.ColorRgb8(255, 255, 255));
  for (var y = 0; y < qrImage.moduleCount; y++) {
    for (var x = 0; x < qrImage.moduleCount; x++) {
      if (qrImage.isDark(y, x)) {
        img.fillRect(
          raster,
          x1: (x + margin) * scale,
          y1: (y + margin) * scale,
          x2: (x + margin + 1) * scale - 1,
          y2: (y + margin + 1) * scale - 1,
          color: img.ColorRgb8(0, 0, 0),
        );
      }
    }
  }
  return raster;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sampleJsonArray = '''
[
  {
    "bookSourceUrl": "https://example-a.test",
    "bookSourceName": "社区测试源A",
    "bookSourceGroup": "精选,玄幻",
    "bookSourceType": 0,
    "enabled": true,
    "searchUrl": "https://example-a.test/search?q={{key}}&p={{page}}",
    "exploreUrl": "玄幻::/cat/1\\n都市::/cat/2",
    "ruleSearch": {
      "bookList": ".list .item",
      "name": "h3@text",
      "author": ".author@text",
      "bookUrl": "a@href"
    },
    "ruleBookInfo": {
      "name": "h1@text",
      "tocUrl": ".toc@href"
    },
    "ruleToc": {
      "chapterList": "#chapters li a",
      "chapterName": "text",
      "chapterUrl": "href"
    },
    "ruleContent": {
      "content": "#content@html"
    },
    "customCommunityTag": "preserved-roundtrip"
  },
  {
    "bookSourceUrl": "https://dead-source.test",
    "bookSourceName": "失效测试源B",
    "bookSourceGroup": "测试",
    "bookSourceType": 0,
    "enabled": true,
    "searchUrl": "https://dead-source.test/s?k={{key}}",
    "ruleSearch": {
      "bookList": "li",
      "name": "a@text",
      "bookUrl": "a@href"
    }
  }
]
''';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
  });

  test(
    'replacing a source discards stale checks including late replies',
    () async {
      final store = LegadoSourceStore.instance;
      final original = LegadoBookSource.parseJsonText(sampleJsonArray).first;
      final failed = LegadoSourceCheckResult(
        sourceUrl: original.bookSourceUrl,
        ok: false,
        elapsedMs: 1,
      );
      await store.upsertAll([original]);
      await store.recordCheckResult(failed, checked: original);
      final inFlight = store.sources.single;
      final fixed = LegadoBookSource.parseJsonText(
        sampleJsonArray.replaceAll('社区测试源A', '修复版'),
      ).first;
      await store.upsertAll([fixed]);
      expect(store.checkResultOf(original.bookSourceUrl), isNull);
      expect(await store.disableFailedSources(), 0);
      expect(await store.recordCheckResult(failed, checked: inFlight), isFalse);
      expect(await store.disableFailedSources(), 0);
      expect(store.sources.single.enabled, isTrue);
    },
  );
  test(
    'LegadoBookSource parses community JSON array and preserves extra fields',
    () {
      final sources = LegadoBookSource.parseJsonText(sampleJsonArray);
      expect(sources, hasLength(2));
      expect(sources[0].bookSourceName, '社区测试源A');
      expect(sources[0].groups, ['精选', '玄幻']);
      expect(sources[0].supportsSearch, isTrue);
      expect(sources[0].supportsExplore, isTrue);
      expect(
        sources[0].extraFields['customCommunityTag'],
        'preserved-roundtrip',
      );

      final reEncoded = LegadoSourceIo.exportToJsonString(sources);
      final reparsed = LegadoBookSource.parseJsonText(reEncoded);
      expect(
        reparsed[0].extraFields['customCommunityTag'],
        'preserved-roundtrip',
      );
      expect(reparsed[0].ruleContent?.content, '#content@html');
    },
  );

  test(
    'LegadoSourceIo supports File, URL, and QR image encode/decode round-trip',
    () async {
      final sources = LegadoBookSource.parseJsonText(sampleJsonArray);

      // 1. File round-trip
      final tempDir = await Directory.systemTemp.createTemp('legado_io_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      final jsonPath = '${tempDir.path}/sources.json';
      await LegadoSourceIo.exportToFile(sources, jsonPath);
      final fromFile = await LegadoSourceIo.importFromFile(jsonPath);
      expect(fromFile.map((s) => s.bookSourceUrl), [
        'https://example-a.test',
        'https://dead-source.test',
      ]);

      // 2. URL import via mock http.Client
      final client = MockClient((req) async {
        expect(req.url.toString(), 'https://cdn.example.test/shuyuan.json');
        return http.Response.bytes(utf8.encode(sampleJsonArray), 200);
      });
      final fromUrl = await LegadoSourceIo.importFromTextOrUrl(
        'https://cdn.example.test/shuyuan.json',
        client: client,
      );
      expect(fromUrl, hasLength(2));

      // 3. QR code PNG round-trip decode using zxing2
      final qrPayload = LegadoSourceIo.buildQrPayload(sources[1]);
      final qrCode = QrCode.fromData(
        data: qrPayload,
        errorCorrectLevel: QrErrorCorrectLevel.L,
      );
      final raster = _renderCode(qrCode);
      final pngBytes = Uint8List.fromList(img.encodePng(raster));
      final decodedText = LegadoSourceIo.decodeQrImageBytes(pngBytes);
      expect(decodedText, qrPayload);
      final mono = raster.convert(format: img.Format.uint1, numChannels: 1);
      final monoBytes = img.encodePng(mono);
      expect(monoBytes[24], 1, reason: 'PNG must have a one-bit channel');
      expect(LegadoSourceIo.decodeQrImageBytes(monoBytes), qrPayload);
      final fromQr = LegadoBookSource.parseJsonText(decodedText);
      expect(fromQr, hasLength(1));
      expect(fromQr.first.bookSourceUrl, 'https://dead-source.test');
    },
  );

  test('中文书源二维码保留穿插的字母与数字编码段', () {
    final code = QrCode(5, QrErrorCorrectLevel.L)
      ..addAlphaNumeric('HTTPS://')
      ..addData('example.test/青山/')
      ..addNumeric('20261229184691023456789')
      ..addData('/书库');
    expect(
      LegadoSourceIo.decodeQrImageBytes(img.encodePng(_renderCode(code))),
      'HTTPS://example.test/青山/20261229184691023456789/书库',
    );
  });

  test('无二维码的图片返回可读提示', () {
    final blank = img.Image(width: 100, height: 100);
    expect(
      () => LegadoSourceIo.decodeQrImageBytes(img.encodePng(blank)),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('未能识别二维码'),
        ),
      ),
    );
  });

  test(
    'LegadoSourceStore isolates cookies, login headers, and variables per source',
    () async {
      final store = LegadoSourceStore.instance;
      final sources = LegadoBookSource.parseJsonText(sampleJsonArray);
      await store.upsertAll(sources);

      final keyA = sources[0].sourceKey;
      final keyB = sources[1].sourceKey;
      expect(keyA, isNot(equals(keyB)));

      await store.mergeCookiesFromHeader(
        keyA,
        'session=tokenA; Path=/; HttpOnly',
      );
      await store.mergeCookiesFromHeader(keyB, 'session=tokenB');
      await store.putLoginHeader(keyA, '{"Authorization":"Bearer A"}');
      await store.setSourceVariable(keyA, 'varA');

      expect(await store.getCookieHeader(keyA, key: 'session'), 'tokenA');
      expect(await store.getCookieHeader(keyB, key: 'session'), 'tokenB');
      expect(await store.getLoginHeader(keyA), '{"Authorization":"Bearer A"}');
      expect(await store.getLoginHeader(keyB), isEmpty);
      expect(await store.getSourceVariable(keyA), 'varA');
      expect(await store.getSourceVariable(keyB), isEmpty);

      await store.clearSourceSession(keyA);
      expect(await store.getCookieHeader(keyA), isEmpty);
      expect(await store.getLoginHeader(keyA), isEmpty);
      // Source B session remains intact.
      expect(await store.getCookieHeader(keyB, key: 'session'), 'tokenB');
    },
  );

  testWidgets(
    'M3 source filters distinguish no matches and restore both query and group',
    (t) async {
      t.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(320, 800);
      addTearDown(t.view.reset);
      final store = LegadoSourceStore.instance;
      await store.upsertAll(LegadoBookSource.parseJsonText(sampleJsonArray));
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.dark,
            style: AppThemeStyle.expressive,
          ),
          home: const LegadoSourceManagerPage(),
        ),
      );
      await t.pumpAndSettle();
      await t.drag(find.byType(ListView).first, const Offset(-1500, 0));
      await t.pumpAndSettle();
      await t.tap(find.text('精选'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('搜索书源'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '不存在');
      await t.pumpAndSettle();
      expect(find.text('没有符合筛选条件的书源'), findsOneWidget);
      await t.tap(find.text('重置筛选'));
      await t.pumpAndSettle();
      expect(find.text('全部').hitTestable(), findsOneWidget);
      expect(find.text('社区测试源A'), findsOneWidget);
      expect(find.text('失效测试源B'), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(highContrast: true);
      await t.pumpAndSettle();
      expect(
        t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '全部')).selected,
        isTrue,
      );
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'LegadoSourceManagerPage batch-validates and disables failed sources',
    (tester) async {
      final store = LegadoSourceStore.instance;
      const slow = LegadoBookSource(
        bookSourceName: '暂时超时源C',
        bookSourceUrl: 'https://slow.test',
        bookSourceGroup: '精选',
      );
      await store.upsertAll([
        ...LegadoBookSource.parseJsonText(sampleJsonArray),
        slow,
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: LegadoSourceManagerPage(
            validator: (src) async {
              final ok = src.bookSourceUrl == 'https://example-a.test';
              final timeout = src.sourceId == slow.sourceId;
              return LegadoSourceCheckResult(
                sourceUrl: src.bookSourceUrl,
                ok: ok,
                issue: timeout ? LegadoCheckIssue.network : null,
                elapsedMs: ok ? 120 : 8000,
                stage: '搜索校验',
                message: ok
                    ? '正常'
                    : timeout
                    ? '连接超时'
                    : '搜索规则错误',
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('社区测试源A'), findsOneWidget);
      expect(find.text('失效测试源B'), findsOneWidget);

      await tester.tap(find.byTooltip('批量校验失效源'));
      await tester.pumpAndSettle();

      expect(find.textContaining('可用 1 个，网络或站点异常 1 个，失效 1 个'), findsOneWidget);
      expect(find.textContaining('网络或站点异常（搜索校验）：连接超时'), findsOneWidget);
      expect(find.textContaining('校验失败（搜索校验）：搜索规则错误'), findsOneWidget);

      await tester.tap(find.text('禁用失效源'));
      await tester.pumpAndSettle();

      expect(store.findByUrl('https://dead-source.test')?.enabled, isFalse);
      expect(
        store.findByUrl('https://dead-source.test')?.groups,
        contains('失效'),
      );
      expect(store.findByUrl('https://example-a.test')?.enabled, isTrue);
      expect(store.findByUrl(slow.sourceId)?.enabled, isTrue);
      expect(store.findByUrl(slow.sourceId)?.groups, slow.groups);
    },
  );

  test('重启后只保留原有分组与耗时，不把历史标记作为批量禁用凭据', () async {
    final store = LegadoSourceStore.instance;
    final source = LegadoBookSource.parseJsonText(
      sampleJsonArray,
    ).first.copyWith(bookSourceGroup: '精选,搜索失效,失效', respondTime: 180000);
    await store.upsertAll([source]);
    store.resetForTest();
    await store.init();
    expect(store.checkResultOf(source.sourceId), isNull);
    expect(await store.disableFailedSources(), 0);
    expect(store.enabledSources.single.groups, source.groups);
    expect(store.enabledSources.single.respondTime, 180000);
  });
}
