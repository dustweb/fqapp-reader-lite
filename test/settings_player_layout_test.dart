import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/pages/settings_category_page.dart';
import 'package:fqapp/pages/system_tts_settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/desktop_volume_boost.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/drama_mute_preferences.dart';
import 'package:fqapp/services/player_layout_preferences.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/widgets/desktop_settings_body.dart';
import 'package:fqapp/widgets/settings/settings_archive_rows.dart';
import 'package:fqapp/widgets/wenku/wenku_overlay.dart';

import 'support/app_ui_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DramaMutePreferences.instance.resetForTest();
    AudioPreferences.instance.resetForTest();
    PlayerLayoutPreferences.mode.value = PlayerLayoutMode.immersive;
    themeModeNotifier.value = ThemeMode.light;
  });

  tearDown(() {
    AudioPreferences.instance.resetForTest();
    PlayerLayoutPreferences.mode.value = PlayerLayoutMode.immersive;
    themeModeNotifier.value = ThemeMode.system;
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> mountSettings(
    WidgetTester tester, {
    Size window = const Size(430, 900),
  }) async {
    await tester.binding.setSurfaceSize(window);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openCategory(WidgetTester tester, String title) async {
    final entry = find.byKey(ValueKey('settings-entry-$title'));
    await tester.scrollUntilVisible(
      entry,
      240,
      // The collapsing layout places the categories sliver inside the
      // viewport. The search field owns a separate horizontal scrollable.
      scrollable: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(entry));
    await tester.pumpAndSettle();
  }

  testWidgets('外观与显示可预览和选择书架文件夹样式', (tester) async {
    final view = ShelfViewStore.instance..resetForTest();
    addTearDown(view.resetForTest);
    await mountSettings(tester);
    await openCategory(tester, '外观与显示');
    final item = find.text('书架文件夹样式');
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(find.text('四宫格'), findsOneWidget);
    expect(find.text('极简四宫格'), findsOneWidget);
    await tester.tap(find.text('书籍堆叠'));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(ShelfViewStore.folderStyleKey), 'stacked');
  });

  testWidgets('unread count toggle writes the shelf preference', (
    tester,
  ) async {
    final view = ShelfViewStore.instance..resetForTest();
    addTearDown(view.resetForTest);
    await mountSettings(tester);
    await openCategory(tester, '外观与显示');
    final toggle = find.text('书架显示未读章数');
    expect(view.state.showUnreadCount, isFalse);
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(view.state.showUnreadCount, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(ShelfViewStore.unreadCountKey), isTrue);
  });

  // 设置菜单选项在弹层里的定位：行内 selector 与菜单项可能显示同一个文案。
  Finder menuOption(String label) => find.descendant(
    of: find.byType(GlassMenuItem),
    matching: find.text(label),
  );

  test('启动时同步恢复短剧静音，异常值允许重读，用户操作优先', () async {
    const key = 'drama_mute_when_cold_start';
    final mute = DramaMutePreferences.instance;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, true);
    mute.loadFrom(prefs);
    expect(mute.muteWhenColdStart.value, isTrue);

    mute.resetForTest();
    await prefs.setString(key, 'invalid');
    await mute.load();
    expect(mute.muteWhenColdStart.value, isFalse);
    await prefs.setBool(key, true);
    final loading = mute.load();
    expect(mute.load(), same(loading));
    await loading;
    expect(mute.muteWhenColdStart.value, isTrue);

    mute.resetForTest();
    await Future.wait([mute.load(), mute.set(false)]);
    expect(mute.muteWhenColdStart.value, isFalse);
    expect(prefs.getBool(key), isFalse);
  });

  for (final style in AppThemeStyle.values) {
    testWidgets('Android ${style.name} 短剧设置恢复默认静音并移除两个自动小窗入口', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({
        'drama_mute_when_cold_start': true,
        'player_floating_window_enabled': true,
        'player_picture_in_picture_auto_enter': true,
      });
      final enabled = DramaFeaturePreferences.instance.enabled;
      final wasEnabled = enabled.value;
      enabled.value = true;
      addTearDown(() => enabled.value = wasEnabled);
      final store = AppThemeStyleStore()..value = style;
      addTearDown(store.dispose);
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        AppUiHost(store: store, home: const SettingsPage()),
      );
      await tester.pumpAndSettle();
      await openCategory(tester, '听书与短剧');
      await tester.scrollUntilVisible(
        find.text('视频解码器'),
        200,
        scrollable: find.byType(Scrollable).first,
      );

      expect(find.text('开启应用时默认静音'), findsOneWidget);
      expect(find.text('音量增强'), findsNothing);
      final muteRow = tester
          .widgetList<SettingsToggleRow>(find.byType(SettingsToggleRow))
          .singleWhere((row) => row.title == '开启应用时默认静音');
      expect(muteRow.value, isTrue);
      expect(find.text('默认清晰度'), findsOneWidget);
      expect(find.text('短剧预加载'), findsOneWidget);
      expect(find.text('仅在 Wi-Fi 下预加载短剧'), findsOneWidget);
      expect(find.text('视频解码器'), findsOneWidget);
      expect(find.text('离开应用时自动进入小窗'), findsNothing);
      expect(find.text('切后台悬浮窗播放'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('短剧关闭时搜索预加载和清晰度不会命中空分类', (tester) async {
    final enabled = DramaFeaturePreferences.instance.enabled;
    final previous = enabled.value;
    addTearDown(() => enabled.value = previous);
    enabled.value = false;
    await mountSettings(tester);
    for (final query in ['预加载', '清晰度', '1080p']) {
      await tester.enterText(
        find.byKey(const ValueKey('settings-search')),
        query,
      );
      await tester.pumpAndSettle();
      expect(find.text('未找到匹配的设置项'), findsOneWidget, reason: query);
    }
  });

  testWidgets('墨水屏下短剧开关说明隐藏原因且无法改写偏好', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    await mountSettings(tester);
    await openCategory(tester, '听书与短剧');
    await tester.scrollUntilVisible(
      find.text('短剧功能'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    SettingsToggleRow toggle() => tester.widget<SettingsToggleRow>(
      find.widgetWithText(SettingsToggleRow, '短剧功能'),
    );
    expect(toggle().value, isTrue);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.text('墨水屏模式下自动隐藏短剧和漫剧'), findsOneWidget);
    expect(toggle().onChanged, isNull);
    expect(toggle().value, isFalse);
    expect(find.text('播放页布局'), findsNothing);
    expect(find.text('默认清晰度'), findsNothing);
    expect(DramaFeaturePreferences.instance.enabled.value, isTrue);
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(toggle().value, isTrue);
    expect(toggle().onChanged, isNotNull);
  });

  testWidgets('关闭短剧后隐藏播放设置，开关仍能重新打开', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final enabled = DramaFeaturePreferences.instance.enabled;
      addTearDown(() => enabled.value = true);
      await mountSettings(tester);

      await openCategory(tester, '听书与短剧');
      await tester.scrollUntilVisible(
        find.text('视频解码器'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('播放页布局'), findsOneWidget);
      expect(find.text('开启应用时默认静音'), findsOneWidget);
      final toggle = find.text('短剧功能');
      await tester.scrollUntilVisible(
        toggle,
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(enabled.value, isFalse);
      expect(toggle, findsOneWidget);
      expect(find.text('播放页布局'), findsNothing);
      expect(find.text('默认清晰度'), findsNothing);
      expect(find.text('开启应用时默认静音'), findsNothing);
      expect(find.text('视频解码器'), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await openCategory(tester, '数据与同步');
      expect(find.text('短剧离线缓存'), findsNothing);
      expect(find.text('离线缓存'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await openCategory(tester, '听书与短剧');
      await tester.scrollUntilVisible(
        toggle,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(enabled.value, isTrue);
      await tester.scrollUntilVisible(
        find.text('播放页布局'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('播放页布局'), findsOneWidget);
      expect(find.text('默认清晰度'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  group('默认清晰度', () {
    final row = find.byKey(const ValueKey('settings-drama-playback-quality'));
    Finder current(String label) =>
        find.descendant(of: row, matching: find.text(label));

    setUp(QualityMemory.clearForTesting);
    tearDown(QualityMemory.clearForTesting);

    testWidgets('从设置搜索进入弹层，选档后更新当前值并在重载后保留', (tester) async {
      await QualityMemory.load();
      await mountSettings(tester);
      final search = find.byKey(const ValueKey('settings-search'));
      for (final query in ['短剧全局清晰度', '清晰度', '画质', '1080p', '540p']) {
        await tester.enterText(search, query);
        await tester.pumpAndSettle();
        expect(find.text('默认清晰度'), findsOneWidget, reason: query);
      }
      await tester.tap(find.text('默认清晰度'));
      await tester.pumpAndSettle();
      expect(row.hitTestable(), findsOneWidget);
      expect(current('自动'), findsOneWidget);
      expect(find.textContaining('下载设置不变'), findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      for (final label in [
        '自动',
        '始终最高',
        '1080P',
        '720P',
        '540P',
        '480P',
        '360P',
      ]) {
        expect(menuOption(label), findsOneWidget);
      }
      await tester.tap(menuOption('540P'));
      await tester.pumpAndSettle();
      expect(current('540P'), findsOneWidget);
      expect(QualityMemory.preference.value, DramaPlaybackQuality.p540);
      await tester.pumpWidget(const SizedBox.shrink());
      QualityMemory.clearForTesting();
      SharedPreferences.resetStatic();
      await QualityMemory.load();
      expect(QualityMemory.preference.value, DramaPlaybackQuality.p540);
      expect(tester.takeException(), isNull);
    });

    testWidgets('深色经典主题窄屏大字号可滚动选择最后一档', (tester) async {
      await QualityMemory.load();
      final store = AppThemeStyleStore()..value = AppThemeStyle.classic;
      addTearDown(store.dispose);
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        AppUiHost(
          store: store,
          brightness: Brightness.dark,
          home: const SettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
      await openCategory(tester, '听书与短剧');
      await tester.scrollUntilVisible(
        row,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      final last = find.widgetWithText(ListTile, '360P');
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(current('360P'), findsOneWidget);
      expect(QualityMemory.preference.value, DramaPlaybackQuality.p360);
      expect(tester.takeException(), isNull);
    });

    testWidgets('保存失败保留原选项和提示，仍可重新选择', (tester) async {
      final original = SharedPreferencesStorePlatform.instance;
      final store = _RejectNextPreferenceWrite();
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() {
        SharedPreferences.resetStatic();
        SharedPreferencesStorePlatform.instance = original;
      });
      await QualityMemory.load();
      await QualityMemory.setPreference(DramaPlaybackQuality.p480);
      await mountSettings(tester);
      await openCategory(tester, '听书与短剧');
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(current('480P'), findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      store.rejectNext = true;
      await tester.tap(menuOption('始终最高'));
      await tester.pumpAndSettle();
      expect(find.text('默认清晰度保存失败，已保留原设置'), findsOneWidget);
      expect(current('480P'), findsOneWidget);
      expect(QualityMemory.preference.value, DramaPlaybackQuality.p480);
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(menuOption('始终最高'));
      await tester.pumpAndSettle();
      expect(current('始终最高'), findsOneWidget);
      expect(QualityMemory.preference.value, DramaPlaybackQuality.highest);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('听书与短剧分类里的播放页布局三选一并落盘', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await mountSettings(tester);
      await openCategory(tester, '听书与短剧');
      await tester.scrollUntilVisible(
        find.text('播放页布局'),
        200,
        scrollable: find.byType(Scrollable).first,
      );

      expect(find.text('播放页布局'), findsOneWidget);
      // 行尾先显示当前选择（默认沉浸式）。
      expect(find.text('沉浸式'), findsOneWidget);

      await tester.tap(find.text('播放页布局'));
      await tester.pumpAndSettle();

      // 上游 GlassSettingMenu 没有弹层标题，直接列出选项。
      for (final mode in PlayerLayoutMode.values) {
        expect(menuOption(mode.label), findsOneWidget);
      }

      await tester.tap(menuOption('始终分屏'));
      await tester.pumpAndSettle();

      expect(PlayerLayoutPreferences.mode.value, PlayerLayoutMode.split);
      final sp = await SharedPreferences.getInstance();
      expect(sp.getString(PlayerLayoutPreferences.key), 'split');
      // 弹层关闭后行尾跟随新选择，旧的「沉浸式」不再出现。
      expect(find.text('始终分屏'), findsOneWidget);
      expect(find.text('沉浸式'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('选择与当前一致时不重复落盘也不报错', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      PlayerLayoutPreferences.mode.value = PlayerLayoutMode.auto;
      await mountSettings(tester);
      await openCategory(tester, '听书与短剧');
      await tester.scrollUntilVisible(
        find.text('播放页布局'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      // 行内保留短标签，弹层里仍是完整标签。
      expect(find.text('自动分屏'), findsOneWidget);

      await tester.tap(find.text('播放页布局'));
      await tester.pumpAndSettle();
      expect(menuOption('自动适配布局'), findsOneWidget);
      expect(find.text('自动分屏'), findsOneWidget);
      await tester.tap(menuOption('自动适配布局'));
      await tester.pumpAndSettle();

      // 早退分支：偏好不变，也没有失败提示。
      expect(PlayerLayoutPreferences.mode.value, PlayerLayoutMode.auto);
      expect(find.text('自动分屏'), findsOneWidget);
      expect(find.text('未能保存播放页布局，已恢复原设置'), findsNothing);
      // 真正的「不重复落盘」：SP 里仍是初始的「未写入」状态。
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PlayerLayoutPreferences.key), isNull);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final style in AppThemeStyle.values) {
    testWidgets('Linux ${style.name} 隐藏手机设置并保留后台听书与系统朗读', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        SharedPreferences.setMockInitialValues({
          PlayerLayoutPreferences.key: 'split',
          'audio_rate_engine': 'wsola',
          'player_floating_window_enabled': true,
          'player_video_decoder': 'software',
          'drama_mute_when_cold_start': true,
        });
        final store = AppThemeStyleStore()..value = style;
        addTearDown(store.dispose);
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        const ttsChannel = MethodChannel('fqapp/system_tts');
        final messenger = tester.binding.defaultBinaryMessenger;
        var engineQueries = 0;
        messenger.setMockMethodCallHandler(ttsChannel, (call) async {
          if (call.method == 'engines') {
            engineQueries++;
            return {'engines': <Object?>[], 'defaultEngine': null};
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(ttsChannel, null));
        await tester.pumpWidget(
          AppUiHost(store: store, home: const SettingsPage()),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DesktopSettingsBody), findsNothing);
        expect(find.text('外观与显示'), findsOneWidget);
        expect(find.text('短剧设置'), findsNothing);

        await openCategory(tester, '外观与显示');
        expect(find.text('主题模式'), findsOneWidget);
        expect(find.text('播放页布局'), findsNothing);
        Navigator.of(tester.element(find.byType(SettingsCategoryPage))).pop();
        await tester.pumpAndSettle();

        await openCategory(tester, '数据与同步');
        expect(find.text('离线缓存'), findsOneWidget);
        expect(find.text('查看下载进度、重试失败任务并清理离线缓存占用'), findsOneWidget);
        Navigator.of(tester.element(find.byType(SettingsCategoryPage))).pop();
        await tester.pumpAndSettle();

        await openCategory(tester, '听书与短剧');
        expect(find.text('短剧播放'), findsNothing);
        expect(find.text('默认清晰度'), findsNothing);
        expect(find.text('听书变速引擎'), findsNothing);
        expect(find.text('后台听书与保活'), findsOneWidget);
        await tester.tap(find.text('后台听书与保活'));
        await tester.pumpAndSettle();
        expect(AudioPreferences.instance.backgroundPlayback.value, isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('audio_background_playback_enabled'), isFalse);
        expect(prefs.getString(PlayerLayoutPreferences.key), 'split');
        expect(prefs.getString('audio_rate_engine'), 'wsola');
        expect(prefs.getBool('player_floating_window_enabled'), isTrue);
        expect(prefs.getString('player_video_decoder'), 'software');
        expect(prefs.getBool('drama_mute_when_cold_start'), isTrue);

        await tester.tap(find.text('系统朗读'));
        await tester.pumpAndSettle();
        expect(find.byType(SystemTtsSettingsPage), findsOneWidget);
        expect(engineQueries, 1);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('桌面短剧设置支持手输增益、取消、预设、范围校验和关闭', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final prefs = await SharedPreferences.getInstance();
    DesktopVideoGain.instance.loadFrom(prefs);
    final enabled = DramaFeaturePreferences.instance.enabled;
    final previous = enabled.value;
    enabled.value = true;
    addTearDown(() => enabled.value = previous);
    try {
      await mountSettings(tester, window: const Size(1280, 800));
      await tester.tap(find.byKey(const ValueKey('settings-entry-听书与短剧')));
      await tester.pumpAndSettle();
      final row = find.text('音量增强');
      final input = find.byKey(const ValueKey('video-gain-input'));
      Future<void> edit() async {
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(input, findsOneWidget);
      }

      await edit();
      for (final value in ['', '-1', '5.5', '13', '0xA']) {
        await tester.enterText(input, value);
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(find.text('请输入 0～12 的整数'), findsOneWidget);
        expect(prefs.containsKey(DesktopVideoGain.key), isFalse);
      }
      await tester.enterText(input, '8');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('+8 dB'), findsOneWidget);
      expect(prefs.getInt(DesktopVideoGain.key), 8);
      await edit();
      await tester.tap(find.text('+6'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(prefs.getInt(DesktopVideoGain.key), 8);
      await edit();
      await tester.tap(find.text('关闭').last);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(prefs.getInt(DesktopVideoGain.key), 0);
      expect(find.text('+8 dB'), findsNothing);
      enabled.value = false;
      await tester.pumpAndSettle();
      expect(row, findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('桌面端不提供播放页布局入口', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await mountSettings(tester, window: const Size(1280, 800));
      // Windows 走桌面设置台，默认侧栏已选中外观与显示。
      expect(find.text('主题模式'), findsOneWidget);
      expect(find.text('播放页布局'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('settings-entry-听书与短剧')));
      await tester.pumpAndSettle();
      expect(find.text('播放页布局'), findsNothing);
      expect(find.text('默认清晰度'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

class _RejectNextPreferenceWrite extends InMemorySharedPreferencesStore {
  _RejectNextPreferenceWrite() : super.empty();

  bool rejectNext = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (!rejectNext) return super.setValue(valueType, key, value);
    rejectNext = false;
    return false;
  }
}
