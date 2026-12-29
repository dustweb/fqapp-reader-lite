import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/classic_shelf_layout.dart';
import 'package:fqapp/services/classic_shelf_header_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/widgets/shelf/book_collection_tiles.dart';
import 'package:fqapp/widgets/shelf/shelf_design.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';
import 'package:fqapp/widgets/wenku/book_collection_layout.dart';

import 'support/fakes.dart';

const _captureDirectory = String.fromEnvironment('SHELF_CAPTURE_DIR');
const _previewFont = String.fromEnvironment('SHELF_PREVIEW_FONT');
const _boundaryKey = Key('shelf-overlay-preview');
const _covers = [
  '秋山书意-夜间.webp',
  '山水墨影.jpg',
  '竹影之韵.webp',
  '午后沙滩.jpg',
  '秋山书意-日间.webp',
  '深宫魅影.jpg',
];

// Include ancestor FittedBox transforms when comparing the actual painted labels.
Rect _paintedRect(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  return MatrixUtils.transformRect(box.getTransformTo(null), box.paintBounds);
}

void _expectSeparateBadges(WidgetTester tester, Finder cover, String number) {
  final bounds = _paintedRect(tester, cover);
  final labels = [
    for (final text in [number, '置顶', '完结'])
      _paintedRect(tester, find.text(text)),
  ];
  for (final (i, rect) in labels.indexed) {
    expect(rect.isEmpty, isFalse);
    expect(bounds.contains(rect.topLeft), isTrue);
    expect(bounds.contains(rect.bottomRight), isTrue);
    for (final other in labels.skip(i + 1)) {
      expect(rect.overlaps(other), isFalse, reason: '$rect overlaps $other');
    }
  }
}

Future<void> _loadFonts(WidgetTester tester) async {
  if (_captureDirectory.isEmpty) return;
  final disableShadows = debugDisableShadows;
  addTearDown(() => debugDisableShadows = disableShadows);
  debugDisableShadows = false;
  await tester.runAsync(() async {
    final bytes = await File(_previewFont).readAsBytes();
    for (final family in ['Roboto', 'Segoe UI']) {
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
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

Future<void> _waitForCovers(WidgetTester tester, int count) async {
  if (_captureDirectory.isEmpty) return;
  final loaded = find.descendant(
    of: find.byType(ShelfCoverImage),
    matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
  );
  for (var i = 0; i < 100 && loaded.evaluate().length < count; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  expect(loaded, findsNWidgets(count));
  await tester.pumpAndSettle();
}

Future<void> _capture(WidgetTester tester, String name, {Rect? region}) async {
  if (_captureDirectory.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  await tester.runAsync(() async {
    final image = region == null
        ? await boundary.toImage(pixelRatio: 1.5)
        : await (boundary.debugLayer! as OffsetLayer).toImage(
            region,
            pixelRatio: 1.5,
          );
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$_captureDirectory/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    setSingleChapterPrefs({'shelfLayout': 'list'});
    ShelfViewStore.instance.resetForTest();
    ClassicShelfLayout.instance.resetForTest();
    ClassicShelfHeaderPreferences.instance.resetForTest();
    directory = await Directory.systemTemp.createTemp('shelf-overlay-visual-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    for (final (index, title) in [
      '山海之间',
      '长夜星河',
      '人间烟火',
      '风起时',
      '纸上春秋',
      '远山来信',
    ].indexed) {
      await ShelfStore.instance.add(
        MediaItem(
          id: 'preview-$index',
          title: title,
          cover: '',
          author: '示例作者',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      );
    }
  });

  tearDown(() async {
    await ClassicShelfLayout.instance.whenIdle();
    await ShelfViewStore.instance.whenIdle();
    await ShelfGroupStore.instance.whenIdle();
    await Hive.close();
    await directory.delete(recursive: true);
    ClassicShelfLayout.instance.resetForTest();
    ClassicShelfHeaderPreferences.instance.resetForTest();
    ShelfViewStore.instance.resetForTest();
  });

  Future<void> pumpShelf(
    WidgetTester tester, {
    required bool classic,
    required bool dark,
    Size size = const Size(390, 844),
    double scale = 1,
    ClassicShelfHeaderStyle headerStyle = ClassicShelfHeaderStyle.minimal,
  }) async {
    await ClassicShelfHeaderPreferences.instance.setStyle(headerStyle);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await _loadFonts(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.createTheme(
            dark ? Brightness.dark : Brightness.light,
            style: classic ? AppThemeStyle.classic : AppThemeStyle.archive,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              size: size,
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: LibraryPage(cacheStore: MemoryChapterCache()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final classic in [true, false]) {
    final style = classic ? 'classic' : 'archive';
    testWidgets('$style grid unread counts replace progress and hide zero', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final records = ShelfStore.instance.records();
        for (final (index, record) in records.indexed) {
          final item = record.item.copyWith(
            cover: _captureDirectory.isEmpty
                ? ''
                : File(
                    'assets/reader/backgrounds/${_covers[index]}',
                  ).absolute.path,
          );
          if (index == 0) {
            await ShelfStore.instance.add(
              item.copyWith(ep: '共1053章', creationStatus: 0),
            );
            continue;
          }
          if (_captureDirectory.isNotEmpty) await ShelfStore.instance.add(item);
          if (index == 5) continue;
          await LibraryStore.instance.addHistory({
            'id': item.id,
            'title': item.title,
            'kind': 'book',
            'chapterCount': 150,
            'episode': [0, 68, 115, 22, 149][index],
          });
        }
      });
      final store = ShelfViewStore.instance;
      await tester.runAsync(() => store.setMode(BookCollectionMode.grid));
      await pumpShelf(tester, classic: classic, dark: false);
      expect(find.text('69/150'), findsOneWidget);
      await tester.runAsync(() => store.setShowUnreadCount(true));
      await tester.pumpAndSettle();
      for (final count in ['81', '34', '127', '1053']) {
        expect(find.text(count), findsOneWidget);
      }
      expect(find.text('完结'), findsOneWidget);
      expect(
        tester
            .getRect(find.text('完结'))
            .overlaps(tester.getRect(find.text('1053'))),
        isFalse,
      );
      expect(find.text('0'), findsNothing);
      expect(find.text('69/150'), findsNothing);
      expect(find.text('第69章 · 共150章'), findsNothing);
      expect(tester.takeException(), isNull);
      if (_captureDirectory.isNotEmpty) {
        final covers = find.byType(ShelfCoverImage);
        await _waitForCovers(tester, 6);
        final top = tester.getTopLeft(covers.first).dy;
        await _capture(
          tester,
          '$style-unread',
          region: Rect.fromLTRB(
            0,
            classic ? 0 : top - 6,
            390,
            tester.getBottomLeft(covers.last).dy + 69,
          ),
        );
      }
      if (classic) {
        await tester.runAsync(
          () => ClassicShelfLayout.instance.setLayout(
            BookshelfLayout.doubleColumn,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('81'), findsOneWidget);
        expect(find.text('完结'), findsOneWidget);
      }
      await tester.runAsync(() => store.setShowUnreadCount(false));
      await tester.pumpAndSettle();
      expect(find.text('69/150'), findsOneWidget);
      expect(find.text('81'), findsNothing);
    });

    for (final dark in [false, true]) {
      final appearance = dark ? 'dark' : 'light';
      testWidgets('$style category sheet ($appearance) renders from shelf', (
        tester,
      ) async {
        await pumpShelf(tester, classic: classic, dark: dark);
        await tester.tap(
          find.byKey(Key(classic ? 'shelf-group-chip' : 'shelf-category')),
        );
        await tester.pumpAndSettle();
        expect(find.text('书籍分类'), findsOneWidget);
        expect(find.text('新建分类'), findsOneWidget);
        final firstLabel = tester.getRect(find.text('全部书籍').last);
        for (final label in ['未分类', '按作者分类']) {
          expect(tester.getRect(find.text(label)).left, firstLabel.left);
        }
        final allRowFinder = find.byKey(
          const ValueKey('shelf-category-option-_all'),
        );
        final allRow = tester.getRect(allRowFinder);
        final unfiledRow = tester.getRect(
          find.byKey(const ValueKey('shelf-category-option-_unfiled')),
        );
        expect(allRow.height, 48);
        expect(unfiledRow.height, 48);
        expect(unfiledRow.top - allRow.top, 50);
        expect(firstLabel.left - allRow.left, 16);
        final categoryCheck = tester.getRect(
          find.descendant(
            of: allRowFinder,
            matching: find.byIcon(CupertinoIcons.check_mark),
          ),
        );
        expect(categoryCheck.left, greaterThan(firstLabel.right));
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('shelf-category-create')),
            matching: find.byIcon(CupertinoIcons.plus),
          ),
          findsOneWidget,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('glass-sheet-drag'))).height,
          lessThan(360),
        );
        expect(tester.takeException(), isNull);
        await _capture(tester, '$style-categories-$appearance');
      });
    }
  }

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets('classic layout menu ($appearance) renders from shelf', (
      tester,
    ) async {
      await pumpShelf(tester, classic: true, dark: dark);
      await tester.tap(find.byKey(const Key('shelf-layout-picker')));
      await tester.pumpAndSettle();
      for (final segment in ['grid', 'double', 'list']) {
        expect(find.byKey(Key('shelf-layout-$segment')), findsOneWidget);
      }
      final layoutItems = [
        for (final segment in ['grid', 'double', 'list'])
          find.byKey(Key('shelf-layout-$segment')),
      ];
      final iconLefts = [
        for (final item in layoutItems)
          tester
              .getRect(
                find.descendant(of: item, matching: find.byType(Icon)).first,
              )
              .left,
      ];
      final labelLefts = [
        for (final label in ['宫格', '双列', '列表'])
          tester
              .getRect(
                find.descendant(
                  of: layoutItems[['宫格', '双列', '列表'].indexOf(label)],
                  matching: find.text(label),
                ),
              )
              .left,
      ];
      expect(iconLefts[1], iconLefts[0]);
      expect(iconLefts[2], iconLefts[0]);
      expect(labelLefts[1], labelLefts[0]);
      expect(labelLefts[2], labelLefts[0]);
      for (final label in ['宫格', '双列', '列表']) {
        final item = layoutItems[['宫格', '双列', '列表'].indexOf(label)];
        expect(
          tester
              .getRect(find.descendant(of: item, matching: find.text(label)))
              .height,
          lessThan(22),
        );
      }
      final menuBounds = tester.getRect(layoutItems.first);
      expect(menuBounds.width, lessThan(150));
      expect(menuBounds.height, 44);
      expect(iconLefts.first - menuBounds.left, 16);
      final selectedLabel = tester.getRect(
        find.descendant(of: layoutItems.first, matching: find.text('宫格')),
      );
      final selectedCheck = tester.getRect(
        find.descendant(
          of: layoutItems.first,
          matching: find.byIcon(Icons.check),
        ),
      );
      expect(selectedCheck.left, greaterThan(selectedLabel.right));
      expect(tester.takeException(), isNull);
      await _capture(tester, 'classic-layouts-$appearance');
    });
  }

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets('classic assign category sheet ($appearance) renders', (
      tester,
    ) async {
      late String groupId;
      await tester.runAsync(() async {
        groupId = await ShelfGroupStore.instance.addGroup('想读');
        await ShelfGroupStore.instance.assignKeys(['book:preview-0'], groupId);
      });
      await pumpShelf(tester, classic: true, dark: dark);
      await tester.longPress(
        find.byKey(const ValueKey('shelf-grid-book:preview-0')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shelf-move-category-action')));
      await tester.pumpAndSettle();

      expect(find.text('移至分类'), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('shelf-assign-option-_unfiled')),
        findsOneWidget,
      );
      final selectedRow = find.byKey(ValueKey('shelf-assign-option-$groupId'));
      final selectedLabel = tester.getRect(
        find.descendant(of: selectedRow, matching: find.text('想读')),
      );
      final selectedCheck = tester.getRect(
        find.descendant(
          of: selectedRow,
          matching: find.byIcon(CupertinoIcons.check_mark),
        ),
      );
      expect(selectedCheck.left, greaterThan(selectedLabel.right));
      expect(find.textContaining('✓'), findsNothing);
      expect(tester.takeException(), isNull);
      await _capture(tester, 'classic-assign-$appearance');
    });
  }

  for (final style in ClassicShelfHeaderStyle.values) {
    for (final dark in [false, true]) {
      final appearance = dark ? 'dark' : 'light';
      testWidgets(
        'classic shelf header ${style.storageValue} ($appearance) renders',
        (tester) async {
          await tester.runAsync(
            () => LibraryStore.instance.accumulateReadTime(
              'preview-0',
              'book',
              12 * 60,
            ),
          );
          await pumpShelf(
            tester,
            classic: true,
            dark: dark,
            headerStyle: style,
          );
          expect(find.byKey(const Key('library-tabs')), findsOneWidget);
          expect(
            find.byKey(const Key('shelf-in-search-toggle')),
            findsOneWidget,
          );
          if (style == ClassicShelfHeaderStyle.channel) {
            expect(find.text('今日 12 分'), findsOneWidget);
          } else {
            expect(find.textContaining('今日'), findsNothing);
          }
          expect(tester.takeException(), isNull);
          await _capture(
            tester,
            'classic-shelf-header-${style.storageValue}-$appearance',
          );
        },
      );
    }
  }

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets(
      'classic shelf header minimal filter card ($appearance) omits today',
      (tester) async {
        // Tap writes run on the widget clock. Drain them below while it is
        // running, then release that queue before the real-I/O tearDown.
        addTearDown(ShelfViewStore.instance.resetForTest);
        await tester.runAsync(() async {
          await LibraryStore.instance.accumulateReadTime(
            'preview-0',
            'book',
            12 * 60,
          );
          // Active filters used to move A's today text from the row into the
          // filter card; sorting by title also keeps the grid order stable.
          await ShelfViewStore.instance.setSort(ShelfSort.title);
          for (final record in ShelfStore.instance.records()) {
            final i = int.parse(record.item.id.split('-').last);
            await ShelfStore.instance.add(
              record.item.copyWith(
                creationStatus: i.isEven ? 0 : 1,
                cover: _captureDirectory.isEmpty
                    ? ''
                    : File(
                        'assets/reader/backgrounds/${_covers[i]}',
                      ).absolute.path,
              ),
            );
          }
        });
        await pumpShelf(
          tester,
          classic: true,
          dark: dark,
          headerStyle: ClassicShelfHeaderStyle.minimal,
        );
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-filter-panel')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('classic-shelf-active-filters')),
          findsOneWidget,
        );
        expect(find.textContaining('今日'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('classic-creation-completed')));
        await tester.tap(find.byKey(const Key('classic-reading-unread')));
        await tester.pumpAndSettle();
        await completeReaderIo(tester, ShelfViewStore.instance.whenIdle);
        expect(find.text('完结'), findsNWidgets(3));
        expect(
          find.descendant(
            of: find.byKey(const Key('shelf-group-chip')),
            matching: find.text('3'),
          ),
          findsOneWidget,
        );
        expect(
          tester
              .getSize(find.byKey(const Key('classic-shelf-filter-panel')))
              .height,
          lessThan(220),
        );
        await _waitForCovers(tester, 3);
        await _capture(
          tester,
          'classic-shelf-header-minimal-filter-$appearance',
        );
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(find.text('未读 · 已完结 · 按书名'), findsOneWidget);
        await _capture(tester, 'classic-filter-summary-$appearance');
      },
    );
  }

  for (final scale in [2.5, 3.0]) {
    testWidgets(
      'classic small cover separates badges and keeps group name at ${scale}x',
      (tester) async {
        await tester.runAsync(() async {
          final shelf = ShelfStore.instance;
          final item = shelf.records().first.item.copyWith(
            ep: '共9章',
            creationStatus: 0,
            cover: _captureDirectory.isEmpty
                ? ''
                : File(
                    'assets/reader/backgrounds/${_covers.first}',
                  ).absolute.path,
          );
          await shelf.add(item);
          await shelf.setPinnedKeys([ShelfStore.keyOf(item)], pinned: true);
          await ShelfViewStore.instance.setShowUnreadCount(true);
        });
        await pumpShelf(
          tester,
          classic: true,
          dark: false,
          size: const Size(320, 568),
          scale: scale,
        );
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        await _waitForCovers(tester, 1);
        final cover = find.ancestor(
          of: find.text('置顶'),
          matching: find.byKey(const Key('bookshelf-cover')),
        );
        expect(tester.getSize(cover).width, closeTo(64, .01));
        _expectSeparateBadges(tester, cover, '9');
        final group = find.byKey(const Key('shelf-group-chip'));
        final name = find.descendant(of: group, matching: find.text('全部'));
        final count = find.descendant(of: group, matching: find.text('6'));
        expect(
          tester.renderObject<RenderParagraph>(name).didExceedMaxLines,
          isFalse,
        );
        expect(_paintedRect(tester, name).width, greaterThan(0));
        expect(
          _paintedRect(tester, name).right,
          lessThan(_paintedRect(tester, count).left),
        );
        expect(tester.getSemantics(group).label, '书架分组：全部书籍');
        expect(tester.getSemantics(group).value, '6 本');
        expect(tester.takeException(), isNull);
        await _capture(tester, 'pin-$scale');
      },
    );
  }

  testWidgets(
    'archive list separates progress, pin and completion on a small cover',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.archive,
          ),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(3),
            ),
            child: Scaffold(
              body: ShelfNovelRow(
                item: ShelfStore.instance.records().first.item.copyWith(
                  creationStatus: 0,
                ),
                badge: '1/9',
                pinned: true,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      _expectSeparateBadges(tester, find.byType(ShelfCoverImage), '1/9');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('classic shelf filter scrolls within a short screen at 2x', (
    tester,
  ) async {
    addTearDown(ShelfViewStore.instance.resetForTest);
    await pumpShelf(
      tester,
      classic: true,
      dark: false,
      size: const Size(320, 568),
      scale: 2,
    );
    final toggle = find.byKey(const Key('classic-shelf-filter-toggle'));
    final group = find.byKey(const Key('shelf-group-chip'));
    expect(
      find.descendant(of: group, matching: find.text('全部')),
      findsOneWidget,
    );
    expect(tester.getSemantics(group).label, '书架分组：全部书籍');
    expect(tester.getSemantics(group).value, '6 本');
    expect(toggle.hitTestable(), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final panel = find.byKey(const Key('classic-shelf-filter-panel'));
    expect(tester.getSize(panel).height, lessThan(260));
    final completed = find.byKey(const Key('classic-creation-completed'));
    await tester.ensureVisible(completed);
    await tester.pumpAndSettle();
    await tester.tap(completed);
    await tester.pumpAndSettle();
    await completeReaderIo(tester, ShelfViewStore.instance.whenIdle);
    expect(
      ShelfViewStore.instance.state.creation,
      ShelfCreationFilter.completed,
    );
    expect(
      find.descendant(of: group, matching: find.text('0')),
      findsOneWidget,
    );
    expect(tester.getSemantics(group).value, '0 本');
    expect(toggle.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(toggle).right,
      lessThanOrEqualTo(
        tester.getRect(find.byKey(const Key('shelf-in-search-toggle'))).left,
      ),
    );
    final reset = find.byKey(const Key('classic-shelf-filter-reset'));
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await _capture(tester, 'classic-filter-narrow-large');
    await tester.tap(reset);
    await tester.pumpAndSettle();
    await completeReaderIo(tester, ShelfViewStore.instance.whenIdle);
    expect(ShelfViewStore.instance.state.creation, ShelfCreationFilter.all);
    expect(tester.takeException(), isNull);
  });
}
