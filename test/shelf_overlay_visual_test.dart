import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/classic_shelf_layout.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';

import 'support/fakes.dart';

const _captureDirectory = String.fromEnvironment('SHELF_CAPTURE_DIR');
const _previewFont = String.fromEnvironment('SHELF_PREVIEW_FONT');
const _boundaryKey = Key('shelf-overlay-preview');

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

Future<void> _capture(WidgetTester tester, String name) async {
  if (_captureDirectory.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.5);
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
    ShelfViewStore.instance.resetForTest();
  });

  Future<void> pumpShelf(WidgetTester tester, {required bool classic}) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await _loadFonts(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            extensions: [
              if (classic)
                const AppStyleTokens.classic()
              else
                const AppStyleTokens.archive(),
            ],
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(size: const Size(390, 844), disableAnimations: true),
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
    testWidgets('$style category sheet renders from the shelf entry', (
      tester,
    ) async {
      await pumpShelf(tester, classic: classic);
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
      final allRow = tester.getRect(
        find.byKey(const ValueKey('shelf-category-option-_all')),
      );
      final unfiledRow = tester.getRect(
        find.byKey(const ValueKey('shelf-category-option-_unfiled')),
      );
      expect(allRow.height, 48);
      expect(unfiledRow.height, 48);
      expect(unfiledRow.top - allRow.top, 50);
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
      await _capture(tester, '$style-categories');
    });
  }

  testWidgets('classic layout menu renders from the shelf entry', (
    tester,
  ) async {
    await pumpShelf(tester, classic: true);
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
              find.descendant(of: item, matching: find.byType(Icon)).last,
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
    final selectedCheck = tester.getRect(
      find.descendant(
        of: layoutItems.first,
        matching: find.byIcon(Icons.check),
      ),
    );
    expect(iconLefts.first - selectedCheck.left, 26);
    expect(tester.takeException(), isNull);
    await _capture(tester, 'classic-layouts');
  });
}
