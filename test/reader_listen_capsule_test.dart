import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/cached_book_reader.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/system_tts_settings_page.dart';
import 'package:fqapp/pages/tts_player_page.dart';
import 'package:fqapp/services/audio_floating_routes.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/chapter_cache_store.dart' show CachedBook;
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/platform_capabilities.dart';
import 'package:fqapp/widgets/reader/reader_listen_button.dart';
import 'package:fqapp/widgets/reader/reader_listen_capsule.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart'
    show
        MemoryChapterCache,
        MemoryReaderStore,
        disposeReaderPortTestConfiguration,
        prepareReaderPortTestConfiguration,
        pumpReaderAndSettle,
        setSingleChapterPrefs;

/// 阅读页菜单里那颗胶囊（`ReaderListenCapsuleHost`）的规矩：
///
/// * 三点：朗读中给朗读设置，暂停/没在播给「选择播放引擎」——暂停时用户多
///   半是要换一套来源重听，以前无条件跳设置页等于把「换引擎」藏起来了。
/// * 选完引擎立即接续：暂停的会话按新引擎接着播，不再让用户关掉重进。
/// * 封面：回到书页。菜单就长在书页上，收起菜单即可，不另开控制页。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);
  const more = ValueKey('reader-menu-more');
  const open = ValueKey('reader-menu-open');
  const toggle = ValueKey('reader-menu-toggle');

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const methods = MethodChannel('fqapp/system_tts');
  const events = MethodChannel('fqapp/system_tts_events');
  const nativePlayer = MethodChannel('fqapp/native_player');
  final ttsCalls = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
    ttsCalls.clear();
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(nativePlayer, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      ttsCalls.add(call.method);
      return call.method == 'initialize' ? 4000 : null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(events, null);
    messenger.setMockMethodCallHandler(methods, null);
    messenger.setMockMethodCallHandler(nativePlayer, null);
  });

  testWidgets('朗读中三点给朗读设置', (tester) async {
    final app = await _mount(tester);
    await _startTts(app, tester);

    await tester.tap(find.byKey(more));
    await _flush(tester);
    expect(find.byKey(const ValueKey('capsule-more-engine')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('capsule-more-tts-settings')));
    await _flush(tester);
    expect(find.byType(SystemTtsSettingsPage), findsOneWidget);
    expect(find.text('选择播放引擎'), findsNothing);
  });

  testWidgets('暂停后三点给选择播放引擎，不再是设置页', (tester) async {
    final app = await _mount(tester);
    await _startTts(app, tester);

    await tester.tap(find.byKey(toggle));
    await _flush(tester);

    await tester.tap(find.byKey(more));
    await _flush(tester);
    expect(find.text('选择播放引擎'), findsOneWidget);
    expect(find.byType(SystemTtsSettingsPage), findsNothing);
  });

  testWidgets('播放中展开、切换和收起全屏朗读不重启引擎', (tester) async {
    final app = await _mount(tester);
    await _startTts(app, tester);
    ttsCalls.clear();
    await tester.tap(find.byKey(more));
    await _flush(tester);
    await tester.tap(find.text('全屏朗读'));
    await _flush(tester);
    expect(find.text('情景'), findsNothing);
    final routes = AudioFloatingRouteScope.read(
      tester.element(find.byType(TtsPlayerPage)),
    )!;
    expect(routes.visible, isFalse);
    await tester.tap(find.text('原文'));
    await _flush(tester);
    expect(find.text('A sentence to speak.'), findsOneWidget);
    await tester.tap(find.text('沉浸'));
    await _flush(tester);
    await tester.tap(find.byTooltip('收起朗读'));
    await _flush(tester);
    expect(find.byType(TtsPlayerPage), findsNothing);
    expect(routes.visible, isTrue);
    await tester.longPress(find.byKey(open));
    await _flush(tester);
    expect(find.byType(TtsPlayerPage), findsOneWidget);
    await tester.tap(find.text('原文'));
    await _flush(tester);
    await tester.tap(find.byTooltip('收起朗读'));
    await _flush(tester);
    await tester.longPress(find.byKey(open));
    await _flush(tester);
    expect(find.text('A sentence to speak.'), findsOneWidget);
    expect(app.openBookCalls, 0);
    expect(ListeningSession.instance.playing, isTrue);
    expect(ttsCalls, isNot(contains('speak')));
    expect(ttsCalls, isNot(contains('stop')));
  });

  testWidgets('暂停时点句保留位置，情景纠错、拖动和跨章共用同一个会话', (tester) async {
    SharedPreferences.setMockInitialValues({'tts_roles_v1_local:cast': true});
    final app = await _mount(tester);
    await AudioPlaybackScope.startSystemTts(
      app.navigator.currentContext!,
      SystemTtsBook(
        bookId: 'local:cast',
        title: '海边小镇',
        chapters: [
          for (var i = 1; i < 3; i++)
            Chapter(itemId: 'c$i', title: '第$i章', volumeName: ''),
        ],
        startIndex: 0,
        localOnly: true,
        initialContent: ChapterContent.fromCacheText(
          '林风说道：“回来了。”\n小夏问道：“还出海吗？”\n${'潮水🌊退去。' * 35}',
        ),
        textLoader: (_) async => '灯塔亮了。',
        historyStore: MemoryReaderStore(),
      ),
    );
    await _flush(tester);
    await tester.tap(find.byKey(toggle));
    await _flush(tester);
    ttsCalls.clear();
    await tester.tap(find.byKey(more));
    await _flush(tester);
    await tester.tap(find.text('全屏朗读'));
    await _flush(tester);
    final tts = tester.widget<TtsPlayerPage>(find.byType(TtsPlayerPage)).tts;
    final selectedTab = find.ancestor(
      of: find.text('沉浸'),
      matching: find.byType(TextButton),
    );
    expect(tester.getSize(selectedTab).height, 26);
    expect(
      tester.getCenter(find.text('情景')).dx,
      closeTo(tester.getCenter(find.byType(TtsPlayerPage)).dx, 1),
    );
    await tester.tap(find.text('原文'));
    await _flush(tester);
    await tester.tap(find.text('“回来了。”'));
    await _flush(tester);
    expect(tts.spokenOffset, tts.spokenText.indexOf('“回来了。”'));
    expect(tts.wantPlay, isFalse);
    await tester.drag(find.text('“回来了。”'), const Offset(0, -175));
    await _flush(tester);
    await tester.tap(find.text('回到当前句'));
    await _flush(tester);
    await tester.tap(find.text('情景'));
    await _flush(tester);
    expect(find.text('林风'), findsOneWidget);
    await tester.tap(find.text('情景'));
    await _flush(tester);
    expect(find.byTooltip('退出全屏'), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-progress')), findsNothing);
    expect(find.text('“回来了。”'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _flush(tester);
    expect(find.byTooltip('退出全屏'), findsNothing);
    expect(find.byTooltip('收起朗读'), findsOneWidget);
    await tester.longPress(find.text('“回来了。”'));
    await _flush(tester);
    expect(find.text('修改说话人'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '林舟');
    await tester.tap(find.text('确定'));
    await _flush(tester);
    await tester.tap(find.text('应用'));
    await _flush(tester);
    expect(find.text('林舟'), findsOneWidget);
    expect(ttsCalls, isNot(contains('speak')));
    await tester.binding.setSurfaceSize(const Size(320, 568));
    await _flush(tester);
    await tester.tap(find.text('沉浸'));
    await _flush(tester);
    final slider = find.byKey(const ValueKey('tts-progress'));
    await tester.tapAt(tester.getCenter(slider));
    await _flush(tester);
    expect(tts.spokenOffset, greaterThan(tts.spokenText.indexOf('潮水')));
    expect(tts.wantPlay, isFalse);
    await tester.tap(find.byTooltip('继续朗读'));
    await _flush(tester);
    expect(ttsCalls, contains('speak'));
    await tester.tap(find.byTooltip('下一章'));
    await _flush(tester);
    expect(tts.chapter.itemId, 'c2');
    await tester.tap(find.text('原文'));
    await _flush(tester);
    expect(find.text('灯塔亮了。'), findsOneWidget);
    expect(find.text('“回来了。”'), findsNothing);
    await tester.binding.setSurfaceSize(const Size(568, 320));
    await _flush(tester);
    expect(tester.takeException(), isNull);
    await tester.binding.setSurfaceSize(const Size(430, 932));
    await _flush(tester);
    await tester.tap(find.text('引擎'));
    await _flush(tester);
    expect(find.text('切换播放引擎'), findsOneWidget);
    await tester.tap(find.text('定时'));
    await _flush(tester);
    await tester.tap(find.text('听完本章'));
    await _flush(tester);
    expect(tts.sleepAtChapterEnd, isTrue);
    await tester.tap(find.text('目录'));
    await _flush(tester);
    await tester.tap(find.text('第1章'));
    await _flush(tester);
    expect(tts.chapter.itemId, 'c1');
    expect(tts.roles!.speaker(0), '林舟');
    await tester.tap(find.text('角色'));
    await _flush(tester);
    expect(find.text('完整角色页'), findsOneWidget);
    await tester.tap(find.text('完整角色页'));
    await _flush(tester);
    await tester.tap(find.text('本书启用'));
    await _flush(tester);
    await tester.tap(find.text('应用'));
    await _flush(tester);
    expect(find.text('情景'), findsNothing);
    await tts.close();
    await _flush(tester);
    expect(find.byType(TtsPlayerPage), findsNothing);
  });

  testWidgets('点封面回书页：不叠控制页，也不叠第二个书页', (tester) async {
    final app = await _mount(tester);
    await _startTts(app, tester);

    await tester.tap(find.byKey(open));
    await _flush(tester);
    expect(app.openBookCalls, 1);
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.byType(SystemTtsSettingsPage), findsNothing);
  });

  testWidgets('离线朗读退出书页后换章，长按悬浮封面回到当前章节的缓存正文', (tester) async {
    setSingleChapterPrefs({'reader_page_mode': 'scroll'});
    // 前面的朗读用例会在各自的假时钟里创建样式存储。让阅读页的首次
    // 写入使用真实 I/O 所在的队列，避免等待已结束用例的 Future。
    await tester.runAsync(() async {
      ReaderStyleStore.instance.resetForTesting();
    });
    await prepareReaderPortTestConfiguration(tester);
    final app = await _mount(tester, home: const Scaffold(body: Text('书架')));
    final history = MemoryReaderStore();
    final cache = MemoryChapterCache();
    final book = CachedBook(
      id: '12345',
      title: '离线书',
      chapters: [
        Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
        Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
      ],
    );
    await cache.saveBook(book);
    for (final chapter in book.chapters) {
      await cache.write(
        bookId: book.id,
        chapterId: chapter.itemId,
        title: chapter.title,
        text: '${chapter.title}的离线正文。',
        pinned: true,
      );
    }
    final opened = openCachedBook(
      tester.element(find.text('书架')),
      book: book,
      cache: cache,
      readerStore: history,
    );
    await pumpReaderAndSettle(tester);
    expect(find.textContaining('第一章的离线正文'), findsOneWidget);
    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey('reader-page-surface'))),
    );
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byType(ReaderListenButton));
    await _flush(tester);
    expect(ListeningSession.instance.playing, isTrue);
    app.navigator.currentState!.pop();
    await _flush(tester);
    expect(await opened, isTrue);
    expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);

    const cover = ValueKey('audio-floating-open');
    await tester.tap(find.byKey(cover));
    await _flush(tester);
    await tester.tap(find.byTooltip('下一章'));
    await _flush(tester);
    final tts = tester.widget<TtsPlayerPage>(find.byType(TtsPlayerPage)).tts;
    expect(tts.spokenText, contains('第二章的离线正文'));
    await tester.tap(find.byTooltip('收起朗读'));
    await _flush(tester);
    ttsCalls.clear();
    await tester.longPress(find.byKey(cover));
    // 阅读器的样式加载需要真实 I/O，播放动画又会持续调度帧。
    final body = find.textContaining('第二章的离线正文');
    for (var i = 0; i < 30 && body.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.localOnly, isTrue);
    expect(reader.startIndex, 1);
    expect(reader.chapterCache, same(cache));
    expect(reader.readerStore, same(history));
    expect(body, findsOneWidget);
    expect(ListeningSession.instance.playing, isTrue);
    expect(ttsCalls, isNot(contains('speak')));
    expect(ttsCalls, isNot(contains('stop')));
  });

  testWidgets('暂停切到智能朗读：TTS 关掉，同一本书起作品音频', (tester) async {
    AudioPage? captured;
    AudioPlaybackScope.startListeningOverride = (context, request) async {
      captured = request;
      return true;
    };
    addTearDown(() => AudioPlaybackScope.startListeningOverride = null);

    final app = await _mount(tester);
    await _startTts(app, tester);
    await tester.tap(find.byKey(toggle));
    await _flush(tester);

    await tester.tap(find.byKey(more));
    await _flush(tester);
    await tester.tap(find.text('智能朗读'));
    await _flush(tester);

    expect(AudioPreferences.instance.listenEngine.value, ListenEngine.smart);
    // 接续请求交给后台起播：同一本书、同一个起点。
    expect(captured, isNotNull);
    expect(captured!.bookId, 'local:book');
    expect(captured!.chapters.single.itemId, 'c1');
    expect(captured!.startIndex, 0);
    // 旧 TTS 会话已经被关掉，胶囊不再挂系统朗读。
    expect(find.byKey(toggle), findsNothing);
  });

  testWidgets('暂停选回系统朗读：接着念，不用重进', (tester) async {
    final app = await _mount(tester);
    await _startTts(app, tester);
    await tester.tap(find.byKey(toggle));
    await _flush(tester);

    await tester.tap(find.byKey(more));
    await _flush(tester);
    await tester.tap(find.text('系统朗读'));
    await _flush(tester);

    expect(AudioPreferences.instance.listenEngine.value, ListenEngine.system);
    // 恢复朗读：引擎重新开口（speak），而不是只记了个偏好。
    expect(ttsCalls, contains('speak'));
  });

  testWidgets('音频暂停选回智能朗读：接着播，不用重进', (tester) async {
    final player = ControlledNativePlayer();
    final app = await _mount(tester);
    await _startAudio(app, tester, player);
    await tester.tap(find.byKey(toggle));
    await _flush(tester);
    player.calls.clear();

    await tester.tap(find.byKey(more));
    await _flush(tester);
    await tester.tap(find.text('智能朗读'));
    await _flush(tester);

    expect(AudioPreferences.instance.listenEngine.value, ListenEngine.smart);
    expect(player.calls, contains('play'));
  });

  testWidgets(
    'Windows migrates the old engine and can repeatedly resume smart narration',
    (tester) async {
      SharedPreferences.setMockInitialValues({'audio_listen_engine': 'system'});
      await AudioPreferences.instance.load();
      expect(AudioPreferences.instance.listenEngine.value, ListenEngine.smart);
      final player = ControlledNativePlayer();
      final app = await _mount(tester);
      await _startAudio(app, tester, player);
      for (var attempt = 0; attempt < 2; attempt++) {
        await tester.tap(find.byKey(toggle));
        await _flush(tester);
        player.calls.clear();
        await tester.tap(find.byKey(more));
        await _flush(tester);
        expect(find.text('系统朗读'), findsNothing);
        expect(
          find.byKey(const ValueKey('listen-engine-system')),
          findsNothing,
        );
        await tester.tap(find.text('智能朗读'));
        await _flush(tester);
        expect(player.calls, contains('play'));
        expect(
          AudioPreferences.instance.listenEngine.value,
          ListenEngine.smart,
        );
      }
      await expectLater(
        _startTts(app, tester),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.message,
            'message',
            windowsSystemTtsUnavailableMessage,
          ),
        ),
      );
      expect(ttsCalls, isEmpty);
      expect(find.byKey(toggle), findsOneWidget);
      expect(player.playing, isTrue);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets('音频暂停切系统朗读：有阅读页通道就交给阅读页', (tester) async {
    var switches = 0;
    final player = ControlledNativePlayer();
    final app = await _mount(
      tester,
      home: _SwitcherHost(
        bookId: 'audio:book',
        onSwitch: () async => switches++,
      ),
    );
    await _startAudio(app, tester, player);
    await tester.tap(find.byKey(toggle));
    await _flush(tester);

    await tester.tap(find.byKey(more));
    await _flush(tester);
    await tester.tap(find.text('系统朗读'));
    await _flush(tester);

    expect(switches, 1);
    expect(AudioPreferences.instance.listenEngine.value, ListenEngine.system);
  });

  testWidgets('音频暂停切系统朗读、阅读页不在场：只记偏好并提示', (tester) async {
    final player = ControlledNativePlayer();
    final app = await _mount(tester);
    await _startAudio(app, tester, player);
    await tester.tap(find.byKey(toggle));
    await _flush(tester);
    player.calls.clear();

    await tester.tap(find.byKey(more));
    await _flush(tester);
    await tester.tap(find.text('系统朗读'));
    await _flush(tester);

    expect(AudioPreferences.instance.listenEngine.value, ListenEngine.system);
    // 会话原样暂停在那里，没有假装切成功。
    expect(player.calls, isNot(contains('play')));
    expect(find.textContaining('回书页'), findsOneWidget);
  });
}

Future<void> _startTts(_Harness app, WidgetTester tester) async {
  await AudioPlaybackScope.startSystemTts(
    app.navigator.currentContext!,
    SystemTtsBook(
      bookId: 'local:book',
      title: 'Local book',
      chapters: [Chapter(itemId: 'c1', title: 'Chapter', volumeName: '')],
      startIndex: 0,
      localOnly: true,
      initialContent: ChapterContent.fromPlainText('A sentence to speak.'),
    ),
  );
  await _flush(tester);
}

Future<void> _startAudio(
  _Harness app,
  WidgetTester tester,
  ControlledNativePlayer player,
) async {
  await ReaderAudioBridge.startListeningInBackground(
    app.navigator.currentContext!,
    AudioPage(
      bookId: 'audio:book',
      title: 'Audio book',
      chapters: [Chapter(itemId: 'a1', title: 'Chapter', volumeName: '')],
      startIndex: 0,
      historyStore: MemoryReaderStore(),
      sourceLoader: (id, {toneId}) async => AudioSource(
        itemId: id,
        url: 'https://example.invalid/a.mp3',
        toneId: toneId ?? '0',
      ),
      voicesLoader: () async => const [],
      subtitleLoader: (id, toneId) async =>
          SubtitleTrack([SubtitleCue(startMs: 0, text: '第一段。')]),
      playerFactory: () => player,
    ),
  );
  await _flush(tester);
}

Future<_Harness> _mount(WidgetTester tester, {Widget? home}) async {
  final app = _Harness();
  final routes = AudioFloatingRoutes(defaultBottomInset: 0);
  await tester.binding.setSurfaceSize(const Size(430, 932));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    routes.dispose();
    await tester.binding.setSurfaceSize(null);
  });
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: app.navigator,
      navigatorObservers: [routes],
      builder: (_, child) => AudioFloatingRouteScope(
        routes: routes,
        child: AudioPlaybackScope(navigatorKey: app.navigator, child: child!),
      ),
      home:
          home ??
          Scaffold(
            body: ReaderListenCapsuleHost(
              monochrome: false,
              onOpenBook: () => app.openBookCalls++,
            ),
          ),
    ),
  );
  await _flush(tester);
  return app;
}

/// 模拟阅读页：把「换引擎接续」通道挂进胶囊的祖先链。
class _SwitcherHost extends StatelessWidget {
  const _SwitcherHost({required this.bookId, required this.onSwitch});

  final String bookId;
  final Future<void> Function() onSwitch;

  @override
  Widget build(BuildContext context) => ReaderEngineSwitch(
    bookId: bookId,
    onSwitch: onSwitch,
    child: Scaffold(body: ReaderListenCapsuleHost(monochrome: false)),
  );
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump();
}

class _Harness {
  final navigator = GlobalKey<NavigatorState>();
  int openBookCalls = 0;
}
