import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/reader_tap_zones.dart';
import 'package:fqapp/widgets/reader/reader_tap_zone_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Future<List<ReaderTapZoneAction>?>> openEditor(
    WidgetTester tester,
    List<ReaderTapZoneAction> initial, {
    Size size = const Size(390, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<List<ReaderTapZoneAction>?>? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () {
              result = showReaderTapZoneEditor(
                context: context,
                initialZones: initial,
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return result!;
  }

  testWidgets('tapping a cell and picking an action changes that cell', (
    tester,
  ) async {
    final pending = await openEditor(tester, defaultReaderTapZones);
    // Top-left cell shows 上一页; change it to 下一章.
    await tester.tap(find.text('上一页').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('下一章'));
    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    final zones = await pending;
    expect(zones, isNotNull);
    expect(zones![0], ReaderTapZoneAction.nextChapter);
    expect(zones.sublist(1), defaultReaderTapZones.sublist(1));
  });

  for (final size in [const Size(320, 560), const Size(568, 320)]) {
    testWidgets('small editor can select the last action and save at $size', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final pending = await openEditor(
        tester,
        defaultReaderTapZones,
        size: size,
      );
      Future<void> choose(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await choose(find.text('单手模式'));
      await choose(find.text('下一页').first);
      await choose(find.text(ReaderTapZoneAction.toggleNarration.label));
      await choose(find.text('完成'));
      expect(await pending, [
        ReaderTapZoneAction.toggleNarration,
        ...oneHandReaderTapZones.skip(1),
      ]);
    });
  }

  testWidgets('one-hand preset turns both side columns into next page', (
    tester,
  ) async {
    final pending = await openEditor(tester, defaultReaderTapZones);
    await tester.tap(find.text('单手模式'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('左上，下一页'), findsOneWidget);
    expect(find.bySemanticsLabel('正中，菜单'), findsOneWidget);
    expect(find.bySemanticsLabel('右下，下一页'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(await pending, oneHandReaderTapZones);
  });

  testWidgets('fullscreen preset turns every cell but the center into next '
      'page', (tester) async {
    final pending = await openEditor(tester, defaultReaderTapZones);
    await tester.tap(find.text('全屏翻页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(await pending, fullscreenReaderTapZones);
  });

  testWidgets('closing without 完成 discards the edits', (tester) async {
    final pending = await openEditor(tester, defaultReaderTapZones);
    await tester.tap(find.text('单手模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(await pending, isNull);
  });

  testWidgets('no-menu grid regains a menu zone in the center on 完成', (
    tester,
  ) async {
    final allNext = List<ReaderTapZoneAction>.filled(
      9,
      ReaderTapZoneAction.nextPage,
    );
    final pending = await openEditor(tester, allNext);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    final zones = await pending;
    expect(zones, isNotNull);
    expect(zones![4], ReaderTapZoneAction.menu);
  });
}
