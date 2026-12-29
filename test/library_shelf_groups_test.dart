import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';

import 'package:fqapp/widgets/shelf/shelf_folder_preview.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';

import 'support/fakes.dart';

/// 书架分组：三 tab 共用归属、作者分类、移出保留归属、删本地书清归属、
/// 分组未就绪只读。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    setSingleChapterPrefs({'shelfLayout': 'list'});
    ShelfViewStore.instance.resetForTest();
    directory = await Directory.systemTemp.createTemp('fqapp-shelf-groups-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
  });

  tearDown(() async {
    await ShelfGroupStore.instance.whenIdle();
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await directory.delete(recursive: true);
    } catch (_) {
      // Temp directory cleanup is noise.
    }
  });

  final groups = ShelfGroupStore.instance;
  final view = ShelfViewStore.instance;

  Future<String> seed(WidgetTester tester) async {
    view.resetForTest();
    late String folder;
    await tester.binding.setSurfaceSize(const Size(390, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() async {
      await ShelfStore.instance.add(_item('a', title: '山中来信'));
      await ShelfStore.instance.add(_item('b', title: '独立小说'));
      await ShelfStore.instance.add(_item('c', title: '另一部小说'));
      await ShelfStore.instance.togglePin(_item('b'));
      await groups.importGroups(
        names: ['在读', '空文件夹'],
        assignments: {'book:a': '在读'},
      );
      folder = groups.groups.keys.first;
    });
    return folder;
  }

  Finder cell(String id) => find.byKey(ValueKey('shelf-folder-$id'));
  Finder book(String id) => find.byKey(ValueKey('shelf-book-book:$id'));
  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  for (final (width, scale) in [
    (260.0, 1.0),
    (320.0, 1.2),
    (320.0, 1.35),
    (320.0, 2.0),
  ]) {
    testWidgets('文件夹标题与置顶按钮不挤占空间 $width / $scale', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(
        () => groups.importGroups(names: ['科幻'], assignments: {}),
      );
      final id = groups.groups.keys.first;
      setSingleChapterPrefs({
        'shelfShowFolders': true,
        'shelfLayout': 'grid',
        'shelfGridDensity': 'small',
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const LibraryPage(),
        ),
      );
      await tester.pumpAndSettle();
      final pin = find.byKey(ValueKey('shelf-folder-pin-$id'));
      final title = find.descendant(of: cell(id), matching: find.text('科幻'));
      expect(tester.takeException(), isNull);
      expect(tester.getSize(pin), const Size(48, 48));
      expect(
        tester.getBottomRight(pin).dy,
        lessThanOrEqualTo(tester.getTopLeft(title).dy),
      );
      final box = tester.renderObject<RenderBox>(title);
      expect(box.constraints.maxWidth, tester.getSize(cell(id)).width);
      await tester.runAsync(() async {
        await tester.tap(pin);
        await groups.whenIdle();
      });
      await tester.pumpAndSettle();
      expect(groups.pinnedAt(id), isNotNull);
      expect(view.state.category, '_all');
    });
  }

  testWidgets('经典宫格切换未读章数后，文件夹与普通书的封面尺寸始终相同', (tester) async {
    final id = await seed(tester);
    setSingleChapterPrefs({
      'shelfShowFolders': true,
      'classic_bookshelf_layout': 0,
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [const AppStyleTokens.classic()]),
        home: const LibraryPage(),
      ),
    );
    await tester.pumpAndSettle();
    for (final show in [false, true]) {
      await view.setShowUnreadCount(show);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(
          find.descendant(
            of: cell(id),
            matching: find.byType(ShelfFolderPreview),
          ),
        ),
        tester.getSize(find.byKey(const Key('bookshelf-cover')).first),
      );
    }
  });

  testWidgets('三种布局在一至四本时的封面位置和空位，换书不复用旧图', (tester) async {
    final items = [
      for (final id in ['a', 'b', 'c', 'd']) _item(id),
    ];
    Future<void> render(ShelfFolderStyle style, List<MediaItem> books) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 100,
              height: 140,
              child: ShelfFolderPreview(style: style, books: books),
            ),
          ),
        ),
      );
    }

    final preview = find.byType(ShelfFolderPreview);
    final covers = find.byType(ShelfCoverImage);
    Rect rect(String id) => tester.getRect(
      find.byWidgetPredicate((w) => w is ShelfCoverImage && w.item.id == id),
    );
    for (final style in ShelfFolderStyle.values) {
      for (int n = 1; n <= 4; n++) {
        await render(style, items.take(n).toList());
        expect(covers, findsNWidgets(n));
        final frame = tester.getRect(preview);
        if (style == ShelfFolderStyle.stacked) {
          if (n > 1) {
            expect(rect('a').overlaps(rect('b')), isTrue);
            expect(rect('a').top, greaterThan(rect('b').top));
          } else {
            expect(rect('a').center, frame.center);
          }
        } else {
          expect(
            rect('a').left - frame.left,
            style == ShelfFolderStyle.grid ? 8 : 0,
          );
          if (n >= 2) expect(rect('b').left, greaterThan(rect('a').right));
          if (n >= 3) expect(rect('c').top, greaterThan(rect('a').bottom));
          if (n >= 4) {
            expect(rect('d').topLeft, Offset(rect('b').left, rect('c').top));
          }
        }
      }
      await render(style, [items.first]);
      final oldImage = tester.element(covers);
      await render(style, [items.last]);
      expect(oldImage.mounted, isFalse);
    }
  });

  testWidgets('换书后等待新封面时不显示旧书图片', (tester) async {
    Future<void> show(MediaItem item) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 100,
              height: 140,
              child: ShelfFolderPreview(
                style: ShelfFolderStyle.grid,
                books: [item],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await show(_item('a'));
    final cover = find.byType(ShelfCoverImage);
    final width = tester.getSize(cover).width;
    final ratio = MediaQuery.devicePixelRatioOf(tester.element(cover));
    Future<Completer<ImageInfo>> delay(String path) async {
      final provider = shelfCoverImageProvider(path, width, ratio);
      final key = await provider.obtainKey(ImageConfiguration.empty);
      final result = Completer<ImageInfo>();
      imageCache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(result.future),
      );
      addTearDown(() => imageCache.evict(key));
      return result;
    }

    final a = _item('a').copyWith(cover: '/folder-a.png');
    final b = _item('b').copyWith(cover: '/folder-b.png');
    final first = await delay(a.cover);
    final second = await delay(b.cover);
    final bitmap = (await tester.runAsync(
      () => createTestImage(width: 4, height: 4, cache: false),
    ))!;
    addTearDown(bitmap.dispose);
    first.complete(ImageInfo(image: bitmap.clone()));
    await show(a);
    final artwork = find.descendant(
      of: cover,
      matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
    );
    expect(artwork, findsOneWidget);
    await show(b);
    expect(artwork, findsNothing);
    second.complete(ImageInfo(image: bitmap.clone()));
    await tester.pumpAndSettle();
    expect(artwork, findsOneWidget);
  });

  testWidgets('宫格文件夹最多预览四本，切换样式保留数量和空组', (tester) async {
    final id = await seed(tester);
    await tester.runAsync(() async {
      for (final key in ['d', 'e']) {
        await ShelfStore.instance.add(_item(key));
      }
      await groups.assignKeys(['book:b', 'book:c', 'book:d', 'book:e'], id);
      await LibraryStore.instance.addHistory({
        'id': 'b',
        'kind': 'book',
        'title': '独立小说',
        'time': DateTime.now().millisecondsSinceEpoch,
      });
    });
    setSingleChapterPrefs({'shelfShowFolders': true, 'shelfLayout': 'grid'});
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    final preview = find.descendant(
      of: cell(id),
      matching: find.byType(ShelfFolderPreview),
    );
    expect(
      tester.widget<ShelfFolderPreview>(preview).style,
      ShelfFolderStyle.grid,
    );
    List<String> bookIds() => tester
        .widget<ShelfFolderPreview>(preview)
        .books!
        .map((item) => item.id)
        .toList();
    await view.setSort(ShelfSort.title);
    await tester.pumpAndSettle();
    expect(bookIds(), ['b', 'd', 'e', 'c']);
    await view.setFilter(ShelfReadingFilter.unread);
    await tester.pumpAndSettle();
    expect(bookIds(), ['d', 'e', 'c', 'a']);
    await view.setFilter(ShelfReadingFilter.all);
    await tester.pumpAndSettle();
    for (final style in ShelfFolderStyle.values.reversed) {
      final picked = showShelfFolderStyles(tester.element(cell(id)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(style.label));
      await tester.pumpAndSettle();
      await picked;
      expect(tester.widget<ShelfFolderPreview>(preview).style, style);
      expect(
        find.descendant(of: cell(id), matching: find.byType(ShelfCoverImage)),
        findsNWidgets(4),
      );
      expect(
        find.descendant(of: cell(id), matching: find.text('5 本')),
        findsOneWidget,
      );
      expect(find.text('0 本'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('默认平铺，分类开关持久化；同屏不重复，置顶只调整文件夹', (tester) async {
    final id = await seed(tester);
    final empty = groups.groups.keys.last;
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(book('a'), findsOneWidget);
    expect(cell(id), findsNothing);
    await tap(tester, 'shelf-category');
    await tap(tester, 'shelf-folder-toggle');
    await view.whenIdle();
    await view.load();
    expect(view.state.showFolders, isTrue);
    expect(cell(id), findsOneWidget);
    expect(cell(empty), findsOneWidget);
    expect(book('a'), findsNothing);
    expect(book('b'), findsOneWidget);
    expect(
      tester.getTopLeft(cell(empty)).dy,
      greaterThan(tester.getTopLeft(book('b')).dy),
    );
    for (final target in [id, empty, empty]) {
      await tester.runAsync(() async {
        await tester.tap(find.byKey(ValueKey('shelf-folder-pin-$target')));
        await groups.whenIdle();
      });
      await tester.pumpAndSettle();
      final first = groups.pinnedAt(empty) != null ? empty : id;
      expect(
        tester.getTopLeft(cell(first)).dy,
        lessThan(tester.getTopLeft(book('b')).dy),
      );
    }
    expect(groups.pinnedAt(id), isNotNull);
    expect(groups.pinnedAt(empty), isNull);
    expect(
      ShelfStore.instance.records().singleWhere((e) => e.item.id == 'b').pinned,
      isTrue,
    );
    await tap(tester, 'shelf-category');
    await tap(tester, 'shelf-folder-toggle');
    expect(book('a'), findsOneWidget);
    expect(cell(id), findsNothing);
  });

  testWidgets('多选只操作当前层；返回先退编辑，再退文件夹；空组可进可退', (tester) async {
    final id = await seed(tester);
    await view.setShowFolders(true);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.longPress(book('b'));
    await tester.pumpAndSettle();
    await tap(tester, 'shelf-select-all');
    expect(find.text('已选择 2 本'), findsOneWidget);
    await tester.tap(cell(id));
    await tester.pumpAndSettle();
    expect(book('a'), findsNothing);
    await tap(tester, 'shelf-edit-done');
    await tester.tap(cell(id));
    await tester.pumpAndSettle();
    expect(book('a'), findsOneWidget);
    expect(book('b'), findsNothing);
    await tester.longPress(book('a'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(book('a'), findsOneWidget);
    expect(find.byKey(const Key('shelf-edit-done')), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(cell(id), findsOneWidget);
    await tester.tap(cell(groups.groups.keys.last));
    await tester.pumpAndSettle();
    expect(find.text('文件夹暂无书籍'), findsOneWidget);
    await tap(tester, 'shelf-folder-back');
    expect(cell(id), findsOneWidget);
  });

  for (final style in ['minimal', 'channel']) {
    testWidgets('经典 $style 的文件夹计数跟随当前结果，清除筛选留在组内', (tester) async {
      final id = await seed(tester);
      setSingleChapterPrefs({
        'shelfShowFolders': true,
        'classic_shelf_header_style': style,
        'classic_bookshelf_layout': 2,
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: [const AppStyleTokens.classic()]),
          home: const LibraryPage(),
        ),
      );
      await tester.pumpAndSettle();
      Finder count(int n) => find.descendant(
        of: find.byKey(const Key('shelf-group-chip')),
        matching: find.text('$n'),
      );
      expect(count(3), findsOneWidget);
      await tester.tap(cell(id));
      await tester.pumpAndSettle();
      expect(count(1), findsOneWidget);
      await view.setFilter(ShelfReadingFilter.finished);
      await tester.pumpAndSettle();
      expect(count(0), findsOneWidget);
      await tap(tester, 'classic-shelf-clear-filters');
      expect(view.state.category, id);
      expect(count(1), findsOneWidget);
      expect(find.text('山中来信'), findsOneWidget);
      await tap(tester, 'shelf-folder-back');
      await tester.tap(cell(groups.groups.keys.last));
      await tester.pumpAndSettle();
      expect(count(0), findsOneWidget);
    });
  }

  Future<void> removeSelected(WidgetTester tester) async {
    await tester.runAsync(() async {
      final removed = Completer<void>();
      final changes = ShelfStore.instance.listenable;
      void onChanged() => removed.complete();
      changes.addListener(onChanged);
      try {
        await tester.tap(find.byKey(const Key('shelf-remove-action')));
        await removed.future.timeout(const Duration(seconds: 5));
      } finally {
        changes.removeListener(onChanged);
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets('作品状态刷新后全选和移出不会误删刚隐藏的选择', (tester) async {
    final store = ShelfStore.instance;
    view.resetForTest();
    final a = _item('a').copyWith(creationStatus: 1);
    final b = _item('b').copyWith(creationStatus: 1);
    await tester.runAsync(() async {
      await store.add(a);
      await store.add(b);
    });
    await view.setCreation(ShelfCreationFilter.ongoing);
    await tester.pumpWidget(
      MaterialApp(home: LibraryPage(cacheStore: MemoryChapterCache())),
    );
    await tester.pumpAndSettle();
    await tester.longPress(book('a'));
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 本'), findsOneWidget);

    // A deliberate filter switch still keeps selections on a flat shelf.
    await view.setCreation(ShelfCreationFilter.completed);
    await tester.pumpAndSettle();
    expect(book('a'), findsNothing);
    await tester.runAsync(() => store.togglePin(b));
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 本'), findsOneWidget);
    await view.setCreation(ShelfCreationFilter.ongoing);
    await tester.pumpAndSettle();
    expect(book('a'), findsOneWidget);

    await tester.runAsync(() => store.backfillMetadata(a, creationStatus: 0));
    await tester.pumpAndSettle();
    expect(book('a'), findsNothing);
    expect(book('b'), findsOneWidget);
    expect(find.text('已选择 0 本'), findsOneWidget);
    await tap(tester, 'shelf-select-all');
    expect(find.text('已选择 1 本'), findsOneWidget);
    await removeSelected(tester);
    expect(store.recordOf(a)?.item.creationStatus, 0);
    expect(store.recordOf(b), isNull);
  });

  testWidgets('收起搜索后全选和移出只处理根目录可见的小说', (tester) async {
    final id = await seed(tester);
    await view.setShowFolders(true);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tap(tester, 'shelf-in-search-toggle');
    await tester.enterText(find.byKey(const Key('shelf-search-input')), '山中');
    await tester.pumpAndSettle();
    await tester.longPress(book('a'));
    await tester.pumpAndSettle();
    await tap(tester, 'shelf-in-search-toggle');
    expect(book('a'), findsNothing);
    expect(cell(id), findsOneWidget);
    expect(find.text('已选择 0 本'), findsOneWidget);
    await tap(tester, 'shelf-select-all');
    expect(find.text('已选择 2 本'), findsOneWidget);
    await removeSelected(tester);
    expect(ShelfStore.instance.records().map((r) => r.item.id), ['a']);
    expect(groups.groupOfKey('book:a'), id);
  });

  testWidgets('编辑时切换分类或筛选会清理不可见的选择', (tester) async {
    final id = await seed(tester);
    await view.setShowFolders(true);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(cell(id));
    await tester.pumpAndSettle();
    await tester.longPress(book('a'));
    await tester.pumpAndSettle();
    await tap(tester, 'shelf-category');
    await tap(tester, 'shelf-category-option-_all');
    expect(find.text('已选择 0 本'), findsOneWidget);
    await tap(tester, 'shelf-select-all');
    expect(find.text('已选择 2 本'), findsOneWidget);
    await view.setFilter(ShelfReadingFilter.finished);
    await tester.pumpAndSettle();
    await view.setFilter(ShelfReadingFilter.all);
    await tester.pumpAndSettle();
    expect(find.text('已选择 0 本'), findsOneWidget);
  });

  testWidgets('搜索直达组内小说，筛选隐藏空组，历史页不折叠，删除分组后恢复平铺', (tester) async {
    final id = await seed(tester);
    await view.setShowFolders(true);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tap(tester, 'shelf-in-search-toggle');
    await tester.enterText(find.byKey(const Key('shelf-search-input')), '山中');
    await tester.pumpAndSettle();
    expect(book('a'), findsOneWidget);
    expect(book('b'), findsNothing);
    expect(cell(id), findsNothing);
    await tap(tester, 'shelf-search-close');
    await view.setFilter(ShelfReadingFilter.unread);
    await tester.pumpAndSettle();
    expect(cell(groups.groups.keys.last), findsNothing);
    expect(cell(id), findsOneWidget);
    await tester.tap(find.text('浏览历史'));
    await tester.pumpAndSettle();
    expect(cell(id), findsNothing);
    await tester.tap(
      find
          .descendant(
            of: find.byKey(const Key('library-tabs')),
            matching: find.text('书架'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(cell(id));
    await tester.pumpAndSettle();
    await tester.runAsync(() => groups.removeGroup(id));
    await tester.pumpAndSettle();
    expect(book('a'), findsOneWidget);
    expect(book('b'), findsOneWidget);
    expect(find.byKey(const Key('shelf-folder-back')), findsNothing);
  });

  testWidgets('只有空文件夹的书架在窄屏墨水屏固定宫格仍可打开和返回', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final before = einkModeNotifier.value;
    addTearDown(() => einkModeNotifier.value = before);
    einkModeNotifier.value = true;
    setSingleChapterPrefs({
      'shelfShowFolders': true,
      'shelfLayout': 'grid',
      'shelfGridDensity': '3x4',
    });
    await tester.runAsync(
      () => groups.importGroups(names: ['长' * 30], assignments: {}),
    );
    final id = groups.groups.keys.single;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light, einkMode: true),
        home: const LibraryPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: cell(id), matching: find.text('0 本')),
      findsOneWidget,
    );
    await tester.tap(cell(id));
    await tester.pumpAndSettle();
    expect(find.text('文件夹暂无书籍'), findsOneWidget);
    await tap(tester, 'shelf-folder-back');
    expect(cell(id), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (style, layout, mode) in [
    (const AppStyleTokens.classic(), 0, 'list'),
    (const AppStyleTokens.minimal(), 1, 'list'),
    (const AppStyleTokens.study(), 2, 'list'),
    for (final mode in ['grid', 'shelfGrid', 'shelfList'])
      (const AppStyleTokens.archive(), 0, mode),
  ]) {
    testWidgets('同屏布局 ${style.style.name} / $layout / $mode', (tester) async {
      final id = await seed(tester);
      await tester.runAsync(() => groups.setPinned(id, true));
      setSingleChapterPrefs({
        'shelfShowFolders': true,
        'classic_bookshelf_layout': layout,
        'classic_shelf_header_style': ['minimal', 'channel', 'pills'][layout],
        'shelfLayout': mode,
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark().copyWith(extensions: [style]),
          home: const LibraryPage(),
        ),
      );
      await tester.pumpAndSettle();
      expect(cell(id), findsOneWidget);
      // 文字封面可在文件夹缩略图中显示书名，根目录不能重复展示独立书籍。
      for (final prefix in ['book', 'grid', 'double', 'list']) {
        expect(find.byKey(ValueKey('shelf-$prefix-book:a')), findsNothing);
      }
      final titles = find.text('山中来信');
      expect(
        find.descendant(of: cell(id), matching: titles),
        findsNWidgets(titles.evaluate().length),
      );
      await tester.ensureVisible(cell(id));
      await tester.pumpAndSettle();
      await tester.tap(cell(id));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shelf-folder-back')), findsOneWidget);
      await tap(tester, 'shelf-folder-back');
      expect(cell(id), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('分组作用于书架 / 浏览历史 / 收藏三个 tab', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late String group;
    await tester.runAsync(() async {
      await ShelfStore.instance.add(_item('shelf-book', title: '书架的书'));
      await ShelfStore.instance.add(
        _item('video-book', title: '收藏的短剧', kind: 'video'),
      );
      await LibraryStore.instance.addHistory({
        'id': 'history-book',
        'kind': 'book',
        'title': '历史的书',
        'time': DateTime.now().millisecondsSinceEpoch,
      });
      group = await ShelfGroupStore.instance.addGroup('想读');
      await ShelfGroupStore.instance.assignKeys([
        'book:shelf-book',
        'book:history-book',
        'video:video-book',
      ], group);
    });
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await _chooseCategory(tester, '想读');
    // 书架 tab 收全部媒介:该分组下的书与短剧同页出现(收藏 tab 仍只放视频)。
    expect(
      _rowKeys(tester),
      unorderedEquals(<String>[
        'shelf-book-video:video-book',
        'shelf-book-book:shelf-book',
      ]),
    );

    await tester.tap(find.text('浏览历史'));
    await tester.pumpAndSettle();
    await _chooseCategory(tester, '想读');
    expect(_rowKeys(tester), ['shelf-book-book:history-book']);

    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    await _chooseCategory(tester, '想读');
    expect(_rowKeys(tester), ['shelf-book-video:video-book']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('按作者自动分类', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() async {
      await ShelfStore.instance.add(_item('a', title: '甲书', author: '作者甲'));
      await ShelfStore.instance.add(_item('b', title: '乙书', author: '作者乙'));
    });
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('shelf-category')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('category-by-author')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('category-author-作者甲')));
    await tester.pumpAndSettle();
    expect(_rowKeys(tester), ['shelf-book-book:a']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('移出书架保留分组归属', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late String group;
    await tester.runAsync(() async {
      await ShelfStore.instance.add(_item('a', title: '甲书'));
      group = await ShelfGroupStore.instance.addGroup('想读');
      await ShelfGroupStore.instance.assignKeys(['book:a'], group);
    });
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.longPress(find.byKey(const ValueKey('shelf-book-book:a')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('shelf-remove-action')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(ShelfStore.instance.records(), isEmpty);
    expect(ShelfGroupStore.instance.groupOfKey('book:a'), group);
  });

  testWidgets('删除本地导入书同时清理分组归属', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late String group;
    await tester.runAsync(() async {
      await ShelfStore.instance.add(_item('local_1_ab', title: '本地书'));
      group = await ShelfGroupStore.instance.addGroup('想读');
      await ShelfGroupStore.instance.assignKeys(['book:local_1_ab'], group);
    });
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.longPress(
      find.byKey(const ValueKey('shelf-book-book:local_1_ab')),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final removed = Completer<void>();
      void onChanged() {
        if (!removed.isCompleted) removed.complete();
      }

      final changes = ShelfGroupStore.instance.listenable;
      changes.addListener(onChanged);
      try {
        await tester.tap(find.byKey(const Key('shelf-remove-action')));
        // The assignment changes only after its Hive write and flush finish.
        await removed.future;
      } finally {
        changes.removeListener(onChanged);
      }
    });
    await tester.pumpAndSettle();
    expect(ShelfStore.instance.records(), isEmpty);
    expect(
      ShelfGroupStore.instance.groupOfKey('book:local_1_ab'),
      ShelfGroupStore.unfiled,
    );
  });

  testWidgets('分组未就绪时分类弹层只读且不写回', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() async {
      await ShelfStore.instance.add(_item('a', title: '甲书'));
      await Hive.box<dynamic>(ShelfGroupStore.boxName).close();
    });
    expect(ShelfGroupStore.instance.isReady, isFalse);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('shelf-category')));
    await tester.pumpAndSettle();
    expect(find.text('分类暂不可用，请稍后再试'), findsOneWidget);
    // 只读弹层只提供「全部书籍」，不产生分类写入。
    await tester.tap(find.text('全部书籍').last);
    await tester.pumpAndSettle();
    expect(
      (await SharedPreferences.getInstance()).getString('shelfCategory'),
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('分组未就绪时持久化的组分类降级为全部，不筛空页面', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // 上次会话持久化的组分类还在，但这次分组仓库打不开。
    setSingleChapterPrefs({'shelfLayout': 'list', 'shelfCategory': 'gabc-12'});
    ShelfViewStore.instance.resetForTest();
    await tester.runAsync(() async {
      await ShelfStore.instance.add(_item('a', title: '甲书'));
      await Hive.box<dynamic>(ShelfGroupStore.boxName).close();
    });
    expect(ShelfGroupStore.instance.isReady, isFalse);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    // 未就绪时 `groupOfKey` 恒为 `_unfiled`，持久化的组 id 永远匹配不到；
    // 页面必须安全降级为「全部书籍」，而不是整页为空（design D-M4）。
    expect(find.byKey(const ValueKey('shelf-book-book:a')), findsOneWidget);
    expect(find.text('全部书籍'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

List<String> _rowKeys(WidgetTester tester) {
  final keys = <String>{};
  for (final element in find.byType(Text).evaluate()) {
    element.visitAncestorElements((ancestor) {
      final key = ancestor.widget.key;
      if (key is ValueKey<String> && key.value.startsWith('shelf-book-')) {
        keys.add(key.value);
        return false;
      }
      return true;
    });
  }
  return keys.toList();
}

Future<void> _chooseCategory(WidgetTester tester, String name) async {
  await tester.tap(find.byKey(const Key('shelf-category')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(name));
  await tester.pumpAndSettle();
}

Widget _app() => const MaterialApp(home: LibraryPage());

MediaItem _item(
  String id, {
  String? title,
  String kind = 'book',
  String author = '测试作者',
}) => MediaItem(
  id: id,
  title: title ?? id,
  cover: '',
  author: author,
  badge: '',
  ep: '120',
  kind: kind,
);
