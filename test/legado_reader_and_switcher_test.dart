import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/widgets/book_source_switcher.dart';

import 'support/fakes.dart';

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
  tearDownAll(disposeReaderPortTestConfiguration);

  testWidgets('正文失败后重试，加载期间保留章节和书源，成功后恢复阅读', (tester) async {
    setSingleChapterPrefs({'reader_page_mode': 'scroll'});
    const book = LegadoBookItem(
      sourceUrl: 'https://search-only.example.test',
      sourceName: '纯搜索社区源',
      bookUrl: 'https://search-only.example.test/book/42',
      name: '山河',
    );
    final pending = Completer<String>();
    var attempts = 0;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ReaderPage(
          bookId: book.scopedBookId,
          title: book.name,
          shelfItem: LegadoReaderBridge.toShelfMediaItem(
            searchOnlyLegado,
            book,
          ),
          chapters: [Chapter(itemId: '1', title: '第一章 江边', volumeName: '')],
          startIndex: 0,
          localOnly: true,
          readerStore: MemoryReaderStore(),
          chapterCache: MemoryChapterCache(),
          onSwitchBookSource: (_, _, _) async {},
          chapterLoader: (_) async {
            if (++attempts == 1) throw StateError('暂时不可用');
            return pending.future;
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(
      find.byKey(const ValueKey('reader-error-switch-source')),
      findsOneWidget,
    );
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.text('正在加载正文'), findsOneWidget);
    expect(find.text('第一章 江边'), findsOneWidget);
    expect(find.text('当前书源 · 纯搜索社区源'), findsOneWidget);
    pending.complete('雨停了，船靠了岸。');
    await pumpReaderAndSettle(tester);
    expect(find.text('正在加载正文'), findsNothing);
    expect(find.textContaining('雨停了，船靠了岸。'), findsOneWidget);
    expect(attempts, 2);
    expect(tester.takeException(), isNull);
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

  testWidgets('聚合页进入内置搜索后能再选择首页正在用的书源', (tester) async {
    final store = LegadoSourceStore.instance;
    await store.upsertAll([searchOnlyLegado]);
    await store.setActiveSource(searchOnlyLegado.bookSourceUrl);
    var changed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: BookSourceSwitcherChip(
              builtInSearch: true,
              searchQuery: () => '山河',
              onChanged: () => changed++,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('默认书源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('内置默认（番茄）'));
    await tester.pumpAndSettle();
    expect(store.activeSourceUrl, searchOnlyLegado.bookSourceUrl);
    expect(changed, 0);
    await tester.tap(find.text('默认书源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('纯搜索社区源'));
    await tester.pumpAndSettle();
    expect(changed, 1);
  });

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

  testWidgets('发现页滚动后保留频道入口，可直接切到屏幕外的频道', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.35;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final calls = <String>[];
    final channels = [for (var i = 1; i <= 8; i++) '频道$i::/list/$i'];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LegadoSourceHomeBody(
            source: searchOnlyLegado.copyWith(exploreUrl: channels.join('&&')),
            exploreLoader: (source, url) async {
              calls.add(url);
              return [
                for (var i = 0; i < 30; i++)
                  LegadoBookItem(
                    sourceUrl: source.sourceId,
                    sourceName: source.bookSourceName,
                    bookUrl: '$url/$i',
                    name: '作品 $url/$i',
                  ),
              ];
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('聚合搜索').hitTestable(), findsNothing);
    expect(find.text('频道1').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('全部发现频道'));
    await tester.pumpAndSettle();
    final last = find.widgetWithText(CheckedPopupMenuItem<int>, '频道8');
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(calls, ['/list/1', '/list/8']);
    expect(find.text('频道8').hitTestable(), findsOneWidget);
    expect(find.text('作品 /list/8/0'), findsOneWidget);
    expect(find.textContaining('作品 /list/1/'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同址书源更新发现规则后，旧频道的迟到结果不能覆盖新列表', (tester) async {
    final slow = Completer<List<LegadoBookItem>>();
    LegadoBookItem item(String url) => LegadoBookItem(
      sourceUrl: searchOnlyLegado.sourceId,
      sourceName: searchOnlyLegado.bookSourceName,
      bookUrl: url,
      name: '作品 $url',
    );
    Widget home(String channels) => MaterialApp(
      home: Scaffold(
        body: LegadoSourceHomeBody(
          source: searchOnlyLegado.copyWith(exploreUrl: channels),
          exploreLoader: (_, url) async =>
              url == '/old' ? slow.future : [item(url)],
        ),
      ),
    );
    await tester.pumpWidget(home('原频道::/old'));
    await tester.pump();
    expect(find.text('原频道'), findsOneWidget);
    await tester.pumpWidget(home('新频道::/new'));
    await tester.pumpAndSettle();
    slow.complete([item('/old')]);
    await tester.pumpAndSettle();
    expect(find.text('作品 /new'), findsOneWidget);
    expect(find.text('作品 /old'), findsNothing);
    expect(find.text('原频道'), findsNothing);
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
