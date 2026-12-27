import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Legado paragraph and chapter comments expose user avatars', () async {
    const payload =
        '{"comments":[{"id":"c1","text":"第一段评论","user":"书友甲",'
        '"avatar":"https://cdn.example.test/a.png","likes":3,"replies":2}],'
        '"total":1,"hasMore":false,"next":0}';
    final source = LegadoBookSource(
      bookSourceUrl: 'https://avatar.example.test',
      bookSourceName: '头像测试源',
      ruleComment: LegadoCommentRule(
        comments: '@js:JSON.stringify($payload)',
        chapterComments: '@js:JSON.stringify($payload)',
        replies:
            '@js:JSON.stringify({"replies":[{"id":"r1","text":"回复","user":"书友乙",'
            '"avatar":"http://cdn.example.test/b.png"}],"total":1})',
      ),
    );
    final book = LegadoBookItem(
      sourceUrl: source.bookSourceUrl,
      sourceName: source.bookSourceName,
      bookUrl: 'https://avatar.example.test/book/1',
      name: '测试小说',
      author: '测试作者',
    );
    final chapter = LegadoChapterItem(
      index: 0,
      title: '第一章',
      url: 'https://avatar.example.test/book/1/chapter/1',
    );
    final service = LegadoBookService(
      client: MockClient((_) async => http.Response('', 200)),
    );
    addTearDown(service.close);

    // Chapter-only sources have no in-text badges, but still allow opening
    // their discussion, even when the optional count rule returns no counts.
    for (final rule in ['', '@js:JSON.stringify({})']) {
      final chapterOnly = source.copyWith(
        ruleComment: LegadoCommentRule(
          ideas: rule,
          chapterComments: source.ruleComment!.chapterComments,
        ),
      );
      final ideas = await service.chapterIdeas(
        chapterOnly,
        book,
        chapter,
        '正文',
      );
      expect(ideas.isNotEmpty, isTrue);
      expect(ideas.bubbleCounts, isEmpty);
      expect(chapterEndIdeaCount(ideas), 0);
      final target = chapterEndIdeaTargetIndex(ideas);
      expect(target, legadoChapterEndParaIndex);
      final page = await service.paragraphComments(
        chapterOnly,
        book,
        chapter,
        '正文',
        target,
        null,
      );
      expect(page.comments.single.userAvatar, 'https://cdn.example.test/a.png');
    }

    for (final paraIndex in [0, legadoChapterEndParaIndex]) {
      final page = await service.paragraphComments(
        source,
        book,
        chapter,
        '第一段正文\n\n第二段正文',
        paraIndex,
        null,
      );
      expect(page.comments, hasLength(1));
      expect(page.comments.single.userAvatar, 'https://cdn.example.test/a.png');
    }

    final replyPage = await service.paragraphReplies(
      source,
      book,
      chapter,
      '第一段正文\n\n第二段正文',
      0,
      'c1',
      null,
    );
    expect(replyPage.replies, hasLength(1));
    expect(
      replyPage.replies.single.userAvatar,
      'https://cdn.example.test/b.png',
    );
  });
}
