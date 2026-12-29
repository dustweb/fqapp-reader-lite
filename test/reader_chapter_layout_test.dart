import 'package:material_ui/material_ui.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_epub_projection.dart';
import 'package:fqapp/services/text_replacement_engine.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'resuming plain lines rebuilds offsets, IDs and modified paragraphs',
    () {
      final content = ChapterContent(
        blocks: const [
          ChapterParagraph('初稿'),
          ChapterParagraph('正文有连续空格  和多码位字符 👨‍👩‍👧‍👦。', paraIndex: 1),
        ],
      );
      final before = _layout(content: content);
      final lines = ReaderResumeLines.capture(before)!;
      final updated = ChapterContent(
        blocks: const [
          ChapterParagraph('调整版式前已经修改的首段。'),
          ChapterParagraph(
            '正文有连续空格  和多码位字符 👨‍👩‍👧‍👦。',
            paraIndex: 22,
            startMs: 96,
          ),
        ],
      );
      ReaderChapterLayout measure({
        ReaderLayoutSpec? spec,
        bool underline = false,
        bool bubble = false,
      }) {
        final builder = ReaderChapterLayoutBuilder(
          title: '第一章 山间来信',
          content: updated,
          spec: spec ?? before.spec,
          resumeLines: lines,
          underlinedParagraphs: underline ? const {22} : const {},
          paragraphBubbles: bubble ? const {22: 2} : const {},
          bubbleBuilder: (_, _, _) => const SizedBox.shrink(),
        )..measureAll();
        return builder.result!;
      }

      final resumed = measure();
      final clean = _layout(content: updated);
      final paragraph = resumed.blocks[2];
      final oldLines = before.blocks[2].lines;
      expect(paragraph.lines, same(oldLines));
      expect(paragraph.paraIndex, 22);
      expect(paragraph.startMs, 96);
      expect(paragraph.start, clean.blocks[2].start);
      expect(paragraph.legacyStart, clean.blocks[2].legacyStart);
      expect(resumed.blocks[1].text, updated.blocks.first.readerText);
      expect(resumed.blocks[1].lines, isNot(same(before.blocks[1].lines)));
      expect(resumed.textLength, clean.textLength);
      expect(resumed.contentHeight, clean.contentHeight);
      expect(resumed.sourceOffsetForDisplay(paragraph.start), paragraph.start);
      for (final changed in [
        measure(underline: true),
        measure(bubble: true),
        measure(spec: _layout(scale: 1.5).spec),
        measure(spec: _layout(size: const Size(280, 640)).spec),
        measure(
          spec: _layout(
            preferences: before.spec.preferences.copyWith(fontSize: 36),
          ).spec,
        ),
      ]) {
        expect(changed.blocks[2].lines, isNot(same(oldLines)));
      }
      expect(ReaderResumeLines.capture(measure(underline: true)), isNull);
      expect(ReaderResumeLines.capture(measure(bubble: true)), isNull);
      expect(
        ReaderResumeLines.capture(
          _layout(
            content: ChapterContent(blocks: const [ChapterCodeBlock('code')]),
          ),
        ),
        isNull,
      );
    },
  );

  test('height-only pagination matches measuring each line again', () {
    List<Object> geometry(ReaderChapterLayout layout) => [
      for (final page in layout.pages)
        [
          for (final f in page.fragments)
            (
              f.block.index,
              f.start,
              f.end,
              f.column,
              f.top,
              f.height,
              f.lineGap,
              f.displayHeight,
              f.text,
            ),
        ],
    ];
    for (final width in [350.0, 940.0]) {
      final before = _layout(size: Size(width, 600), scale: 1.4);
      final fresh = _layout(size: Size(width, 380), scale: 1.4);
      final anchor = before.pages[1].start;
      final resized = before
          .withPageStartAt(anchor)
          .tryResizeHeight(fresh.spec)!;
      expect(resized.blocks, same(before.blocks));
      expect(resized.spec, same(fresh.spec));
      expect(resized.pages.length, greaterThan(before.pages.length));
      expect(geometry(resized), geometry(fresh));
      expect(geometry(resized.tryResizeHeight(before.spec)!), geometry(before));
      expect(
        geometry(resized.withPageStartAt(anchor)),
        geometry(fresh.withPageStartAt(anchor)),
      );
      expect(
        resized.sourceOffsetForDisplay(anchor),
        fresh.sourceOffsetForDisplay(anchor),
      );
    }
  });

  test('height reuse refuses changes to measurement, paint or non-prose', () {
    const size = Size(350, 460);
    final layout = _layout();
    final prefs = layout.spec.preferences;
    for (final next in [
      _layout(size: const Size(370, 460)),
      _layout(size: size, scale: 1.2),
      _layout(size: size, preferences: prefs.copyWith(fontSize: 26)),
      _layout(size: size, preferences: prefs.withBottomJustify(false)),
      _layout(
        size: size,
        preferences: prefs.withManualTextColor(const Color(0xff124589)),
      ),
    ]) {
      expect(layout.tryResizeHeight(next.spec), isNull);
    }
    final landscape = _layout(size: const Size(900, 600));
    final portrait = _layout(size: const Size(900, 1000));
    expect(landscape.spec.columns, isNot(portrait.spec.columns));
    expect(landscape.tryResizeHeight(portrait.spec), isNull);

    final vertical = prefs.copyWith(
      textLayoutMode: ReaderTextLayoutMode.vertical,
    );
    expect(
      _layout(
        preferences: vertical,
      ).tryResizeHeight(_layout(preferences: vertical, size: size).spec),
      isNull,
    );
    for (final block in [
      const ChapterImage(url: 'image'),
      const ChapterCodeBlock('first line'),
      ChapterTableBlock([
        ['a', 'b'],
      ]),
    ]) {
      final mixed = _layout(content: ChapterContent(blocks: [block]));
      expect(mixed.tryResizeHeight(_layout(size: size).spec), isNull);
    }
  });

  for (final markup in [
    '<p>第一章<br/>正文。</p>',
    '第一章<p>正文。</p>',
    '<div>第一章<p>正文。</p></div>',
  ]) {
    test('EPUB 共享容器的章名可单独设置样式 $markup', () {
      final projection = ReaderEpubProjection.build(
        html: '<html><body>$markup</body></html>',
        sectionPath: 'ch1.xhtml',
        layout: _layout(title: '第1章', content: parseChapterContent(markup)),
      );
      final prose = projection.nodes.singleWhere((n) => n['text'] == '正文。');
      expect(prose['element'], isNot(projection.title['element']));
      expect(projection.nodes.where((n) => n['text'] == '第1章'), hasLength(1));
      expect(projection.nodes.any((n) => n['text'] == '第一章'), isFalse);
    });
  }

  test('隐藏异体标题后，场景插图的保存与读取沿用旧非图片段序', () {
    final layout = _layout(
      title: '第1章',
      content: ChapterContent(
        blocks: const [
          ChapterImage(url: 'cover'),
          ChapterParagraph('第一章'),
          ChapterParagraph('甲'),
          ChapterParagraph('乙'),
        ],
      ),
      inlineImages: const {
        1: [ChapterImage(url: 'a', alt: '甲图')],
        2: [ChapterImage(url: 'b', alt: '乙图')],
      },
    );
    expect(
      layout.blocks.map((b) => b.illustration?.alt ?? b.text),
      containsAllInOrder(['甲', '甲图', '乙', '乙图']),
    );
    for (final (text, index) in [('甲', 1), ('乙', 2)]) {
      final block = layout.blocks.singleWhere((b) => b.text == text);
      expect(layout.sceneIndexForDisplay(block.start), index);
      expect(layout.storedIndexForDisplay(block.start), index + 1);
    }
  });

  for (final remove in [true, false]) {
    test('段评序号跳过同名首段且保留后续同名段（移除重复标题 $remove）', () {
      const prefs = ReaderPreferences();
      const title = '第21章 圣洞';
      final layout = ReaderChapterLayout(
        title: title,
        content: ChapterContent.fromPlainText('第二十一章 圣洞\n甲\n乙\n$title'),
        spec: ReaderLayoutSpec(
          viewport: const Size(350, 640),
          textScaler: TextScaler.noScaling,
          preferences: prefs.copyWith(
            style: prefs.style.update({'_removeSameTitle': remove}),
          ),
          fontFamily: null,
        ),
        ordinalParagraphIdeas: true,
        paragraphBubbles: const {0: 17, 1: 2},
        bubbleBuilder: (_, _, _) => const SizedBox(width: 24, height: 16),
      );
      expect(
        layout.blocks.map((b) => (b.text, b.commentParaIndex, b.bubbleCount)),
        [
          (title, null, null),
          if (!remove) ('第二十一章 圣洞', null, null),
          ('甲', 0, 17),
          ('乙', 1, 2),
          (title, 2, null),
        ],
      );
      expect(layout.blocks.singleWhere((b) => b.textId == -2).text, '甲');
      expect(layout.blocks.every((block) => block.paraIndex == null), isTrue);
    });
  }

  test('隐藏异体标题不改变旧划线和正文偏移，精确匹配仍沿用原编号', () {
    const title = '第21章 圣洞';
    for (final heading in ['第二十一章 圣洞', '第 21 章 圣洞']) {
      final variant = heading.startsWith('第二');
      final id = variant ? -2 : -1;
      final start = title.length + 1 + (variant ? heading.length + 1 : 0);
      final layout = _layout(
        title: title,
        content: ChapterContent.fromPlainText('$heading\n甲\n乙'),
        underlinedParagraphs: {id},
      );
      expect(layout.blocks.map((b) => b.text), [title, '甲', '乙']);
      final marked = layout.blocks.singleWhere((block) => block.underlined);
      expect(marked.textId, id);
      expect(marked.text, '甲');
      expect(layout.sourceIndexForDisplay(marked.start), 1);
      expect(layout.sourceOffsetForDisplay(marked.start), start);
      expect(layout.displayOffsetForSource(start), marked.start);
      expect(layout.sourceTextInRange(start, start + 1), '甲');
      expect(layout.legacyOffsetForText(marked.start), start);
      expect(layout.offsetFromLegacyText(start), marked.start);
    }
  });

  test('封面和图注之后的异体标题只为后续正文保留编号和偏移', () {
    const title = '第21章';
    const heading = '第二十一章';
    final content = ChapterContent(
      blocks: const [
        ChapterImage(url: 'https://example.test/cover'),
        ChapterParagraph('图注', isImageCaption: true),
        ChapterParagraph(heading),
        ChapterParagraph('甲'),
        ChapterParagraph('乙', paraIndex: 42),
      ],
    );
    final layout = _layout(title: title, content: content);
    final caption = layout.blocks.singleWhere((b) => b.text == '图注');
    final first = layout.blocks.singleWhere((b) => b.text == '甲');
    expect(caption.textId, -2);
    expect(first.textId, -4);
    expect(layout.blocks.last.textId, 42);
    expect(
      layout.sourceOffsetForDisplay(caption.start),
      '$title\n\uFFFC\n'.length,
    );
    expect(
      layout.sourceOffsetForDisplay(first.start),
      '$title\n\uFFFC\n图注\n$heading\n'.length,
    );
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, title);
    final location = layout.snapshotLocationForDisplayOffset(
      first.start,
      snapshot,
    );
    expect(snapshot.paragraphs[location!.paragraph], '甲');
  });

  test('only a unique source image id may bind a discussion', () {
    const a = ChapterImage(url: 'https://images.test/a', ideaIndex: 20000);
    const b = ChapterImage(url: 'https://images.test/b', ideaIndex: 20001);
    const c = ChapterImage(url: 'https://images.test/c', ideaIndex: 20002);
    final calls = <int>[];
    final layout = ReaderChapterLayout(
      title: '标题',
      spec: _layout().spec,
      content: ChapterContent(
        blocks: const [
          ChapterParagraph('正文', paraIndex: 20000),
          a,
          b,
          b,
          c,
          ChapterImage(url: 'https://images.test/inline'),
        ],
      ),
      inlineImages: const {
        0: [c],
      },
      paragraphBubbles: const {20000: 4, 20001: 9, 20002: 6},
      bubbleBuilder: (id, count, variant) {
        calls.add(id);
        return Text('$count');
      },
    );
    expect(calls, [20000, 20002]);
    final pictures = layout.blocks.where((b) => b.isImage);
    expect(
      pictures.where((b) => b.imageBubble != null).single.illustration,
      same(c),
    );
    expect(
      pictures.every((b) => b.paraIndex == null && b.textId == null),
      isTrue,
    );
  });

  test('tall picture keeps its bubble on one page and preserves offsets', () {
    final content = ChapterContent(
      blocks: const [
        ChapterImage(
          url: 'https://images.test/a',
          width: 30,
          height: 500,
          ideaIndex: 20000,
        ),
        ChapterParagraph('下一段', paraIndex: 7),
      ],
    );
    final original = _layout(content: content);
    final layout = ReaderChapterLayout(
      title: '第一章 山间来信',
      content: content,
      spec: original.spec,
      paragraphBubbles: const {20000: 17},
      bubbleBuilder: (id, count, variant) => Text('$count'),
    );
    final dark = _layout(
      content: content,
      preferences: const ReaderPreferences(
        fontSize: 18,
        titleSize: 20,
        themePreset: ReaderThemePreset.dark,
      ),
    ).spec;
    expect(original.blocks[1].imageBubble, isNull);
    for (final value in [layout, layout.withVisualSpec(dark)]) {
      final image = value.blocks[1];
      expect(image.imageBubble, isNotNull);
      expect(image.height, value.spec.pageHeight);
      expect(image.lines, hasLength(1));
      expect(value.blocks.last.start, original.blocks.last.start);
      expect(value.blocks.last.paraIndex, 7);
    }
  });

  test('display selection maps to the AI snapshot without the title shift', () {
    final content = ChapterContent(
      blocks: const [ChapterParagraph('第一段。'), ChapterParagraph('第二段。')],
    );
    final title = '第一章 山间来信';
    final layout = _layout(title: title, content: content);
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, title);

    final first = layout.snapshotLocationForDisplayOffset(
      layout.blocks[1].start + 2,
      snapshot,
    );
    expect(first, isNotNull);
    expect(first!.paragraph, 0);
    expect(first.offset, 2);

    final second = layout.snapshotLocationForDisplayOffset(
      layout.blocks[2].start + 1,
      snapshot,
    );
    expect(second, isNotNull);
    expect(second!.paragraph, 1);
    expect(second.offset, snapshot.paragraphStarts[1] + 1);
  });

  test('paragraph underline color reaches the measured text decoration', () {
    final layout = _layout(
      content: ChapterContent(blocks: const [ChapterParagraph('正文段落')]),
      underlinedParagraphs: const {-1},
      paragraphUnderlineColors: const {-1: Colors.blue},
      defaultParagraphUnderlineColor: Colors.orange,
    );
    final paragraph = layout.blocks.singleWhere((block) => block.textId == -1);

    expect(paragraph.underlined, isTrue);
    expect(paragraph.underlineColor, Colors.blue);
    expect(paragraph.span.style?.decorationColor, Colors.blue);

    final legacy = _layout(
      content: ChapterContent(blocks: const [ChapterParagraph('旧版划线')]),
      underlinedParagraphs: const {-1},
      defaultParagraphUnderlineColor: Colors.orange,
    );
    expect(
      legacy.blocks.singleWhere((block) => block.textId == -1).underlineColor,
      Colors.orange,
    );
  });

  test('display selection maps past an image without a title offset leak', () {
    final content = ChapterContent(
      blocks: const [
        ChapterParagraph('第一段。'),
        ChapterImage(url: 'https://example.com/a.png'),
        ChapterParagraph('第二段。'),
      ],
    );
    final title = '第一章 山间来信';
    final layout = _layout(title: title, content: content);
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, title);
    final paragraphs = layout.blocks
        .where((block) => !block.isTitle && !block.isImage)
        .toList();

    final second = layout.snapshotLocationForDisplayOffset(
      paragraphs[1].start + 1,
      snapshot,
    );
    expect(second, isNotNull);
    expect(second!.paragraph, 1);
    expect(second.offset, snapshot.paragraphStarts[1] + 1);
  });

  test('display selection maps through a length-changing replacement', () {
    final source = ChapterContent(
      blocks: const [ChapterParagraph('第一段。'), ChapterParagraph('第二段。')],
    );
    final replaced = ChapterContent(
      blocks: const [ChapterParagraph('第一段改长了。'), ChapterParagraph('第二段。')],
    );
    final replacement = TextReplacementResult(
      source: source,
      content: replaced,
      snapshotRevision: 1,
      paragraphMaps: {
        0: TextOffsetMap.fromSegments(4, 7, [
          (start: 0, end: 4, outputStart: 0, outputEnd: 7),
        ]),
      },
    );
    final title = '第一章 山间来信';
    final layout = _layout(
      title: title,
      content: source,
      replacement: replacement,
    );
    final snapshot = AiChapterSnapshotBuilder.fromContent(source, title);
    final paragraphs = layout.blocks
        .where((block) => !block.isTitle && !block.isImage)
        .toList();

    final first = layout.snapshotLocationForDisplayOffset(
      paragraphs[0].start + 2,
      snapshot,
    );
    final second = layout.snapshotLocationForDisplayOffset(
      paragraphs[1].start + 1,
      snapshot,
    );
    expect(first, isNotNull);
    expect(first!.paragraph, 0);
    expect(first.offset, 0);
    expect(second, isNotNull);
    expect(second!.paragraph, 1);
    expect(second.offset, snapshot.paragraphStarts[1] + 1);

    // A selection entirely inside the replaced fragment must expand to the
    // complete source range: display [1, 5) -> source [0, 4).
    final rangeStart = layout.snapshotLocationForDisplayOffset(
      paragraphs[0].start + 1,
      snapshot,
      bias: TextBoundaryBias.start,
    );
    final rangeEnd = layout.snapshotLocationForDisplayOffset(
      paragraphs[0].start + 5,
      snapshot,
      bias: TextBoundaryBias.end,
    );
    expect(rangeStart, isNotNull);
    expect(rangeEnd, isNotNull);
    expect(rangeStart!.paragraph, 0);
    expect(rangeEnd!.paragraph, 0);
    expect(rangeStart.offset, 0);
    expect(rangeEnd.offset, 4);
  });

  testWidgets(
    'rendered paragraphs match their measured height below 1.0 scale',
    (tester) async {
      // RichText auto-scales inline WidgetSpan children
      // (_AutoScaleInlineWidget), so the unscaled indent span paints at
      // indent * scale and must keep matching the measured placeholder at any
      // system text scale — the suite previously only exercised scales >= 1.0.
      final scale = 0.85;
      final layout = _layout(scale: scale);
      final spec = layout.spec;
      for (final block in layout.blocks) {
        if (block.isImage || block.text.isEmpty) continue;
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SingleChildScrollView(
                child: SizedBox(
                  width: spec.width,
                  child: RichText(
                    key: key,
                    text: block.span,
                    textAlign: block.align,
                    textDirection: TextDirection.ltr,
                    textScaler: spec.textScaler,
                    locale: const Locale('zh', 'CN'),
                  ),
                ),
              ),
            ),
          ),
        );
        final rendered = key.currentContext!.size!.height;
        expect(
          rendered,
          moreOrLessEquals(block.height, epsilon: 0.5),
          reason:
              'block ${block.index} renders ${rendered}px but was measured '
              '${block.height}px',
        );
      }
    },
  );

  for (final scenario in [
    (size: const Size(350, 640), scale: 1.0, font: 18.0, spacing: 12.0),
    (size: const Size(260, 430), scale: 2.0, font: 32.0, spacing: 32.0),
    (size: const Size(740, 180), scale: 1.4, font: 24.0, spacing: 0.0),
    (size: const Size(240, 85), scale: 2.5, font: 32.0, spacing: 32.0),
  ]) {
    test('pages preserve every character and full line: $scenario', () {
      final layout = _layout(
        title: List.filled(12, '第一章 山间来信').join(' '),
        size: scenario.size,
        scale: scenario.scale,
        preferences: ReaderPreferences(
          fontSize: scenario.font,
          paragraphSpacing: scenario.spacing,
          titleAlignment: ReaderTitleAlignment.center,
        ),
      );
      expect(layout.pages.length, greaterThan(1));
      for (final block in layout.blocks) {
        final fragments = layout.pages
            .expand((p) => p.fragments)
            .where((fragment) => identical(fragment.block, block))
            .toList();
        expect(fragments.map((f) => f.text).join(), block.text);
        final boundaries = <int>{0};
        var offset = 0;
        for (final grapheme in block.text.characters) {
          boundaries.add(offset += grapheme.length);
        }
        for (final fragment in fragments) {
          expect(boundaries, contains(fragment.start - block.start));
          expect(boundaries, contains(fragment.end - block.start));
          expect(fragment.height, greaterThan(0));
          expect(fragment.sourceTop, greaterThanOrEqualTo(0));
          expect(
            fragment.sourceTop + fragment.height,
            lessThanOrEqualTo(block.height + .001),
          );
        }
      }
      var previousEnd = 0;
      for (var i = 0; i < layout.pages.length; i++) {
        final page = layout.pages[i];
        expect(page.fragments, isNotEmpty);
        expect(page.start, greaterThanOrEqualTo(previousEnd));
        previousEnd = page.end;
        expect(layout.pageForOffset(page.start), i);
        if (page.height > layout.spec.pageHeight + .001) {
          expect(page.fragments, hasLength(1));
          expect(
            page.fragments.single.firstLine,
            page.fragments.single.lastLine,
          );
        }
        var bottom = 0.0;
        for (final fragment in page.fragments) {
          expect(fragment.top, greaterThanOrEqualTo(bottom - .001));
          bottom = fragment.top + fragment.height;
        }
      }
      expect(layout.pages.last.end, layout.textLength);
    });
  }

  testWidgets('measurement matches rendered indentation, wrapping and height', (
    tester,
  ) async {
    final layout = _layout(scale: 1.3, size: const Size(360, 600));
    final block = layout.blocks[1];
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SingleChildScrollView(
            child: SizedBox(
              width: layout.spec.width,
              child: ReaderBlockText(block: block, spec: layout.spec),
            ),
          ),
        ),
      ),
    );
    final render = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byType(ReaderBlockText),
        matching: find.byType(RichText),
      ),
    );
    expect(render.size.height, closeTo(block.height, .01));
    final boxes = render.getBoxesForSelection(
      TextSelection(baseOffset: 1, extentOffset: block.text.length + 1),
    );
    expect(boxes.first.left, closeTo(18 * 1.3 * 2, .01));
    expect(boxes[1].left, closeTo(0, .01));
    for (final line in block.lines) {
      final actual = render.getPositionForOffset(
        Offset(0, (line.top + line.bottom) / 2),
      );
      expect(actual.offset - 1, inInclusiveRange(line.start - 1, line.end));
    }
    expect(tester.takeException(), isNull);
  });

  test('an absent chapter title never creates a blank page', () {
    final layout = _layout(title: '', size: const Size(240, 85), scale: 2.5);
    expect(layout.pages.first.start, 0);
    for (final page in layout.pages) {
      expect(
        page.fragments.map((fragment) => fragment.text).join(),
        isNotEmpty,
      );
    }
  });

  for (final size in [
    const Size(390, 760),
    const Size(760, 190),
    const Size(240, 85),
  ]) {
    test('illustrations stay whole and ordered in $size', () {
      final content = ChapterContent(
        blocks: const [
          ChapterParagraph('图前正文。'),
          ChapterImage(url: 'https://images.test/a', width: 1400, height: 2100),
          ChapterImage(url: 'https://images.test/a', width: 1400, height: 2103),
          ChapterParagraph('图后正文。'),
          ChapterImage(
            url: 'https://images.test/wide',
            width: 600,
            height: 100,
          ),
          ChapterImage(url: 'https://images.test/unknown'),
        ],
      );
      final layout = _layout(content: content, size: size);
      final fragments = layout.pages.expand((page) => page.fragments).toList();
      final images = fragments.where((f) => f.block.isImage).toList();
      expect(images.map((f) => f.block.illustration), content.images);
      for (final image in images) {
        expect(image.firstLine, 0);
        expect(image.lastLine, 0);
        expect(image.end - image.start, 1);
        expect(image.height, lessThanOrEqualTo(layout.spec.pageHeight));
        final page = layout.pages[layout.pageForOffset(image.start)];
        expect(page.height, lessThanOrEqualTo(layout.spec.pageHeight + .001));
      }
      for (var i = 1; i < images.length; i++) {
        expect(images[i].start, greaterThan(images[i - 1].end));
      }
      expect(
        fragments.where((f) => !f.block.isImage).map((f) => f.text).join(),
        layout.blocks.where((b) => !b.isImage).map((b) => b.text).join(),
      );
    });
  }

  test('image-only chapter without a title has no phantom top spacing', () {
    final layout = _layout(
      title: '',
      content: ChapterContent(
        blocks: const [
          ChapterImage(
            url: 'https://images.test/tall',
            width: 100,
            height: 900,
          ),
        ],
      ),
    );
    expect(layout.pages, hasLength(1));
    expect(layout.pages.single.fragments.single.top, 0);
    expect(layout.pages.single.height, layout.spec.pageHeight);
    expect(layout.blocks.last.top, 0);
    expect(
      layout.contentHeight,
      layout.spec.pageHeight + layout.spec.paragraphSpacing,
    );
    expect(layout.textLength, 1);
  });

  test('v1 text anchors migrate across inline and consecutive pictures', () {
    const title = '第一章';
    const html =
        '<p>第一章</p><p>开头。</p>'
        '<p>图片之前<img src="https://images.test/a">图片之后继续阅读。</p>'
        '<img src="https://images.test/a"><img src="https://images.test/b">'
        '<p>这段正文在所有插图后面。</p>';
    final original = _layout(
      title: title,
      content: ChapterContent.fromPlainText(normalizeChapterText(html)),
    );
    final illustrated = _layout(
      title: title,
      content: parseChapterContent(html),
    );
    for (final text in ['图片之后继续阅读。', '这段正文在所有插图后面。']) {
      final oldBlock = original.blocks.firstWhere((b) => b.text.contains(text));
      final newBlock = illustrated.blocks.firstWhere((b) => b.text == text);
      final oldOffset = oldBlock.start + oldBlock.text.indexOf(text) + 3;
      final restored = illustrated.restore(
        {'chapterId': 'c', 'positionVersion': 1, 'textOffset': oldOffset},
        chapterId: 'c',
        startAtEnd: false,
        paged: true,
      );
      expect(restored.textOffset, newBlock.start + 3);
      expect(illustrated.legacyOffsetForText(restored.textOffset), oldOffset);
    }
  });

  test('v2 picture anchors survive rotation and changing reading mode', () {
    final content = ChapterContent(
      blocks: [
        for (var i = 0; i < 3; i++)
          ChapterImage(
            url: 'https://images.test/$i',
            width: 1400,
            height: 2100,
          ),
        const ChapterParagraph('插图后的正文。'),
      ],
    );
    final original = _layout(content: content);
    final landscape = _layout(content: content, size: const Size(740, 250));
    for (final image in original.blocks.where((block) => block.isImage)) {
      final restored = landscape.restore(
        {'chapterId': 'c', 'positionVersion': 2, 'textOffset': image.start},
        chapterId: 'c',
        startAtEnd: false,
        paged: false,
      );
      expect(restored.textOffset, image.start);
      expect(landscape.textOffsetAtScroll(restored.scroll + .001), image.start);
      final page =
          landscape.pages[landscape.pageForOffset(restored.textOffset)];
      expect(
        page.fragments.single.block.illustration?.url,
        image.illustration!.url,
      );
    }
  });

  test(
    'text positions survive different page sizes, fonts and scroll mode',
    () {
      final original = _layout();
      final changed = _layout(
        size: const Size(720, 250),
        scale: 1.5,
        preferences: const ReaderPreferences(fontSize: 27, lineHeight: 2.1),
      );
      expect(original.pages.length, isNot(changed.pages.length));
      for (final page in original.pages.skip(1)) {
        final anchor = page.start;
        final restored = changed.restore(
          {
            'kind': 'book',
            'chapterId': 'chapter',
            'positionVersion': 1,
            'textOffset': original.legacyOffsetForText(anchor),
            'position': 0,
          },
          chapterId: 'chapter',
          startAtEnd: false,
          paged: true,
        );
        expect(restored.textOffset, anchor);
        final target = changed.pages[changed.pageForOffset(anchor)];
        expect(target.start, lessThanOrEqualTo(anchor));
        expect(target.end, greaterThanOrEqualTo(anchor));
        final restoredLine = changed.textOffsetAtScroll(restored.scroll);
        expect(restoredLine, lessThanOrEqualTo(anchor));
        final anchored = changed.withPageStartAt(restored.textOffset);
        final anchoredPage = anchored.pages[anchored.pageForOffset(anchor)];
        expect(anchoredPage.start, restoredLine);
        expect(anchoredPage.fragments.first.top, 0);
        expect(anchoredPage.fragments.first.column, 0);
        expect(identical(anchored.blocks, changed.blocks), isTrue);
        expect(
          anchored.pages
              .expand((page) => page.fragments)
              .expand(
                (fragment) => [
                  for (
                    var line = fragment.firstLine;
                    line <= fragment.lastLine;
                    line++
                  )
                    (fragment.block.index, line),
                ],
              ),
          changed.pages
              .expand((page) => page.fragments)
              .expand(
                (fragment) => [
                  for (
                    var line = fragment.firstLine;
                    line <= fragment.lastLine;
                    line++
                  )
                    (fragment.block.index, line),
                ],
              ),
        );
      }
    },
  );

  test(
    'distant scroll positions map to the same text line without estimates',
    () {
      final layout = _layout();
      for (final block in layout.blocks) {
        for (final line in block.lines) {
          final anchor = block.start + line.start;
          final scroll = layout.scrollForTextOffset(anchor);
          if (scroll == layout.maxScroll) continue;
          expect(layout.textOffsetAtScroll(scroll + .001), anchor);
        }
      }
    },
  );

  test('listening resumes by paragraph with a source fraction fallback', () {
    final layout = _layout(
      content: ChapterContent(
        blocks: const [
          ChapterParagraph('第一段。', paraIndex: 3),
          ChapterParagraph('第二段。', paraIndex: 7),
        ],
      ),
    );
    for (final paged in [true, false]) {
      int restored(int paragraph) => layout
          .restore(
            {
              'kind': 'book',
              'chapterId': 'a',
              'listeningFraction': 0.25,
              'listeningParagraph': paragraph,
              'listeningOffset': 1,
            },
            chapterId: 'a',
            startAtEnd: false,
            paged: paged,
          )
          .textOffset;
      expect(restored(7), layout.blocks.last.start + 1);
      expect(
        restored(99),
        layout.displayOffsetForSource(layout.sourceTextLength ~/ 4),
      );
    }
  });

  test('legacy history migrates by ratio and ignores other chapters/media', () {
    final layout = _layout();
    final saved = <String, dynamic>{
      'chapterId': 123,
      'position': 300.0,
      'maxScroll': 900.0,
    };
    final migrated = layout.restore(
      saved,
      chapterId: '123',
      startAtEnd: false,
      paged: true,
    );
    expect(migrated.scroll, closeTo(layout.maxScroll / 3, .001));
    expect(migrated.textOffset, greaterThan(0));
    for (final entry in [
      {...saved, 'chapterId': 'other'},
      {...saved, 'kind': 'audio'},
    ]) {
      expect(
        layout.restore(entry, chapterId: '123', startAtEnd: false, paged: true),
        (textOffset: 0, scroll: 0.0),
      );
    }
    final end = layout.restore(
      saved,
      chapterId: '123',
      startAtEnd: true,
      paged: true,
    );
    expect(end.textOffset, layout.pages.last.start);
  });

  test(
    'corrupt positions fall back safely and future versions use old fields',
    () {
      final layout = _layout();
      for (final value in [null, '42', -10, 1.5, double.nan, double.infinity]) {
        final restored = layout.restore(
          {
            'chapterId': 'chapter',
            'positionVersion': 1,
            'textOffset': value,
            'position': 30,
            'maxScroll': 100,
          },
          chapterId: 'chapter',
          startAtEnd: false,
          paged: true,
        );
        expect(restored.scroll, closeTo(layout.maxScroll * .3, .001));
      }
      final future = layout.restore(
        {
          'chapterId': 'chapter',
          'positionVersion': 99,
          'textOffset': 20,
          'position': double.infinity,
        },
        chapterId: 'chapter',
        startAtEnd: false,
        paged: true,
      );
      expect(future, (textOffset: 0, scroll: 0.0));
      final end = layout.restore(
        {'chapterId': 'chapter', 'positionVersion': 1, 'textOffset': 1e100},
        chapterId: 'chapter',
        startAtEnd: false,
        paged: true,
      );
      expect(end.textOffset, layout.textLength);
    },
  );

  testWidgets('a text line taller than the window remains scrollable', (
    tester,
  ) async {
    final layout = _layout(
      size: const Size(240, 85),
      scale: 2.5,
      preferences: const ReaderPreferences(fontSize: 44, titleSize: 48),
    );
    final page = layout.pages.first;
    expect(page.height, greaterThan(layout.spec.pageHeight));
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox.fromSize(
            size: layout.spec.viewport,
            child: ReaderPageContent(page: page, spec: layout.spec),
          ),
        ),
      ),
    );
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -50));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });
}

ReaderChapterLayout _layout({
  String title = '第一章 山间来信',
  Size size = const Size(350, 640),
  double scale = 1,
  // 排版几何用例锁在 18/20 上：这里测的是测量与渲染是否一致，不随产品默认字号
  // （官方 24）漂移；默认值的覆盖在 reader_preferences_test 里。
  ReaderPreferences preferences = const ReaderPreferences(
    fontSize: 18,
    titleSize: 20,
  ),
  ChapterContent? content,
  TextReplacementResult? replacement,
  Map<int, List<ChapterImage>> inlineImages = const {},
  Set<int> underlinedParagraphs = const {},
  Map<int, Color> paragraphUnderlineColors = const {},
  Color? defaultParagraphUnderlineColor,
}) => ReaderChapterLayout(
  title: title,
  content:
      content ??
      ChapterContent(
        blocks: [
          List.filled(12, '清晨的风从窗边吹来，带着山间草木的清香。林舟推开木窗。').join(),
          List.filled(
            6,
            'Hello 👩🏽‍🚀👨‍👩‍👧‍👦 e\u0301 🇨🇳 — العربية，\u00a0保留空格。',
          ).join(' '),
          List.filled(
            10,
            'Short words, verylongwordwithoutanybreaks0123456789。',
          ).join(' '),
          '完。',
        ].map(ChapterParagraph.new).toList(),
      ),
  replacement: replacement,
  inlineImages: inlineImages,
  underlinedParagraphs: underlinedParagraphs,
  paragraphUnderlineColors: paragraphUnderlineColors,
  defaultParagraphUnderlineColor: defaultParagraphUnderlineColor,
  spec: ReaderLayoutSpec(
    viewport: size,
    textScaler: TextScaler.linear(scale),
    preferences: preferences,
    fontFamily: null,
  ),
);
