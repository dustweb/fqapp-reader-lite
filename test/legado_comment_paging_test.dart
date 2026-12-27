import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/detail/detail_reviews_sheet.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';

const _source = LegadoBookSource(
  bookSourceUrl: 'https://reviews.example.test',
  bookSourceName: '书评测试源',
  ruleComment: LegadoCommentRule(
    comments:
        '@js:page == 1 ? JSON.stringify({"comments":[{"text":"甲"}],"hasMore":true}) : "invalid"',
    chapterComments: '@js:JSON.stringify({"comments":[]})',
    replies: '@js:JSON.stringify({"replies":{}})',
    reviews: '@js:JSON.stringify({"error":"offline"})',
  ),
);
const _book = LegadoBookItem(
  sourceUrl: 'https://reviews.example.test',
  sourceName: '书评测试源',
  bookUrl: 'https://reviews.example.test/book/1',
  name: '测试小说',
  author: '测试作者',
);
const _chapter = LegadoChapterItem(
  index: 0,
  title: '第一章',
  url: 'https://reviews.example.test/book/1/chapter/1',
);

class _ReviewsService extends LegadoBookService {
  final requests = <String?>[];

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => const [];

  @override
  Future<BookCommentPage> bookReviews(
    LegadoBookSource source,
    LegadoBookItem book, {
    String? cursor,
  }) async {
    requests.add(cursor);
    if (requests.length == 2) throw const FormatException('offline');
    return BookCommentPage(
      comments: [
        for (var i = 0; i < 10; i++)
          BookComment(
            id: '$cursor-$i',
            text: '书评 ${cursor ?? "1"}-$i',
            dateSuffixText: '昨天',
          ),
      ],
      totalCount: 20,
      hasMore: cursor == null,
      nextOffset: 3,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('章评计数省略时仍可打开独立章评，显式为零时保留段评回退', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    for (final missing in [true, false]) {
      final count = missing ? '' : ',"chapterCount":0';
      final source = _source.copyWith(
        ruleComment: LegadoCommentRule(
          ideas: '@js:JSON.stringify({"bubbles":{"58378f0d":7}$count})',
          chapterComments: '@js:JSON.stringify({"comments":[{"text":"章评"}]})',
          comments: '@js:JSON.stringify({"comments":[{"text":"段评"}]})',
        ),
      );
      final ideas = await service.chapterIdeas(source, _book, _chapter, '正文');
      expect(ideas.bubbleCounts[0], 7);
      final page = await service.paragraphComments(
        source,
        _book,
        _chapter,
        '正文',
        ideas.chapterCommentsTarget,
        null,
      );
      expect(page.comments.single.text, missing ? '章评' : '段评');
    }
  });

  test('末页省略总数时保留原值，计数不能小于已加载数量', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    const rule = '@js:JSON.stringify({"comments":[{"text":"丙"}]})';
    final source = _source.copyWith(
      ruleComment: const LegadoCommentRule(comments: rule, reviews: rule),
    );
    for (final page in [
      await service.bookReviews(source, _book, cursor: '2'),
      await service.paragraphComments(source, _book, _chapter, '正文', 0, '2'),
    ]) {
      expect(page.totalCount, 0);
      expect(page.resolvedTotal(previous: 5, loaded: 3), 5);
      expect(page.resolvedTotal(previous: 2, loaded: 3), 3);
    }
  });

  test('合法空章评保持为空，错误段评、回复和书评可交给界面重试', () async {
    final service = LegadoBookService();
    addTearDown(service.close);
    final chapter = await service.paragraphComments(
      _source,
      _book,
      _chapter,
      '正文',
      legadoChapterEndParaIndex,
      null,
    );
    expect(chapter.isEmpty, isTrue);
    final first = await service.paragraphComments(
      _source,
      _book,
      _chapter,
      '正文',
      0,
      null,
    );
    expect(first.comments.single.text, '甲');
    expect(first.nextOffset, 2);
    await expectLater(
      service.paragraphComments(
        _source,
        _book,
        _chapter,
        '正文',
        0,
        '${first.nextOffset}',
      ),
      throwsFormatException,
    );
    await expectLater(
      service.paragraphReplies(_source, _book, _chapter, '正文', 0, 'c1', null),
      throwsFormatException,
    );
    await expectLater(
      service.bookReviews(_source, _book),
      throwsFormatException,
    );
  });

  for (final empty in [false, true]) {
    testWidgets(empty ? '首屏为空时仍能翻到下一页' : '无 ID 段评不丢失，重复 ID 只显示一次', (
      tester,
    ) async {
      final service = LegadoBookService();
      addTearDown(service.close);
      final requests = <String?>[];
      final first = empty ? '[]' : '[{"text":"甲"},{"id":"shared","text":"重复"}]';
      final source = _source.copyWith(
        ruleComment: LegadoCommentRule(
          comments:
              '@js:JSON.stringify({"comments":page==1?$first:'
              '[{"text":"乙"},{"id":"shared","text":"重复"}],"hasMore":page==1,"next":page+2})',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              preset: ReaderThemePreset.light,
              ideas: const ChapterIdeas(
                paragraphs: [ParagraphIdeas(paraIndex: 0, count: 3)],
                chapterEndParaIndex: legadoChapterEndParaIndex,
              ),
              loadComments: (p, cursor) {
                requests.add(cursor);
                return service.paragraphComments(
                  source,
                  _book,
                  _chapter,
                  '正文',
                  p.paraIndex,
                  cursor,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('加载更多评论'));
      await tester.pumpAndSettle();
      expect(requests, [null, '3']);
      if (!empty) expect(find.text('甲', findRichText: true), findsOneWidget);
      expect(find.text('乙', findRichText: true), findsOneWidget);
      expect(find.text('重复', findRichText: true), findsOneWidget);
    });
  }

  testWidgets('书源详情滚动加载下一页，失败保留旧书评并按原游标重试', (tester) async {
    final service = _ReviewsService();
    addTearDown(service.close);
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoBookDetailPage(
          source: _source,
          book: _book,
          service: service,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('legado_detail_reviews')));
    await tester.pumpAndSettle();
    expect(find.text('全部书评 · 20'), findsOneWidget);
    expect(find.text('昨天'), findsWidgets);
    final list = find.descendant(
      of: find.byType(DetailReviewsSheet),
      matching: find.byType(ListView),
    );
    await tester.drag(list, const Offset(0, -1500));
    await tester.pumpAndSettle();
    expect(service.requests, [null, '3']);
    expect(find.text('书评 1-9'), findsOneWidget);
    final retry = find.text('加载失败，点击重试');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(service.requests, [null, '3', '3']);
    expect(find.text('书评 3-0'), findsOneWidget);
    expect(find.text('书评 1-9'), findsOneWidget);
  });
}
