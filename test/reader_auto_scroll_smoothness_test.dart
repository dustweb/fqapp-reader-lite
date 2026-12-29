import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';
import 'package:fqapp/widgets/reader/reader_scroll_controller.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('周期性丢帧后自动阅读不持续变慢', (tester) async {
    final controller = ReaderScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SingleChildScrollView(
          controller: controller,
          child: const SizedBox(height: 2000),
        ),
      ),
    );
    // 120 Hz, 750 dp per 10 seconds, with every fifth tick spanning four frames.
    for (var i = 0; i < 150; i++) {
      for (final ticks in [1, 1, 1, 1, 4]) {
        controller.advance(ticks * .625);
      }
    }
    for (var i = 0; i < 16; i++) {
      controller.advance(.625);
    }
    expect(controller.offset, closeTo(760, 1 / tester.view.devicePixelRatio));
    controller.stopAutoScroll();

    // Adjacent long frames must not amplify the second jump. After
    // recovery, a sustained switch to 60 Hz and back must not lose travel.
    final before = controller.offset;
    for (final ticks in [1, 1, 6, 6]) {
      final previous = controller.offset;
      controller.advance(ticks.toDouble());
      expect(controller.offset - previous, lessThan(ticks == 6 ? 6 : 2));
    }
    for (final ticks in [1, 2, 1]) {
      for (var i = 0; i < 20; i++) {
        controller.advance(ticks.toDouble());
      }
    }
    expect(
      controller.offset - before,
      closeTo(94, 1 / tester.view.devicePixelRatio),
    );
    controller.stopAutoScroll();
  });

  Future<ReaderScrollController> openTwoChapters(
    WidgetTester tester, {
    required bool joined,
  }) async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'reader_page_mode': 'scroll',
      'reader_auto_read_page_mode': 'scroll',
      'reader_auto_turn_seconds': 10,
      'reader_scroll_chapter_mode': joined ? 'joined' : 'replace',
    });
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ReaderPage(
          bookId: 'two-chapters',
          title: '跨章测试',
          chapters: [
            Chapter(itemId: 'c1', title: '第一章', volumeName: '正文'),
            Chapter(itemId: 'c2', title: '第二章', volumeName: '正文'),
          ],
          startIndex: 0,
          readerStore: MemoryReaderStore(),
          chapterCache: MemoryChapterCache(),
          chapterLoader: (chapter) async => joined && chapter.itemId == 'c2'
              ? '全书完。'
              : '${chapter.title}，清晨的风从窗边吹来，带着山间草木的清香。\n\n' * 40,
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const ValueKey('reader-page-surface')));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const ValueKey('reader-classic-auto-entry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final list = find.byKey(
      ValueKey(
        joined ? 'reader-joined-paragraph-list' : 'reader-paragraph-list',
      ),
    );
    return tester.widget<ScrollView>(list).controller!
        as ReaderScrollController;
  }

  testWidgets('连章末章不足一屏时抵达书尾停止自动滚动', (tester) async {
    final controller = await openTwoChapters(tester, joined: true);
    final joined = tester.state<ReaderJoinedScrollState>(
      find.byType(ReaderJoinedScroll),
    );
    final end = controller.position.maxScrollExtent;
    expect(joined.chapterAt(1), isNotNull);
    expect(joined.chapterStart(1), greaterThan(end));
    controller.jumpTo(end - 2);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, closeTo(end, .01));
    expect(controller.position.isScrollingNotifier.value, isFalse);
    expect(find.text('没有下一页'), findsOneWidget);
  });

  testWidgets('单章越界换章后手指仍按住时不重启自动滚动', (tester) async {
    final controller = await openTwoChapters(tester, joined: false);
    controller.jumpTo(controller.position.maxScrollExtent - 10);
    final finger = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('reader-page-surface'))),
    );
    await finger.moveBy(const Offset(0, -50));
    await tester.pump();
    await finger.moveBy(const Offset(0, -120));
    for (var i = 0; i < 35; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(controller.offset, closeTo(0, .01));
    await finger.up();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, greaterThan(0));
  });

  testWidgets('自动滚动分摊偶发长帧，手势接管后不补走旧位移', (tester) async {
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = ReaderScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SingleChildScrollView(
          controller: controller,
          child: const SizedBox(height: 1000),
        ),
      ),
    );
    double advance(double delta) {
      final before = controller.offset;
      controller.advance(delta);
      return controller.offset - before;
    }

    // A six-frame gap should not move all six steps at once. Subsequent
    // frames catch up gradually, with no drift in the total distance.
    expect(advance(1), 1);
    expect(advance(1), 1);
    expect(advance(6), 2);
    for (var i = 0; i < 16; i++) {
      expect(advance(1), inInclusiveRange(0.99, 1.34));
    }
    expect(controller.offset, closeTo(24, 1e-6));
    expect(advance(1), closeTo(1, 1e-6));

    expect(advance(100), closeTo(2, 1e-6));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(Scrollable)),
    );
    await tester.pump();
    expect(advance(1), 0);
    await gesture.cancel();
    await tester.pumpAndSettle();
    for (var i = 0; i < 5; i++) {
      expect(advance(1), closeTo(1, 1e-6));
    }
    controller.stopAutoScroll();
  });

  testWidgets('非整数倍率下慢速滚动保留余量，拖动换向不漂移并能抵达小数边界', (tester) async {
    const scale = 2.625;
    tester.view.devicePixelRatio = scale;
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = ReaderScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SingleChildScrollView(
          controller: controller,
          child: const SizedBox(height: 900.2, child: Text('正文')),
        ),
      ),
    );
    final text = find.text('正文');
    final top = tester.getTopLeft(text).dy;
    for (var i = 1; i <= 60; i++) {
      controller.advance(0.05);
      await tester.pump();
      final moved = (top - tester.getTopLeft(text).dy) * scale;
      expect(moved, closeTo((i * 0.05 * scale).round(), 1e-6));
    }
    controller.stopAutoScroll();
    expect(controller.position.isScrollingNotifier.value, isFalse);

    // A restored text anchor need not lie on a physical pixel. The first
    // movement must translate every line by the same whole pixel count.
    controller.jumpTo(10.15);
    await tester.pump();
    final restored = controller.offset;
    controller.advance(1 / scale);
    await tester.pump();
    expect((controller.offset - restored) * scale, closeTo(1, 1e-6));
    controller.stopAutoScroll();

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(Scrollable)),
    );
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    final start = controller.offset;
    final shift = (start - restored) * scale;
    expect(shift, closeTo(shift.round(), 1e-6));
    for (final dy in [-0.1, 0.1]) {
      for (var i = 1; i <= 20; i++) {
        await gesture.moveBy(Offset(0, dy));
        await tester.pump();
        final expected = dy < 0 ? i * 0.1 : (20 - i) * 0.1;
        expect(controller.offset - start, closeTo(expected, 0.5 / scale));
      }
    }
    await gesture.cancel();
    await tester.pumpAndSettle();
    final end = controller.position.maxScrollExtent;
    controller.jumpTo(end - 0.4);
    for (var i = 0; i < 12; i++) {
      controller.advance(0.05);
    }
    expect(controller.offset, end);
    controller.stopAutoScroll();
  });

  for (final joined in [true, false]) {
    testWidgets('${joined ? '连章' : '单章'}自动滚动在高刷屏上连续移动，拖动后恢复', (tester) async {
      const scale = 3.0;
      const seconds = 10;
      tester.view.devicePixelRatio = scale;
      tester.view.physicalSize = const Size(1200, 2400);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'reader_page_mode': 'scroll',
        'reader_auto_read_page_mode': 'scroll',
        'reader_auto_turn_seconds': seconds,
        'reader_scroll_chapter_mode': joined ? 'joined' : 'replace',
      });
      var starts = 0;
      var ends = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: NotificationListener<ScrollNotification>(
            onNotification: (event) {
              if (event is ScrollStartNotification) starts++;
              if (event is ScrollEndNotification) ends++;
              return false;
            },
            child: ReaderPage(
              bookId: 'smooth-scroll',
              title: '滚动测试',
              chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '正文')],
              startIndex: 0,
              readerStore: MemoryReaderStore(),
              chapterCache: MemoryChapterCache(),
              chapterLoader: (_) async => '清晨的风从窗边吹来，带着山间草木的清香。\n\n' * 60,
            ),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      final surface = find.byKey(const ValueKey('reader-page-surface'));
      await tester.tap(surface);
      await pumpReaderAndSettle(tester);
      starts = ends = 0;
      await tester.tap(find.byKey(const ValueKey('reader-classic-auto-entry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final list = find.byKey(
        ValueKey(
          joined ? 'reader-joined-paragraph-list' : 'reader-paragraph-list',
        ),
      );
      final position = tester.widget<ScrollView>(list).controller!.position;
      const frame = Duration(microseconds: 8333);
      await tester.pump(frame);
      final initial = position.pixels;
      final step =
          position.viewportDimension *
          frame.inMicroseconds /
          Duration.microsecondsPerSecond /
          seconds;
      // A 750 logical pixel viewport moves about 1.875 physical pixels per
      // frame. Movement must stay aligned without losing the fractional part.
      for (var i = 1; i <= 24; i++) {
        final previous = position.pixels;
        await tester.pump(frame);
        expect(position.pixels - previous, greaterThan(0));
        final physical = position.pixels * scale;
        expect(physical, closeTo(physical.round(), 1e-6));
        expect(position.pixels - initial, closeTo(i * step, 1 / scale));
      }

      // Simulate a missed run of vsyncs at 120 Hz through the actual reader
      // ticker. It should recover within the same scroll activity.
      final beforeGap = position.pixels;
      await tester.pump(frame * 6);
      expect(position.pixels - beforeGap, closeTo(2 * step, 1 / scale));
      for (var i = 0; i < 16; i++) {
        await tester.pump(frame);
      }
      expect(position.pixels - beforeGap, closeTo(22 * step, 1 / scale));
      expect(starts, 1);
      expect(ends, 0);

      final beforeDrag = position.pixels;
      final gesture = await tester.startGesture(tester.getCenter(surface));
      await tester.pump(const Duration(milliseconds: 100));
      expect(position.pixels, beforeDrag);
      expect(ends, 1);
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -60.2));
      await tester.pump();
      final dragged = position.pixels;
      expect(dragged, greaterThan(beforeDrag));
      expect(dragged * scale, closeTo((dragged * scale).round(), 1e-6));
      await tester.pump(const Duration(milliseconds: 100));
      expect(position.pixels, dragged);
      await gesture.up();
      await tester.pump();
      await tester.pump(frame);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        position.pixels - dragged,
        closeTo(position.viewportDimension / seconds / 10, 1),
      );
    });
  }
}
