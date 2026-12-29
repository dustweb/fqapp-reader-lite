import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/pages/text_replacement_page.dart';
import 'package:fqapp/services/book_replacement_context.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/text_replacement_engine.dart';
import 'package:fqapp/services/text_replacement_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sources = LegadoSourceStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sources.resetForTest();
  });
  tearDown(sources.resetForTest);
  const site = LegadoBookSource(
    bookSourceUrl: 'https://book.test/path#alt',
    bookSourceName: '来源甲',
  );
  const rule = TextReplacementRule(id: 'a', pattern: '前', replacement: '后');
  test('番茄和书旗继续识别旧规则里的根网址，不扩大到其他路径或片段', () {
    for (final entry in {
      'fanqie': 'fanqienovel.com',
      'shuqi': 'shuqi.com',
    }.entries) {
      final context = TextReplacementContext(
        bookSource: entry.key,
        bookId: '1',
      );
      final site = 'https://${entry.value}/';
      expect(
        rule.copyWith(excludeScope: site).matchesContext(context),
        isFalse,
      );
      expect(rule.copyWith(scope: site).matchesContext(context), isTrue);
      expect(
        rule.copyWith(scope: '${site}page/12').matchesContext(context),
        isFalse,
      );
      expect(
        rule.copyWith(scope: '$site#other').matchesContext(context),
        isFalse,
      );
    }
  });

  test('作用域识别来源、域名和旧同址异名，排除优先且短 ID 不会匹配其他网址', () async {
    await sources.init();
    await sources.upsertAll([
      site,
      site.copyWith(bookSourceName: '来源乙'),
    ], matchByName: true);
    final other = sources.sources.last;
    final context = bookReplacementContext(
      bookId: 'legado:${other.sourceKey.substring(7, 19)}:1234567890abcdef',
      bookTitle: '小书',
    );
    expect(context.bookSource, other.sourceKey);
    for (final scope in [
      other.bookSourceUrl,
      'book.test',
      '来源乙',
      '小书',
      other.sourceKey,
    ]) {
      expect(rule.copyWith(scope: scope).matchesContext(context), isTrue);
      expect(
        rule
            .copyWith(scope: scope, excludeScope: '来源乙')
            .matchesContext(context),
        isFalse,
      );
    }
    for (final scope in [
      '来源甲',
      site.sourceKey,
      'https://book.test/path',
      'otherbook.test',
    ]) {
      expect(rule.copyWith(scope: scope).matchesContext(context), isFalse);
    }
    expect(
      rule
          .copyWith(scope: 'https://book.test/12')
          .matchesContext(
            const TextReplacementContext(bookId: '1', bookTitle: 'b'),
          ),
      isFalse,
    );
  });
  test('仅统计实际命中，包含标题与跨段匹配，复用缓存时保留计数', () async {
    final engine = TextReplacementEngine();
    final source = ChapterContent.fromPlainText('前前甲\n乙前');
    final snapshot = TextReplacementSnapshot(
      enabled: true,
      revision: 11,
      rules: [
        rule.copyWith(scopeTitle: true),
        rule.copyWith(id: 'excluded', excludeScope: '来源甲'),
        rule.copyWith(id: 'miss', pattern: '无关'),
        rule.copyWith(
          id: 'join',
          pattern: '甲\n乙',
          crossParagraph: true,
          replacement: '中',
        ),
      ],
    );
    for (int i = 0; i < 2; i++) {
      final result = await engine.transform(
        source: source,
        chapterTitle: '前言',
        snapshot: snapshot,
        context: const TextReplacementContext(bookSourceName: '来源甲'),
      );
      expect(result.error, isNull);
      expect(result.displayTitle, '后言');
      expect(result.ruleHits, {'a': 4, 'join': 1});
    }
    final single = await engine.transform(
      source: source,
      chapterTitle: '前言',
      snapshot: TextReplacementSnapshot(
        enabled: true,
        revision: 12,
        rules: const [rule],
      ),
    );
    expect(single.ruleHits, {'a': 3});
  });
  testWidgets('阅读器支持仅看命中和快捷设置书源范围，保存后不继续显示旧计数', (tester) async {
    final store = TextReplacementStore();
    await tester.runAsync(
      () => store.save(
        enabled: true,
        rules: [
          rule,
          rule.copyWith(id: 'other', pattern: '无关'),
        ],
      ),
    );
    const book = TextReplacementContext(
      bookId: 'book-1',
      bookTitle: '小书',
      bookSource: 'source-1',
    );
    final source = ChapterContent.fromPlainText('前前');
    await tester.pumpWidget(
      MaterialApp(
        home: TextReplacementPage(
          store: store,
          bookContext: book,
          chapterResult: TextReplacementResult(
            source: source,
            content: source,
            snapshotRevision: store.snapshot.revision,
            ruleHits: const {'a': 2},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('本章命中 1 条规则，共 2 次'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('replacement-hits-only')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('replacement-edit-1')), findsNothing);
    Future<void> tapVisible(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tapVisible(find.byKey(const ValueKey('replacement-edit-0')));
    await tapVisible(find.byKey(const ValueKey('replacement-advanced-toggle')));
    await tapVisible(find.text('仅本书'));
    String scope() => tester
        .widget<TextField>(find.byKey(const ValueKey('replacement-scope')))
        .controller!
        .text;
    expect(scope(), book.bookId);
    await tapVisible(find.text('仅此书源'));
    expect(scope(), book.bookSource);
    await tapVisible(find.text('保存'));
    expect(store.snapshot.rules.first.scope, book.bookSource);
    expect(find.text('只看本章命中'), findsNothing);
  });
}
