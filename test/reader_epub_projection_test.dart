import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_epub_projection.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:material_ui/material_ui.dart';

ReaderChapterLayout _layout(String html, {String title = '标题'}) =>
    ReaderChapterLayout(
      title: title,
      content: parseChapterContent(html),
      spec: ReaderLayoutSpec(
        viewport: const Size(390, 600),
        textScaler: TextScaler.noScaling,
        preferences: const ReaderPreferences(),
        fontFamily: null,
      ),
    );

ReaderEpubProjection _project(String body) {
  final html = '<html><body>$body</body></html>';
  return ReaderEpubProjection.build(
    html: html,
    layout: _layout(html),
    sectionPath: 'text/ch01.xhtml',
  );
}

void _expectBodyAnchors(ReaderEpubProjection projection, List<int> offsets) {
  final nodes = projection.nodes.where((n) => n['element'] == 'fq-epub-body');
  expect(
    nodes.map((n) => n['ordinal']),
    List.generate(offsets.length, (i) => i),
  );
  expect(nodes.map((n) => n['runs']), [
    for (final offset in offsets)
      [
        [0, 0, offset, offset, 0],
      ],
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'indentation preserves source anchors and parent-local text ordinals',
    () {
      final projection = _project(
        '\n<h1>标题</h1>  <p>甲<em>乙</em>丙<br>丁</p>  <svg></svg> <p>戊</p>\n',
      );
      _expectBodyAnchors(projection, [0, 2, 8, 8, 10]);
      expect(
        projection.nodes
            .where((n) => n['text'] != '')
            .map((n) => (n['text'], n['element'], n['ordinal'])),
        [
          ('标题', 'fq-epub-0', 0),
          ('甲', 'fq-epub-1', 0),
          ('乙', 'fq-epub-2', 0),
          ('丙', 'fq-epub-1', 1),
          ('丁', 'fq-epub-1', 2),
          ('戊', 'fq-epub-5', 0),
        ],
      );
      expect(projection.media.single, {
        'element': 'fq-epub-4',
        'start': 8,
        'end': 8,
      });
    },
  );

  test(
    'a synthetic title and a split text node keep their previous anchors',
    () {
      final projection = _project('\n  <p>甲\n乙</p>  <p>丙</p>\n');
      _expectBodyAnchors(projection, [2, 4, 8]);
      expect(projection.nodes.singleWhere((n) => n['text'] == '甲\n乙')['runs'], [
        [0, 3, 3, 6, 1],
        [0, 0, 4, 5, 0],
        [3, 3, 6, 7, 0],
      ]);
    },
  );

  test(
    'unbound media follows DOM order even when a caption precedes its table in source',
    () {
      final projection = _project(
        '<p>甲</p>\n<table><caption>表题</caption><tr><td>乙</td></tr></table>'
        '  <svg></svg> <p>丙</p>',
      );
      _expectBodyAnchors(projection, [4, 7, 7]);
      expect(projection.media.single, {
        'element': 'fq-epub-7',
        'start': 7,
        'end': 7,
      });
    },
  );

  // flutter test --no-pub --dart-define=EPUB_PROJECTION_BENCHMARK=true test/reader_epub_projection_test.dart
  if (const bool.fromEnvironment('EPUB_PROJECTION_BENCHMARK')) {
    test('time EPUB preparation with and without indentation', () async {
      for (final count in [40, 250, 1000, 6000]) {
        final paragraphs = List.generate(
          count,
          (i) => '<p>第${i + 1}段，春风又绿江南岸。明月何时照我还？</p>',
        );
        for (final indent in [false, true]) {
          final space = indent ? '\n  ' : '';
          final html =
              '<html><body>$space${paragraphs.join(space)}</body></html>';
          final layout = _layout(html, title: '第一章');
          final times = <int>[];
          for (var i = 0; i < (count == 6000 ? 4 : 6); i++) {
            final timer = Stopwatch()..start();
            final projection = await ReaderEpubProjection.prepare(
              html: html,
              layout: layout,
              sectionPath: 'text/ch01.xhtml',
            );
            timer.stop();
            expect(projection.nodes, hasLength(count * (indent ? 2 : 1) + 1));
            expect(projection.sourceLength, layout.sourceTextLength);
            if (i > 0) times.add(timer.elapsedMicroseconds);
          }
          times.sort();
          debugPrint(
            'paragraphs=$count indent=$indent medianUs=${times[times.length ~/ 2]} samplesUs=$times',
          );
        }
      }
    }, timeout: const Timeout(Duration(minutes: 6)));
  }
}
