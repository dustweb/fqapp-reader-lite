import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/legado_source_manager_page.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_catalogue.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/search_history_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/legado_switch_sheet.dart';

import 'legado_source_switch_test.dart' show source, book;
import 'support/fakes.dart' show completeReaderIo;

const _captureDirectory = String.fromEnvironment('SOURCE_CAPTURE_DIR');
const _previewFont = String.fromEnvironment('SOURCE_PREVIEW_FONT');
const _boundary = Key('legado-source-preview');

Future<void> _fonts(WidgetTester tester) async {
  if (_captureDirectory.isEmpty) return;
  final previous = debugDisableShadows;
  addTearDown(() => debugDisableShadows = previous);
  debugDisableShadows = false;
  await tester.runAsync(() async {
    final font = _previewFont.isNotEmpty
        ? ByteData.sublistView(await File(_previewFont).readAsBytes())
        : await rootBundle.load('assets/fonts/NotoSerifSC-Regular.otf');
    await (FontLoader('Roboto')..addFont(Future.value(font))).load();
    for (final (family, asset) in [
      ('Home Serif', 'assets/fonts/NotoSerifSC-Regular.otf'),
      ('Home Mono', 'assets/fonts/RobotoMono-Medium.ttf'),
      ('monospace', 'assets/fonts/RobotoMono-Medium.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
      (
        'packages/flutter_lucide/lucide',
        'packages/flutter_lucide/lib/fonts/lucide.ttf',
      ),
      (
        'packages/cupertino_icons/CupertinoIcons',
        'packages/cupertino_icons/assets/CupertinoIcons.ttf',
      ),
    ]) {
      await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
    }
  });
}

ThemeData _theme(
  Brightness brightness, [
  AppThemeStyle style = AppThemeStyle.classic,
]) {
  final theme = AppTheme.createTheme(brightness, style: style);
  if (_captureDirectory.isEmpty) return theme;
  // Classic leaves these families to the OS, which resolves to Ahem in tests.
  TextStyle? withFont(TextStyle? style) =>
      style?.copyWith(fontFamily: 'Roboto');
  return theme.copyWith(
    appBarTheme: theme.appBarTheme.copyWith(
      titleTextStyle: withFont(theme.appBarTheme.titleTextStyle),
    ),
    listTileTheme: theme.listTileTheme.copyWith(
      titleTextStyle: withFont(theme.listTileTheme.titleTextStyle),
      subtitleTextStyle: withFont(theme.listTileTheme.subtitleTextStyle),
    ),
  );
}

Future<void> _capture(WidgetTester tester, String name) async {
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull, reason: name);
  if (_captureDirectory.isEmpty) return;
  final surface = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundary),
  );
  await tester.runAsync(() async {
    final image = await surface.toImage(pixelRatio: 2);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final destination = File('$_captureDirectory/$name.png');
      await destination.parent.create(recursive: true);
      await destination.writeAsBytes(png!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

final _sources = [
  for (final (name, address, group) in [
    ('松风书院', 'songfeng', '常用'),
    ('青竹书屋', 'qingzhu', '玄幻'),
    ('墨池读书', 'mochi', '常用'),
    ('远山文学', 'yuanshan', '历史'),
    ('沧海书库 · 经典武侠与长篇连载精选', 'canghai', '武侠'),
    ('白露文库', 'bailu', '备用'),
  ])
    source(
      name,
      'https://$address.test',
    ).copyWith(bookSourceGroup: group, enabled: group != '备用'),
];

LegadoBookItem _novel(LegadoBookSource s) => book(s).copyWith(
  intro: '一封来自边城的家书，让少年踏上了寻找失落山河图的旅程。',
  kind: '历史',
  lastChapter: '第${386 - _sources.indexOf(s)}章 风入长安',
);

class _VisualCatalogue extends LegadoBookService {
  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => book;

  @override
  Future<List<LegadoChapterItem>> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    final count =
        386 - _sources.indexWhere((s) => s.sourceId == source.sourceId);
    return [
      for (var i = 1; i <= count; i++)
        LegadoChapterItem(index: i - 1, title: '第$i章 风入长安', url: '/$i'),
    ];
  }
}

AggregatedNovelSearchService _search() => AggregatedNovelSearchService(
  pluginCatalogLoader: () async => [],
  legadoCatalogLoader: () async => _sources,
  shuqiSearchLoader: (_) async => {'data': []},
  legadoSearchLoader: (s, query) async => [
    _novel(s),
    if (_sources.indexOf(s) < 3)
      LegadoBookItem(
        sourceUrl: s.bookSourceUrl,
        sourceName: s.bookSourceName,
        bookUrl: '${s.bookSourceUrl}/2',
        name: '山河故人',
        author: '顾川',
        intro: '循着古道南下，在雨季重访故乡。',
        lastChapter: '第118章 归舟',
      ),
    if (_sources.indexOf(s) < 2)
      LegadoBookItem(
        sourceUrl: s.bookSourceUrl,
        sourceName: s.bookSourceName,
        bookUrl: '${s.bookSourceUrl}/3',
        name: '万里山河',
        author: '南星',
        intro: '从河西走廊到江南水乡，一本写给远方的旅行笔记。',
        lastChapter: '第96章 云上长街',
      ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
    await store.upsertAll(_sources);
    await store.recordCheckResults({
      for (final (index, s) in _sources.take(4).indexed)
        s: LegadoSourceCheckResult(
          sourceUrl: s.bookSourceUrl,
          ok: index != 3,
          elapsedMs: 193 + index * 79,
          stage: index == 3 ? '目录解析' : '全链通过',
          message: index == 3 ? '目录为空' : '',
        ),
    });
  });
  tearDown(store.resetForTest);

  for (final (style, size, brightness, scale) in [
    ('light', const Size(390, 844), Brightness.light, 1.0),
    ('dark-large', const Size(320, 740), Brightness.dark, 1.45),
  ]) {
    testWidgets('详情、目录、离线缓存和失败来源 · $style', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _fonts(tester);
      final navigator = GlobalKey<NavigatorState>();
      final catalogue = _VisualCatalogue();
      final source = _sources.first;
      final novel = _novel(source);
      final chapters = await catalogue.cachedToc(source, novel);
      final cache = ChapterCacheStore.instance;
      final id = novel.scopedBookId;
      late Directory root;
      await completeReaderIo(tester, () async {
        root = await Directory.systemTemp.createTemp('legado-preview-');
        Hive.init(root.path);
        await ShelfStore.instance.init();
        await LibraryStore.instance.init();
        await cache.saveBook(LegadoReaderCatalogue(chapters).cachedBook(novel));
        for (final ch in chapters.take(4)) {
          await cache.write(
            bookId: id,
            chapterId: ch.chapterId,
            title: ch.title,
            text: '一叶扁舟，沿江而下。',
            pinned: true,
          );
        }
      });
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        catalogue.close();
        await completeReaderIo(tester, () async {
          await cache.closeForTesting();
          await Hive.close();
          await root.delete(recursive: true);
        });
      });
      Future<void> waitFor(String text) async {
        final watch = Stopwatch()..start();
        while (find.text(text).evaluate().isEmpty &&
            watch.elapsed < const Duration(seconds: 8)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(find.text(text), findsOneWidget);
      }

      await tester.pumpWidget(
        RepaintBoundary(
          key: _boundary,
          child: MaterialApp(
            navigatorKey: navigator,
            debugShowCheckedModeBanner: false,
            theme: _theme(
              brightness,
              brightness == Brightness.dark
                  ? AppThemeStyle.expressive
                  : AppThemeStyle.classic,
            ),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx).copyWith(
                size: size,
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: LegadoBookDetailPage(
              source: source,
              book: novel,
              service: catalogue,
            ),
          ),
        ),
      );
      await _capture(tester, 'detail-$style');
      expect(find.text('开始阅读').hitTestable(), findsOneWidget);
      await tester.tap(find.text('目录'));
      await tester.pumpAndSettle();
      await waitFor('共 386 章 · 已缓存 4');
      await _capture(tester, 'toc-$style');
      await tester.tap(find.byTooltip('缓存章节'));
      await tester.pumpAndSettle();
      await waitFor('已缓存 4 / 386 章');
      await _capture(tester, 'cache-$style');
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => LegadoSearchPage(
              initialQuery: '山河',
              searchService: AggregatedNovelSearchService(
                pluginCatalogLoader: () async => [],
                shuqiSearchLoader: (_) async => {'data': []},
                legadoCatalogLoader: () async => _sources.take(3).toList(),
                legadoSearchLoader: (item, _) async {
                  if (item == _sources[1]) throw StateError('站点暂时不可用，请稍后重试');
                  return [_novel(item)];
                },
              ),
            ),
          ),
        ),
      );
      await _capture(tester, 'retry-$style');
      expect(find.text('仅重试失败项').hitTestable(), findsOneWidget);
      await tester.tap(find.text('查看失败来源'));
      await _capture(tester, 'failed-$style');
      expect(find.textContaining('qingzhu.test'), findsOneWidget);
    });

    testWidgets('书源管理、预览、合并搜索和换源面板 · $style', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _fonts(tester);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method != 'Clipboard.getData') return null;
        return {
          'text': jsonEncode([
            source('星河书社', 'https://xinghe.test').toJson(),
            _sources.first.copyWith(lastUpdateTime: 20).toJson(),
            source('清音文库', 'https://qingyin.test').toJson(),
            source('微雨书房', 'https://weiyu.test').toJson(),
            _sources.last.copyWith(lastUpdateTime: 21).toJson(),
            _sources.last.copyWith(lastUpdateTime: 21).toJson(),
          ]),
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        RepaintBoundary(
          key: _boundary,
          child: MaterialApp(
            navigatorKey: navigator,
            debugShowCheckedModeBanner: false,
            theme: _theme(brightness),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx).copyWith(
                size: size,
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: child!,
            ),
            initialRoute: '/sources',
            routes: {
              '/': (_) => const Scaffold(),
              '/sources': (_) => const LegadoSourceManagerPage(),
            },
          ),
        ),
      );
      await _capture(tester, 'sources-manager-$style');
      expect(find.text('松风书院').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('搜索书源'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '常用');
      await _capture(tester, 'sources-filter-$style');
      expect(find.text('松风书院').hitTestable(), findsOneWidget);
      expect(find.text('墨池读书').hitTestable(), findsOneWidget);
      expect(find.text('青竹书屋'), findsNothing);
      await tester.tap(find.byTooltip('关闭搜索'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('松风书院'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('青竹书屋'));
      await _capture(tester, 'sources-select-$style');
      expect(find.text('已选 2 个'), findsOneWidget);
      expect(
        tester
            .renderObject<RenderParagraph>(find.text('已选 2 个'))
            .didExceedMaxLines,
        isFalse,
        reason: '批量操作前应完整显示选中的书源数量',
      );
      expect(find.text('删除').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('取消多选'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('导入书源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('粘贴书源内容'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('星河书社'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('星河书社'));
      await _capture(tester, 'sources-import-$style');
      expect(find.text('导入 (4)').hitTestable(), findsOneWidget);
      expect(find.text('新增 3').hitTestable(), findsOneWidget);
      await tester.tap(find.text('新增 3'));
      await _capture(tester, 'sources-selection-$style');
      expect(find.text('其他分类已选 2 个，将一起导入'), findsOneWidget);
      expect(find.text('全选当前').hitTestable(), findsOneWidget);
      expect(find.text('导入 (4)').hitTestable(), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(store.sources, hasLength(6));

      for (final query in ['边城', '林一', '河西走廊', '南星', '山河故人', '归舟', '山河']) {
        await SearchHistoryStore.instance.add(query);
      }
      unawaited(
        navigator.currentState!.pushReplacement<void, void>(
          MaterialPageRoute(
            builder: (_) => LegadoSearchPage(searchService: _search()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('展开搜索历史'));
      await _capture(tester, 'sources-history-$style');
      expect(find.text('边城').hitTestable(), findsOneWidget);
      await tester.tap(find.text('山河'));
      await _capture(tester, 'sources-search-$style');
      expect(find.text('山河录'), findsOneWidget);
      expect(find.textContaining('5 个书源'), findsOneWidget);
      final catalogue = _VisualCatalogue();
      addTearDown(catalogue.close);
      unawaited(
        showLegadoSwitchSheet(
          tester.element(find.byType(LegadoSearchPage)),
          source: _sources.first,
          book: _novel(_sources.first),
          search: _search(),
          service: catalogue,
        ),
      );
      await _capture(tester, 'sources-switch-$style');
      expect(find.text('4 个候选来源'), findsOneWidget);
      expect(find.text('当前'), findsOneWidget);
      expect(find.text('青竹书屋').hitTestable(), findsOneWidget);
      expect(find.textContaining('385 章 · 目录缓存'), findsOneWidget);
    });
  }
}
