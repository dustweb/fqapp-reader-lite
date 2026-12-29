import 'dart:convert';
import 'package:hive_ce/hive.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/widgets/lazy_indexed_stack.dart';
import 'package:fqapp/pages/windows_immersive_page.dart';
import 'package:fqapp/pages/drama_page.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/plugin_source_pages.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/startup_preferences.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/main.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/widgets/windows_hongguo_home.dart';

class _Wing extends HomeNotifier {
  _Wing(this.kind);
  final String kind;
  @override
  HomeState build() => HomeState(
    items: [
      for (var i = 0; i < 4; i++)
        MediaItem(
          id: '$kind-$i',
          title: '$kind 剧集 $i',
          cover: '',
          author: '',
          badge: '',
          ep: '全80集',
          kind: kind,
        ),
    ],
    pagination: const HomePaginationExhausted(),
  );
  @override
  Future<void> load({bool manualRefresh = false}) async {}
}

class _HomeProbe extends HomeNotifier {
  _HomeProbe() : super(usesLocalTabs: true);
  final loads = <int>[];
  @override
  Future<void> load({bool manualRefresh = false}) async {
    loads.add(state.tabIndex);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PluginManager.instance.resetForTest();
    LegadoSourceStore.instance.resetForTest();
  });
  tearDown(() {
    PluginManager.instance.resetForTest();
    LegadoSourceStore.instance.resetForTest();
  });

  testWidgets('Windows 冷启动加载沉浸首页，跳转短剧后可后退，关闭短剧时展示漫画', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final startup = StartupPreferences.instance;
    final enabled = DramaFeaturePreferences.instance.enabled;
    final before = enabled.value;
    final probe = _HomeProbe();
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      enabled.value = true;
      await startup.setDefaultPage(StartupPage.immersive);
      startup.resetForTest();
      startup.load(await SharedPreferences.getInstance());
      expect(startup.resolveDefaultPage(), StartupPage.immersive);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            homeProvider.overrideWith(() => probe),
            dramaProvider.overrideWith(() => _Wing('video')),
            windowsDramaWing.overrideWith(() => _Wing('video')),
            windowsNovelWing.overrideWith(() => _Wing('book')),
            windowsMangaWing.overrideWith(() => _Wing('manga')),
          ],
          child: MaterialApp(home: RootShell(backendStarter: () async {})),
        ),
      );
      await tester.pump();
      expect(find.byType(WindowsHongguoHome), findsOneWidget);
      expect(desktopTab.value, StartupPage.immersive.tabIndex);
      for (final label in ['小说', '听书', '漫画', '漫剧']) {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump();
        expect(find.byType(HomePage), findsOneWidget);
        expect(probe.loads.last, HomeNotifier.tabs.indexOf(label));
        desktopTab.back();
        await tester.pump();
        expect(find.byType(WindowsHongguoHome), findsOneWidget);
      }
      expect(probe.loads, [1, 5, 4, 3]);
      await tester.tap(find.text('短剧'));
      await tester.pump();
      expect(find.byType(DramaPage), findsOneWidget);
      expect(desktopTab.value, StartupPage.drama.tabIndex);
      desktopTab.back();
      await tester.pump();
      expect(find.byType(WindowsHongguoHome), findsOneWidget);
      expect(desktopTab.value, StartupPage.immersive.tabIndex);
      enabled.value = false;
      await tester.pump();
      await tester.pump();
      expect(find.text('短剧'), findsNothing);
      expect(find.text('漫剧'), findsNothing);
      expect(find.text('manga 剧集 0'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(startup.resolveDefaultPage(), StartupPage.home);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      enabled.value = before;
      desktopTab.reset(0);
      startup.resetForTest();
    }
  });

  testWidgets('沉浸首页隐藏时不扫描历史，切回后只读取一份最新快照', (t) async {
    SharedPreferences.setMockInitialValues({});
    final store = LibraryStore.instance;
    final dir = await t.runAsync(() async {
      final tmp = await Directory.systemTemp.createTemp('immersive-history-');
      Hive.init(tmp.path);
      await store.init();
      return tmp;
    });
    try {
      final idx = ValueNotifier(1);
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            windowsDramaWing.overrideWith(() => _Wing('video')),
            windowsNovelWing.overrideWith(() => _Wing('book')),
            windowsMangaWing.overrideWith(() => _Wing('manga')),
          ],
          child: MaterialApp(
            home: ValueListenableBuilder<int>(
              valueListenable: idx,
              builder: (_, i, _) => LazyIndexedStack(
                index: i,
                children: const [SizedBox(), WindowsImmersivePage()],
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      idx.value = 0;
      await t.pumpAndSettle();
      expect(find.byType(WindowsImmersivePage), findsNothing);
      final before = store.historySnapshotBuilds;
      await t.runAsync(
        () => store.addHistory({
          'id': 'sample',
          'kind': 'book',
          'title': 'Example',
          'author': '甲',
          'time': 999,
        }),
      );
      await t.runAsync(
        () => store.addHistory({
          'id': 'sample',
          'title': 'Example',
          'kind': 'book',
          'time': 1000,
          'episode': 1,
        }),
      );
      await t.pump();
      expect(store.historySnapshotBuilds, before);
      idx.value = 1;
      await t.pumpAndSettle();
      expect(store.historySnapshotBuilds, before + 1);
      expect(find.textContaining('继续阅读 · Example'), findsOneWidget);
      expect(
        t
            .widget<WindowsHongguoHome>(find.byType(WindowsHongguoHome))
            .history
            .single['author'],
        '甲',
      );
      await t.pumpWidget(const SizedBox());
    } finally {
      await t.runAsync(() async {
        await Hive.close();
        await dir!.delete(recursive: true);
      });
    }
  });
  testWidgets('切换 Legado 书源后停用默认推荐与不可用频道', (t) async {
    final legado = LegadoSourceStore.instance;
    await legado.init();
    await legado.upsertAll(const [
      LegadoBookSource(
        bookSourceUrl: 'https://example.test',
        bookSourceName: '离线测试源',
        enabled: true,
      ),
    ]);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          windowsDramaWing.overrideWith(() => _Wing('video')),
          windowsNovelWing.overrideWith(() => _Wing('book')),
        ],
        child: const MaterialApp(home: WindowsImmersivePage()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('book 剧集 0'), findsOneWidget);
    await legado.setActiveSource('https://example.test');
    await t.pumpAndSettle();
    expect(find.text('book 剧集 0'), findsNothing);
    expect(find.byTooltip('排行榜'), findsNothing);
    expect(find.text('听书'), findsNothing);
    expect(find.textContaining('离线测试源'), findsOneWidget);
    await legado.setActiveSource(null);
    await t.pumpAndSettle();
    expect(find.text('book 剧集 0'), findsOneWidget);
  });

  testWidgets('插件仅展示支持的频道，听书进入插件 audio 频道', (t) async {
    SharedPreferences.setMockInitialValues({
      'fq_active_book_source_id_v1': 'test.books',
      'fq_installed_plugins_v1': jsonEncode([
        {
          'id': 'test.books',
          'name': '插件测试源',
          'enabled': true,
          'capabilities': ['home', 'audio', 'rankings'],
        },
      ]),
    });
    await PluginManager.instance.init();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          windowsNovelWing.overrideWith(() => throw StateError('不应加载官方源')),
          windowsDramaWing.overrideWith(() => throw StateError('不应加载官方源')),
        ],
        child: const MaterialApp(home: WindowsImmersivePage()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('漫画'), findsNothing);
    expect(find.text('短剧'), findsNothing);
    expect(find.byTooltip('分类'), findsNothing);
    expect(find.byTooltip('排行榜'), findsOneWidget);
    expect(
      t.widget<WindowsHongguoHome>(find.byType(WindowsHongguoHome)).onSearch,
      isNull,
    );
    await t.tap(find.text('听书'));
    await t.pumpAndSettle();
    expect(
      t
          .widget<PluginSourceHomeBody>(find.byType(PluginSourceHomeBody))
          .initialChannelId,
      'audio',
    );
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('排行榜'));
    await t.pumpAndSettle();
    expect(find.byType(PluginSourceRankPage), findsOneWidget);
  });

  test('本地偏好优先展示最近作者，保留其他作品顺序', () {
    MediaItem book(String author) => MediaItem(
      id: author,
      title: author,
      author: author,
      cover: '',
      badge: '',
      ep: '',
      kind: 'book',
    );
    final items = [book('甲'), book('乙'), book('丙')];
    expect(
      immersivePicks(items, [
        {'author': '乙'},
      ]).map((e) => e.author),
      ['乙', '甲', '丙'],
    );
  });
  for (final size in [
    const Size(1280, 720),
    const Size(900, 600),
    const Size(640, 480),
  ]) {
    testWidgets('orbit retains both wings and all channel actions at $size', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final boundary = GlobalKey();
      final channels = <int>[];
      final opened = <MediaItem>[];
      final resumed = <MediaItem>[];
      final lastBook = MediaItem(
        id: 'recent',
        title: '最后一本小说',
        kind: 'book',
        cover: '',
        author: '',
        badge: '',
        ep: '',
      );
      final lastVideo = lastBook.copyWith(kind: 'video');
      var browseAll = 0;
      var searches = 0;
      var ranks = 0;
      var categories = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            windowsDramaWing.overrideWith(() => _Wing('video')),
            windowsNovelWing.overrideWith(() => _Wing('book')),
          ],
          child: MaterialApp(
            home: RepaintBoundary(
              key: boundary,
              child: WindowsHongguoHome(
                channels: const ['小说', '听书', '短剧', '漫剧', '漫画'],
                onChannel: channels.add,
                onBrowseAll: () => browseAll++,
                onSearch: () => searches++,
                onRank: () => ranks++,
                onCategory: () => categories++,
                onOpen: opened.add,
                recent: [('继续阅读', lastBook), ('继续观看', lastVideo)],
                onResume: resumed.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (const bool.fromEnvironment('FQAPP_CAPTURE_LAYOUT')) {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await render.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File(
            'build/hongguo-reference/orbit-${size.width.toInt()}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      expect(find.text('● 小说'), findsOneWidget);
      expect(find.text('● 短剧'), findsOneWidget);
      expect(find.text('video 剧集 0'), findsOneWidget);
      expect(find.text('book 剧集 0'), findsOneWidget);
      await tester.tap(find.text('book 剧集 0'));
      expect(opened.removeLast().kind, 'book');
      await tester.tap(find.text('video 剧集 0'));
      expect(opened.single.kind, 'video');
      await tester.tap(find.text('搜索作品、作者或作品 ID…'));
      await tester.tap(find.byTooltip('排行榜'));
      await tester.tap(find.byTooltip('分类'));
      expect([searches, ranks, categories], [1, 1, 1]);
      for (final label in ['小说', '听书', '短剧', '漫剧', '漫画']) {
        await tester.tap(find.text(label));
      }
      expect(channels, [0, 1, 2, 3, 4]);
      await tester.ensureVisible(find.text('浏览综合首页'));
      await tester.tap(find.textContaining('继续阅读'));
      await tester.tap(find.textContaining('继续观看'));
      expect(resumed, [lastBook, lastVideo]);
      await tester.tap(find.text('浏览综合首页'));
      expect(browseAll, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
