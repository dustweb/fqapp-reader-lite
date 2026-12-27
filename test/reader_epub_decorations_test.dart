import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/services/reader_highlight_rules.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/text_replacement_engine.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_epub_surface.dart';
import 'package:fqapp/widgets/reader/reader_rule_rendering.dart';

class _CrossRule extends ReaderHighlightRule {
  _CrossRule(this.onScan)
    : super({
        'id': 'cross',
        'pattern': r'雪\n照',
        'matchAcrossParagraphs': true,
        'targetScope': 2,
        'bgColor': 0xFF123456,
      });

  final VoidCallback onScan;

  @override
  RegExp get expression {
    onScan();
    return super.expression;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('EPUB scans each paragraph group once and maps ranges to source', () {
    const preferences = ReaderPreferences(
      style: ReaderConfigValues({'titleSegType': 1, 'titleSegDistance': 2}),
    );
    final source = ChapterContent(
      blocks: const [
        ChapterParagraph('雪'),
        ChapterParagraph('照灯。'),
        ChapterImage(url: 'epub://book/image.jpg'),
        ChapterParagraph('残雪'),
        ChapterParagraph('照夜。'),
      ],
    );
    final layout = ReaderChapterLayout(
      title: '序篇春风',
      content: source,
      replacement: TextReplacementResult(
        source: source,
        content: ChapterContent(
          blocks: [const ChapterParagraph('前初雪'), ...source.blocks.skip(1)],
        ),
        snapshotRevision: 1,
        paragraphMaps: {
          0: TextOffsetMap.fromSegments(1, 3, [
            (start: 0, end: 1, outputStart: 0, outputEnd: 3),
          ]),
        },
      ),
      spec: ReaderLayoutSpec(
        viewport: const Size(320, 640),
        textScaler: TextScaler.linear(1.6),
        preferences: preferences,
        fontFamily: null,
      ),
    );
    var scans = 0;
    final resolver = ReaderRuleResolver(
      preferences: preferences,
      rules: [
        _CrossRule(() => scans++),
        ReaderHighlightRule({
          'id': 'title',
          'pattern': '篇春',
          'matchAcrossParagraphs': true,
          'targetScope': 1,
          'underlineMode': 1,
        }),
        ReaderHighlightRule({
          'id': 'local',
          'pattern': '照灯',
          'underlineMode': 2,
        }),
      ],
    );
    final ranges = resolveReaderEpubRuleRanges(
      layout,
      layout.spec,
      resolver: resolver,
    );
    expect(scans, 2);
    expect(
      [
        for (final range in ranges)
          (range['ruleId'], range['start'], range['end']),
      ],
      [
        ('title', 1, 2),
        ('title', 2, 3),
        ('cross', 5, 6),
        ('local', 7, 9),
        ('cross', 14, 15),
        ('cross', 16, 17),
      ],
    );
    expect(ranges[2]['backgroundColor'], '#123456ff');
    expect(ranges[3]['dashed'], isTrue);

    // Disabling the rules must clear their decorations on the same layout.
    expect(
      resolveReaderEpubRuleRanges(
        layout,
        layout.spec,
        resolver: ReaderRuleResolver(preferences: preferences, rules: const []),
      ),
      isEmpty,
    );
  });
}
