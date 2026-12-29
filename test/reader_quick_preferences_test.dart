import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/reader_preferences_page.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fqapp/reader');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    messenger.setMockMethodCallHandler(channel, (_) async => null);
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> openReader(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ReaderPage(
          bookId: 'quick-preferences',
          title: '阅读偏好测试',
          chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '')],
          startIndex: 0,
          readerStore: MemoryReaderStore(),
          chapterCache: MemoryChapterCache(),
          chapterLoader: (_) async =>
              List.generate(45, (i) => '第 $i 段阅读正文。').join('\n\n'),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder item) async {
    await tester.ensureVisible(item);
    await pumpReaderAndSettle(tester);
    await tester.tap(item);
    await pumpReaderAndSettle(tester);
  }

  Future<void> openMenu(WidgetTester tester) async {
    await openReader(tester);
    await tester.tapAt(
      tester.getRect(find.byKey(const ValueKey('reader-page-surface'))).center,
    );
    await pumpReaderAndSettle(tester);
    await tap(tester, find.byKey(const ValueKey('reader-more-settings-entry')));
  }

  Future<void> choose(WidgetTester tester, String label, String option) async {
    await tap(tester, find.text(label));
    await tap(
      tester,
      find.widgetWithText(CheckedPopupMenuItem<String>, option),
    );
  }

  Color? paper(WidgetTester tester) => tester
      .widget<ReaderPagedView>(find.byType(ReaderPagedView))
      .backgroundColor;

  testWidgets('已有夜间偏好时菜单显示夜间，并可直接切回日间', (tester) async {
    await const ReaderPreferences(themePreset: ReaderThemePreset.dark).save();
    await openMenu(tester);
    expect(find.text('夜间'), findsOneWidget);
    await tap(tester, find.text('屏幕与显示'));
    await choose(tester, '阅读主题', '日间');
    expect(
      (await ReaderPreferences.load()).themePreset,
      ReaderThemePreset.light,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);

  testWidgets('跟随系统响应明暗切换并保持跟随选择', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await openMenu(tester);
    await tap(tester, find.text('屏幕与显示'));
    await choose(tester, '阅读主题', '跟随系统');
    await tap(tester, find.byTooltip('关闭屏幕与显示'));
    await tap(tester, find.byTooltip('关闭更多设置'));
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await pumpReaderAndSettle(tester);
    expect(paper(tester), ReaderThemePreset.dark.backgroundColor);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await pumpReaderAndSettle(tester);
    expect(paper(tester), ReaderThemePreset.light.backgroundColor);
    expect(
      (await ReaderMenuSettings.load()).text('readThemeMode.v1'),
      'follow',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);

  testWidgets('重新进入阅读页时按当前系统明暗恢复跟随模式', (tester) async {
    await const ReaderMenuSettings().update({
      'readThemeMode.v1': 'follow',
    }).save();
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await openReader(tester);
    expect(paper(tester), ReaderThemePreset.dark.backgroundColor);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);

  testWidgets('快捷菜单切换夜间不沿用日间自定义纸色', (tester) async {
    await const ReaderPreferences(
      themePreset: ReaderThemePreset.parchment,
      customBackgroundColor: 0xffffefcf,
    ).save();
    await openMenu(tester);
    await tap(tester, find.text('屏幕与显示'));
    await choose(tester, '阅读主题', '夜间');
    expect(
      (await ReaderPreferences.load()).effectiveBackgroundColor,
      ReaderThemePreset.dark.backgroundColor,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await openMenu(tester);
    await tap(tester, find.text('屏幕与显示'));
    await choose(tester, '阅读主题', '日间');
    final day = await ReaderPreferences.load();
    expect(day.themePreset, ReaderThemePreset.parchment);
    expect(day.effectiveBackgroundColor, const Color(0xffffefcf));
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);

  testWidgets('排版已选双页时翻页设置显示双页，单页选择生效并保存', (tester) async {
    const prefs = ReaderPreferences();
    await prefs
        .copyWith(style: prefs.style.update({'doubleHorizontalPage': 1}))
        .save();
    await openMenu(tester);
    await tap(tester, find.text('翻页与点击区域'));
    expect(find.text('始终双页'), findsOneWidget);
    await choose(tester, '横屏与平板分栏', '始终单页');
    expect(find.text('始终单页'), findsOneWidget);
    expect(
      (await ReaderPreferences.load()).columnsFor(const Size(900, 600)),
      1,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);

  testWidgets('从跟随改为同色的固定夜间可以跨重启保持', (tester) async {
    await const ReaderMenuSettings().update({
      'readThemeMode.v1': 'follow',
    }).save();
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await openMenu(tester);
    await tap(tester, find.text('屏幕与显示'));
    await choose(tester, '阅读主题', '夜间');
    await tester.pumpWidget(const SizedBox.shrink());
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await openReader(tester);
    expect(paper(tester), ReaderThemePreset.dark.backgroundColor);
    expect((await ReaderMenuSettings.load()).text('readThemeMode.v1'), 'night');
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);

  testWidgets('面板编辑过程中系统变暗，选择双页不会退出跟随', (tester) async {
    await const ReaderMenuSettings().update({
      'readThemeMode.v1': 'follow',
    }).save();
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await openMenu(tester);
    await tap(tester, find.text('翻页与点击区域'));
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await pumpReaderAndSettle(tester);
    await choose(tester, '横屏与平板分栏', '始终双页');
    await tap(tester, find.byTooltip('关闭翻页设置'));
    expect(paper(tester), ReaderThemePreset.dark.backgroundColor);
    expect(
      (await ReaderMenuSettings.load()).text('readThemeMode.v1'),
      'follow',
    );
    expect((await ReaderPreferences.load()).pageSpread, ReaderPageSpread.dual);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);

  testWidgets('应用设置手动选夜间后覆盖之前的跟随系统', (tester) async {
    await const ReaderMenuSettings().update({
      'readThemeMode.v1': 'follow',
    }).save();
    await pumpReaderWidget(
      tester,
      const MaterialApp(home: ReaderPreferencesPage()),
    );
    await pumpReaderAndSettle(tester);
    await tap(tester, find.text('夜间'));
    await tester.pump(const Duration(milliseconds: 300));
    await pumpReaderAndSettle(tester);
    expect((await ReaderMenuSettings.load()).text('readThemeMode.v1'), 'night');
    expect(
      (await ReaderPreferences.load()).themePreset,
      ReaderThemePreset.dark,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);

  testWidgets('独立排版恢复旧版分栏策略，不受全局单页偏好覆盖', (tester) async {
    await prepareReaderPortTestConfiguration(tester);
    await completeReaderIo(tester, () async {
      final store = ReaderStyleStore.instance;
      const id = 'spread-independent';
      const old = ReaderPreferences(columnMode: ReaderColumnMode.dual);
      await store.setIndependent(id, true, old);
      final result = await store.resolve(
        id,
        const ReaderPreferences(columnMode: ReaderColumnMode.single),
      );
      expect(result.pageSpread, ReaderPageSpread.wide);
      expect(result.columnsFor(const Size(600, 800)), 2);
    });
  });

  testWidgets('应用设置选择分栏同步到翻页面板并保留跟随', (tester) async {
    await const ReaderMenuSettings().update({
      'readThemeMode.v1': 'follow',
    }).save();
    await pumpReaderWidget(
      tester,
      const MaterialApp(home: ReaderPreferencesPage()),
    );
    await pumpReaderAndSettle(tester);
    await tester.scrollUntilVisible(
      find.text('双页模式'),
      350,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    await choose(tester, '双页模式', '横屏双页');
    await tester.pump(const Duration(milliseconds: 300));
    await pumpReaderAndSettle(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await openMenu(tester);
    expect(find.text('跟随系统'), findsOneWidget);
    await tap(tester, find.text('翻页与点击区域'));
    expect(find.text('横屏双页'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: android);
}
