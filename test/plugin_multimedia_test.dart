import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/pages/plugin_source_pages.dart';
import 'package:fqapp/services/plugin_manager.dart';

void main() {
  test(
    'InstalledPlugin detects full 5-media coverage (novel/audio/drama/motion_comic/comic)',
    () {
      const fullMedia = InstalledPlugin(
        id: 'org.fqapp.novel_official',
        name: '官方全媒体书源',
        version: '1.2.0',
        author: 'FQApp',
        description: '覆盖小说/听书/短剧/漫剧/漫画',
        zipPath: '/tmp/official.zip',
        capabilities: [
          'home',
          'search',
          'categories',
          'rankings',
          'detail',
          'chapters',
          'content',
          'bookReviews',
          'audio',
          'drama',
          'motion_comic',
          'comic',
        ],
        httpHosts: [],
        signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
        trustLevel: 'official',
        enabled: true,
        publisher: 'official:org.fqapp',
      );

      expect(fullMedia.supportsNovelFullChain, isTrue);
      expect(fullMedia.supportsAudio, isTrue);
      expect(fullMedia.supportsDrama, isTrue);
      expect(fullMedia.supportsMotionComic, isTrue);
      expect(fullMedia.supportsComic, isTrue);
      expect(fullMedia.supportsAllFiveMediaTypes, isTrue);
    },
  );

  testWidgets(
    'Reader Lite shows recommendations, novels and audio, with search for a source without home',
    (tester) async {
      const plugin = InstalledPlugin(
        id: 'org.fqapp.novel_official',
        name: '小说书源',
        version: '1.0.0',
        author: 'fqapp',
        description: '小说',
        zipPath: '/tmp/novel.zip',
        capabilities: ['search', 'detail', 'chapters', 'content'],
        httpHosts: [],
        signedRequestHosts: [],
        trustLevel: 'unsigned_third_party',
        enabled: true,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: PluginSourceHomeBody(plugin: plugin)),
        ),
      );
      for (final label in ['推荐', '小说', '听书']) {
        expect(find.text(label), findsOneWidget);
      }
      for (final label in ['短剧', '漫剧', '漫画']) {
        expect(find.text(label), findsNothing);
      }
      await tester.tap(
        find.byKey(const ValueKey('plugin_media_channel_audio')),
      );
      await tester.pumpAndSettle();
      expect(find.text('当前书源不支持「听书频道」'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('plugin_media_channel_novel')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索小说'));
      await tester.pumpAndSettle();
      expect(find.text('小说书源'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
    },
  );
}
