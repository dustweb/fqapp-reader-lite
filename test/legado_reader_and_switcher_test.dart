import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/widgets/book_source_switcher.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const searchOnlyLegado = LegadoBookSource(
    bookSourceUrl: 'https://search-only.example.test',
    bookSourceName: '纯搜索社区源',
    bookSourceGroup: '精选',
    searchUrl: 'https://search-only.example.test/s?q={{key}}',
    ruleSearch: LegadoSearchRule(
      bookList: '.item',
      name: 'a@text',
      bookUrl: 'a@href',
    ),
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
  });

  test(
    'LegadoReaderBridge remembers book metadata and produces scoped IDs',
    () async {
      const book = LegadoBookItem(
        sourceUrl: 'https://search-only.example.test',
        sourceName: '纯搜索社区源',
        bookUrl: 'https://search-only.example.test/book/42',
        name: '凡人修仙传',
        author: '忘语',
      );
      expect(LegadoReaderBridge.isLegadoBookId(book.scopedBookId), isTrue);

      await LegadoReaderBridge.rememberBook(searchOnlyLegado, book);
      final loaded = await LegadoReaderBridge.loadRememberedBook(
        book.scopedBookId,
      );
      expect(loaded, isNotNull);
      expect(loaded!.name, '凡人修仙传');
      expect(loaded.bookUrl, book.bookUrl);

      final media = LegadoReaderBridge.toShelfMediaItem(searchOnlyLegado, book);
      expect(LegadoReaderBridge.isLegadoItem(media), isTrue);
      expect(media.source, searchOnlyLegado.sourceKey);
    },
  );

  testWidgets(
    'BookSourceSwitcherChip switches between default, Legado, and WASM sources side-by-side',
    (tester) async {
      await LegadoSourceStore.instance.upsertAll([searchOnlyLegado]);
      await PluginManager.instance.setActiveSource(null);
      await LegadoSourceStore.instance.setActiveSource(null);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: Center(child: BookSourceSwitcherChip())),
        ),
      );
      expect(find.text('默认书源'), findsOneWidget);

      await tester.tap(find.text('默认书源'));
      await tester.pumpAndSettle();

      expect(find.text('内置默认（番茄）'), findsOneWidget);
      expect(find.text('社区书源（Legado JSON）'), findsOneWidget);
      expect(find.text('内容源插件（WASM）'), findsOneWidget);
      expect(find.text('当前'), findsOneWidget);
      expect(find.text('纯搜索社区源'), findsOneWidget);

      await tester.tap(find.text('纯搜索社区源'));
      await tester.pumpAndSettle();

      expect(LegadoSourceStore.instance.activeSource?.bookSourceName, '纯搜索社区源');
      expect(PluginManager.instance.activePlugin, isNull);
    },
  );

  testWidgets('Legado 空频道下拉时保留刷新组件和空态，完成后展示新书', (tester) async {
    final gate = Completer<List<LegadoBookItem>>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LegadoSourceHomeBody(
            source: searchOnlyLegado.copyWith(exploreUrl: '甲频道::/a'),
            exploreLoader: (source, url) async {
              if (++calls == 1) return [];
              return gate.future;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('该频道暂无书籍'), findsOneWidget);
    final indicator = tester.state<RefreshIndicatorState>(
      find.byType(RefreshIndicator),
    );
    final refresh = indicator.show();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(calls, 2);
    expect(indicator.mounted, isTrue);
    expect(find.textContaining('该频道暂无书籍'), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    gate.complete([
      LegadoBookItem(
        sourceUrl: searchOnlyLegado.bookSourceUrl,
        sourceName: searchOnlyLegado.bookSourceName,
        bookUrl: '/book',
        name: '新作品',
      ),
    ]);
    await tester.pumpAndSettle();
    await refresh;
    expect(find.text('新作品'), findsOneWidget);
  });

  testWidgets('切换 Legado 频道失败后不展示上个频道的书', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LegadoSourceHomeBody(
            source: searchOnlyLegado.copyWith(exploreUrl: '甲频道::/a&&乙频道::/b'),
            exploreLoader: (source, url) async {
              if (url == '/b') throw StateError('offline');
              return [
                LegadoBookItem(
                  sourceUrl: source.bookSourceUrl,
                  sourceName: source.bookSourceName,
                  bookUrl: '/book',
                  name: '甲作品',
                ),
              ];
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('甲作品'), findsOneWidget);
    await tester.tap(find.text('乙频道'));
    await tester.pumpAndSettle();
    expect(find.text('甲作品'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets(
    'LegadoSourceHomeBody shows explicit degradation when source has no exploreUrl',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: LegadoSourceHomeBody(source: searchOnlyLegado)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('当前 Legado 书源未配置「发现」频道'), findsOneWidget);
      expect(find.text('搜索本书源'), findsWidgets);
      expect(find.text('切回默认书源'), findsOneWidget);
    },
  );
}
