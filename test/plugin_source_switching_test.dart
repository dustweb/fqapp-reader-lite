import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/widgets/book_source_switcher.dart';
import 'package:fqapp/widgets/plugin_capability_degraded.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const partialPlugin = InstalledPlugin(
    id: 'org.example.partial',
    name: '测试精简书源',
    version: '1.0.0',
    author: 'Tester',
    description: '仅支持搜索与正文',
    zipPath: '/tmp/partial.zip',
    capabilities: ['search', 'detail', 'chapters', 'content'],
    httpHosts: ['example.com'],
    signedRequestHosts: [],
    trustLevel: 'unsigned_third_party',
    enabled: true,
  );

  const fullPlugin = InstalledPlugin(
    id: 'org.fqapp.novel_official',
    name: '官方小说书源',
    version: '1.1.0',
    author: 'FQApp',
    description: '全能力官方书源',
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
  );

  test(
    'InstalledPlugin capability matrix reports supported & missing caps',
    () {
      expect(partialPlugin.supportsSearch, isTrue);
      expect(partialPlugin.supportsNovelFullChain, isTrue);
      expect(partialPlugin.supportsHome, isFalse);
      expect(partialPlugin.supportsCategories, isFalse);
      expect(partialPlugin.supportsRankings, isFalse);
      expect(partialPlugin.supportsBookReviews, isFalse);
      expect(partialPlugin.capabilityLabels, ['搜索', '详情', '正文']);

      expect(fullPlugin.isOfficial, isTrue);
      expect(fullPlugin.supportsHome, isTrue);
      expect(fullPlugin.supportsCategories, isTrue);
      expect(fullPlugin.supportsRankings, isTrue);
      expect(fullPlugin.supportsBookReviews, isTrue);
      expect(
        fullPlugin.capabilityLabels,
        containsAll([
          '首页',
          '搜索',
          '分类',
          '榜单',
          '详情',
          '正文',
          '评论',
          '听书',
          '短剧',
          '漫剧',
          '漫画',
        ]),
      );
    },
  );

  testWidgets('PluginCapabilityDegradedView shows explicit degradation copy', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: PluginCapabilityDegradedView(
            plugin: partialPlugin,
            capabilityLabel: '榜单',
          ),
        ),
      ),
    );
    expect(find.text('当前书源不支持「榜单」'), findsOneWidget);
    expect(find.textContaining('测试精简书源'), findsOneWidget);
    expect(find.text('切回内置默认'), findsOneWidget);
  });

  testWidgets('BookSourceSwitcherChip renders default source label', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await PluginManager.instance.setActiveSource(null);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: BookSourceSwitcherChip())),
      ),
    );
    expect(find.text('默认书源'), findsOneWidget);
  });
}
