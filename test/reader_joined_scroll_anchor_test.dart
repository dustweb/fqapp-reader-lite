import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/widgets/reader/reader_joined_chapter_end.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';

void main() {
  testWidgets('chapter comments fit the measured footer with large text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(280, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const ideas = ChapterIdeas(
      paragraphs: [ParagraphIdeas(paraIndex: 10000, count: 12)],
    );
    for (final scale in [1.0, 2.0, 3.0]) {
      final scaler = TextScaler.linear(scale);
      var opened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: scaler),
            child: Scaffold(
              body: SizedBox(
                width: 280,
                height: ReaderJoinedChapterEnd.height(scaler, true),
                child: ReaderJoinedChapterEnd(
                  index: 0,
                  ideas: ideas,
                  onComments: () => opened = true,
                ),
              ),
            ),
          ),
        ),
      );
      final comments = find.byKey(
        const ValueKey('reader-joined-chapter-comments-0'),
      );
      expect(
        tester.getBottomLeft(comments).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('本章完')).dy),
      );
      await tester.tap(comments);
      await tester.pumpAndSettle();
      expect(opened, isTrue);
      expect(tester.takeException(), isNull, reason: 'text scale $scale');
    }
  });

  testWidgets('deep jumps retain measured boundaries and update the footer', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final text = List.generate(
      600,
      (i) => '第$i段${'长句。' * (i % 5)}',
    ).join('\n\n');
    final content = ChapterContent.fromCacheText(text);
    final spec = ReaderLayoutSpec(
      viewport: const Size(800, 600),
      textScaler: TextScaler.noScaling,
      preferences: const ReaderPreferences(pageMode: ReaderPageMode.scroll),
      fontFamily: null,
    );
    final layout = ReaderChapterLayout(title: '', content: content, spec: spec);
    expect(layout.blocks.first.lines, isEmpty);
    final chapter = JoinedReaderChapter(text, content, null, layout);
    Future<void> mount(JoinedReaderChapter value) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderJoinedScroll(
            controller: controller,
            index: 0,
            chapter: value,
            chapterCount: 1,
            loader: (_, _) => throw StateError('single chapter'),
            onPosition: (_) {},
            onDragStart: () {},
            blockBuilder: (_, _, block) => ReaderBlockText(
              key: ValueKey('block-${block.index}'),
              block: block,
              spec: spec,
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await mount(chapter);
    final sliver = tester.renderObject<RenderSliverVariedExtentList>(
      find.byKey(const ValueKey(0)),
    );
    final padding = spec.verticalPadding;
    final heights = [
      padding,
      for (final block in layout.blocks)
        block.lines.isEmpty ? 0.0 : block.height + spec.spacingAfter(block),
      padding + ReaderJoinedChapterEnd.height(spec.textScaler, false),
    ];
    final offsets = [0.0];
    for (final height in heights) {
      offsets.add(offsets.last + height);
    }
    expect(sliver.geometry!.scrollExtent, offsets.last);
    for (final i in [0, 1, 2, 540, heights.length, heights.length + 1]) {
      final top = offsets[i.clamp(0, heights.length)];
      expect(sliver.indexToLayoutOffset(-1, i), top);
      for (final offset in [top, top + 1e-8]) {
        final end = offsets.indexWhere((value) => value >= offset, 1);
        final expected = end < 0 ? heights.length - 1 : end - 1;
        expect(sliver.getMinChildIndexForScrollOffset(offset, -1), expected);
        expect(sliver.getMaxChildIndexForScrollOffset(offset, -1), expected);
      }
    }

    final original = sliver.itemExtentBuilder;
    var calls = 0;
    sliver.itemExtentBuilder = (i, dimensions) {
      calls++;
      return original(i, dimensions);
    };
    controller.jumpTo(offsets[540] + 3.5);
    await tester.pump();
    final marker = find.byKey(const ValueKey('block-539'));
    expect(tester.getTopLeft(marker).dy, closeTo(-3.5, 1e-6));
    // A deep jump must only measure the viewport and cache, not the prefix.
    expect(calls, lessThan(540));
    sliver.itemExtentBuilder = original;
    await mount(chapter.withMarks(underlines: {2}));
    expect(sliver.itemExtentBuilder, original);
    final before = controller.position.maxScrollExtent;
    await mount(
      JoinedReaderChapter(
        text,
        content,
        null,
        layout,
        ideas: const ChapterIdeas(
          paragraphs: [ParagraphIdeas(paraIndex: 1, count: 2)],
        ),
      ),
    );
    final delta =
        ReaderJoinedChapterEnd.height(spec.textScaler, true) -
        ReaderJoinedChapterEnd.height(spec.textScaler, false);
    expect(controller.position.maxScrollExtent, closeTo(before + delta, 1e-6));
    expect(tester.getTopLeft(marker).dy, closeTo(-3.5, 1e-6));
  });

  testWidgets('prepending a chapter preserves the very first painted frame', (
    tester,
  ) async {
    final previous = Completer<JoinedReaderChapter>();
    final controller = ScrollController();
    final key = GlobalKey<ReaderJoinedScrollState>();
    final chapters = List.generate(3, _chapter);
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 600,
          child: ReaderJoinedScroll(
            key: key,
            controller: controller,
            index: 1,
            chapter: chapters[1],
            chapterCount: 3,
            loader: (index, _) =>
                index == 0 ? previous.future : Future.value(chapters[index]),
            onPosition: (_) {},
            onDragStart: () {},
            blockBuilder: (index, layout, block) => ReaderBlockText(
              key: ValueKey('chapter-$index-block-${block.index}'),
              block: block,
              spec: layout.spec,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    controller.jumpTo(180);
    await tester.pump();
    final marker = find.byKey(
      (tester.widgetList<ReaderBlockText>(find.byType(ReaderBlockText)).first)
          .key!,
    );
    final before = tester.getTopLeft(marker);
    previous.complete(chapters[0]);
    await tester.pump();
    // Check before another frame can hide a post-frame jumpTo correction.
    expect(tester.getTopLeft(marker), before);
    expect(
      controller.offset,
      closeTo(key.currentState!.chapterStart(1) + 180, .01),
    );
    await tester.pump();
    expect(tester.getTopLeft(marker), before);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('a short target stays at the top while the next chapter loads', (
    tester,
  ) async {
    final following = Completer<JoinedReaderChapter>();
    final controller = ScrollController();
    final key = GlobalKey<ReaderJoinedScrollState>();
    final reported = <int>[];
    final previous = _chapter(0);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderJoinedScroll(
          key: key,
          controller: controller,
          index: 1,
          chapter: _chapter(1, paragraphs: 1),
          chapterCount: 3,
          loader: (index, _) =>
              index == 0 ? Future.value(previous) : following.future,
          onPosition: (position) => reported.add(position.index),
          onDragStart: () {},
          blockBuilder: (index, layout, block) => ReaderBlockText(
            key: ValueKey('chapter-$index-block-${block.index}'),
            block: block,
            spec: layout.spec,
          ),
        ),
      ),
    );
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    following.complete(_chapter(2));
    await tester.pumpAndSettle();
    final state = key.currentState!;
    expect(state.chapterAt(0), isNotNull);
    expect(state.chapterAt(2), isNotNull);
    expect(reported, isNotEmpty);
    expect(reported, everyElement(1));
    expect(controller.offset, closeTo(state.chapterStart(1), .01));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('a failed forward load releases the deferred previous chapter', (
    tester,
  ) async {
    final controller = ScrollController();
    final key = GlobalKey<ReaderJoinedScrollState>();
    final loads = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderJoinedScroll(
          key: key,
          controller: controller,
          index: 1,
          chapter: _chapter(1, paragraphs: 1),
          chapterCount: 3,
          loader: (index, _) async {
            loads.add(index);
            if (index == 2) throw const FormatException('missing chapter');
            return _chapter(index);
          },
          onPosition: (_) {},
          onDragStart: () {},
          blockBuilder: (index, layout, block) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(loads, [2, 0]);
    expect(key.currentState!.chapterAt(0), isNotNull);
    expect(key.currentState!.nextChapterLoadFailed, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}

JoinedReaderChapter _chapter(int index, {int paragraphs = 35}) {
  final text = List.generate(
    paragraphs,
    (i) => '章节 $index 段落 $i：保持文字的位置。',
  ).join('\n\n');
  final content = ChapterContent.fromCacheText(text);
  final spec = ReaderLayoutSpec(
    viewport: const Size(400, 600),
    textScaler: TextScaler.noScaling,
    preferences: const ReaderPreferences(),
    fontFamily: null,
  );
  return JoinedReaderChapter(
    text,
    content,
    null,
    ReaderChapterLayout(title: '章节 $index', content: content, spec: spec),
    ideas: const ChapterIdeas(
      paragraphs: [ParagraphIdeas(paraIndex: 10000, count: 12)],
    ),
  );
}
