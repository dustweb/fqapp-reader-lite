import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/audio_playback_choice.dart';
import 'package:fqapp/widgets/audio/audio_sleep_timer.dart';
import 'package:fqapp/widgets/audio/audio_speed_controls.dart';
import 'package:fqapp/widgets/audio/audio_quick_rows.dart';
import 'package:fqapp/widgets/home/home_sheet.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    themeModeNotifier.value = ThemeMode.light;
    oledModeNotifier.value = false;
    einkModeNotifier.value = false;
  });

  tearDown(() {
    themeModeNotifier.value = ThemeMode.system;
    oledModeNotifier.value = false;
    einkModeNotifier.value = false;
  });

  testWidgets(
    'speed presets wrap on a small screen and the slider respects both limits',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var rate = 1.2;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.dark),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => HomeSheetFrame(
                title: '播放速度',
                children: [
                  AudioSpeedControls(
                    rate: rate,
                    minRate: .5,
                    maxRate: 3,
                    onChanged: (value) => setState(() => rate = value),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getTopLeft(find.widgetWithText(TextButton, '1.25×')).dy,
        greaterThanOrEqualTo(
          tester.getBottomLeft(find.widgetWithText(TextButton, '原速')).dy,
        ),
      );
      final slider = find.byKey(const ValueKey('audio-speed-slider'));
      expect(tester.widget<Slider>(slider).divisions, 50);
      await tester.drag(slider, const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(rate, .5);
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, LucideIcons.minus),
            )
            .onPressed,
        isNull,
      );
      await tester.drag(slider, const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(rate, 3);
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, LucideIcons.plus),
            )
            .onPressed,
        isNull,
      );
      await tester.ensureVisible(find.text('2.5×'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2.5×'));
      await tester.pumpAndSettle();
      expect(rate, 2.5);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('sleep timer stays usable on a narrow screen with large text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    SleepTimerChoice? choice;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                choice = await showHomeSheet<SleepTimerChoice>(
                  context: context,
                  title: '定时关闭',
                  children: const [
                    AudioSleepTimerOptions(
                      current: SleepTimerChoice.chapters(999),
                      autoAdvance: false,
                    ),
                  ],
                );
              },
              child: const Text('定时'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('定时'));
    await tester.pumpAndSettle();
    expect(find.text('听完 999 章'), findsOneWidget);
    await tester.ensureVisible(find.text('自定义时长'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义时长'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('sleep_custom_value')),
      '1440',
    );
    await tester.pump();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(choice, const SleepTimerChoice.minutes(1440));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'playback settings renders 3-column quick cards and a unified settings card without catalog',
    (tester) async {
      await _mount(tester, _Session());
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();

      expect(find.byType(HomeSheetFrame), findsOneWidget);
      expect(find.text('播放设置'), findsOneWidget);

      // 顶部三列快捷卡横向等高排列。
      final rateRect = tester.getRect(find.byKey(const Key('audio_more_rate')));
      final timerRect = tester.getRect(
        find.byKey(const Key('audio_more_timer')),
      );
      final toneRect = tester.getRect(find.byKey(const Key('audio_more_tone')));
      expect(rateRect.top, closeTo(timerRect.top, 0.5));
      expect(timerRect.top, closeTo(toneRect.top, 0.5));
      expect(rateRect.height, closeTo(timerRect.height, 0.5));
      expect(timerRect.height, closeTo(toneRect.height, 0.5));
      expect(rateRect.right, lessThan(timerRect.left));
      expect(timerRect.right, lessThan(toneRect.left));

      // 下方单卡走统一 SettingsRow + SettingsSwitch，移除书籍目录和冗余「不跳过」副标题。
      expect(find.byType(SettingsRow), findsNWidgets(11));
      expect(find.text('AI 听书回顾'), findsOneWidget);
      expect(find.text('预加载与备用音色'), findsOneWidget);
      expect(find.text('续听与回溯'), findsOneWidget);
      expect(find.widgetWithText(SettingsRow, '离线识别字幕'), findsOneWidget);
      expect(find.text('听书统计'), findsOneWidget);
      expect(find.text('智能跳过重复片段'), findsOneWidget);
      expect(find.text('听书书签'), findsOneWidget);
      expect(find.byType(SettingsSwitch), findsNWidgets(3));
      final smart = find.widgetWithText(SettingsRow, '智能跳过重复片段');
      final toggle = find.descendant(
        of: smart,
        matching: find.byType(SettingsSwitch),
      );
      expect(tester.widget<SettingsSwitch>(toggle).value, isFalse);
      await tester.ensureVisible(smart);
      await tester.tap(smart);
      await tester.pumpAndSettle();
      expect(tester.widget<SettingsSwitch>(toggle).value, isTrue);
      expect(find.text('书籍目录'), findsNothing);
      expect(find.text('不跳过'), findsNothing);
      expect(find.text('跳过片头'), findsOneWidget);
      expect(find.text('跳过片尾'), findsOneWidget);
      expect(find.text('自动下一章'), findsOneWidget);
      expect(find.text('后台听书与保活'), findsOneWidget);
      expect(find.text('切到后台或锁屏时继续播放'), findsOneWidget);
      final stats = find.text('听书统计');
      await tester.ensureVisible(stats);
      await tester.tap(stats);
      await tester.pumpAndSettle();
      expect(find.text('今日听书'), findsOneWidget);
      expect(find.text('最近收听'), findsOneWidget);
      expect(find.text('睡眠定时记录'), findsOneWidget);
    },
  );

  testWidgets('记住当前位置使用点开跳点时的最新进度', (tester) async {
    final session = _Session();
    await _mount(tester, session);
    session.player.emitPosition(const Duration(seconds: 10));
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    session.player.emitPosition(const Duration(seconds: 32));
    await tester.pump();
    await tester.tap(find.byKey(const Key('audio_skip_intro')));
    await tester.pumpAndSettle();
    expect(find.textContaining('本书32秒'), findsOneWidget);
  });

  testWidgets(
    'skip intro picker uses HomeSheetFrame and updates the open settings sheet live',
    (tester) async {
      await _mount(tester, _Session());
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('audio_skip_intro')));
      await tester.pumpAndSettle();

      expect(find.byType(HomeSheetFrame), findsNWidgets(2));
      expect(find.text('15 秒'), findsOneWidget);

      await tester.tap(find.text('15 秒'));
      await tester.pumpAndSettle();

      expect(find.byType(HomeSheetFrame), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('audio_skip_intro')),
          matching: find.text('15 秒'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'playback settings renders cleanly in dark mode on narrow screens without overflow',
    (tester) async {
      themeModeNotifier.value = ThemeMode.dark;
      await _mount(
        tester,
        _Session(),
        theme: AppTheme.createTheme(Brightness.dark),
        size: const Size(320, 680),
      );
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();

      expect(find.byType(AudioQuickRows), findsOneWidget);
      expect(find.byType(SettingsSwitch), findsNWidgets(3));
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

Future<void> _mount(
  WidgetTester tester,
  _Session session, {
  ThemeData? theme,
  Size size = const Size(390, 844),
}) async {
  await tester.binding.setSurfaceSize(size);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(null);
  });
  await tester.pumpWidget(session.app(theme: theme));
  await _flush(tester);
}

class _Session {
  late ControlledNativePlayer player;
  Widget app({ThemeData? theme}) => MaterialApp(
    theme: theme ?? AppTheme.createTheme(Brightness.light),
    home: AudioPage(
      bookId: 'book',
      title: '测试听书',
      chapters: [
        Chapter(itemId: '1', title: '第1章 表现的不错', volumeName: '第一卷'),
        Chapter(itemId: '2', title: '第2章 继续前行', volumeName: '第一卷'),
      ],
      historyStore: ControlledReaderStore(),
      sourceLoader: (id, {toneId}) async => AudioSource(
        itemId: id,
        url: 'https://example.invalid/$id-${toneId ?? '0'}.mp3',
        toneId: toneId ?? '0',
      ),
      voicesLoader: () async => const [],
      subtitleLoader: (_, _) async => SubtitleTrack.empty,
      timePointLoader: (_, _) async => AudioTimeTrack.empty,
      excerptLoader: (_) async => null,
      extrasLoader: (_) async => const AudioExtras(
        tones: AudioToneSet(
          genreType: 0,
          ttsTones: [AudioTone(id: '0', title: '升级版')],
        ),
      ),
      playerFactory: () => player = ControlledNativePlayer(),
    ),
  );
}
