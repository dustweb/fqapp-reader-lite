import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/system_tts_settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/audio_playback_choice.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/desktop_listening_volume.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/narration_delivery.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:fqapp/widgets/audio/tts_live_control_sheet.dart';
import 'package:fqapp/widgets/home/home_sheet.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart' show MemoryReaderStore;

const _methods = MethodChannel('fqapp/system_tts');
const _eventMethods = MethodChannel('fqapp/system_tts_events');
const _playerMethods = MethodChannel('fqapp/native_player');
const _codec = StandardMethodCodec();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  var failNextMix = false;

  Future<void> emitTtsEvent(Map<String, Object?> event) async {
    await messenger.handlePlatformMessage(
      _eventMethods.name,
      _codec.encodeSuccessEnvelope(event),
      (_) {},
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
    calls = [];
    failNextMix = false;
    messenger.setMockMethodCallHandler(_eventMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_playerMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call);
      if (call.method == 'narrationMix' && failNextMix) {
        failNextMix = false;
        throw PlatformException(code: 'audio_mix');
      }
      if (call.method == 'setVoice' && call.arguments['voice'] == 'removed') {
        throw PlatformException(code: 'voice_unavailable');
      }
      if (call.method == 'engines') {
        return {
          'defaultEngine': 'com.google.android.tts',
          'engines': [
            {'package': 'com.google.android.tts', 'label': 'Google 语音服务'},
            {'package': 'org.multitts', 'label': 'MultiTTS'},
          ],
        };
      }
      if (call.method == 'voices') {
        return [
          {
            'name': 'en-us-x-sfg-local',
            'locale': 'en-US',
            'label': '英语 (美国) · en-us',
            'network': false,
            'quality': 400,
          },
          {
            'name': 'zh-cn-network-1',
            'locale': 'zh-CN',
            'label': '中文 (在线) · 女声',
            'network': true,
            'quality': 500,
          },
          {
            'name': 'zh-cn-local-1',
            'locale': 'zh-CN',
            'label': '中文 (离线) · 晓晓',
            'network': false,
            'quality': 400,
          },
        ];
      }
      if (call.method == 'deliverySupport') return 2;
      if (call.method == 'initialize') return 300;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_eventMethods, null);
    messenger.setMockMethodCallHandler(_methods, null);
    messenger.setMockMethodCallHandler(_playerMethods, null);
  });

  test('按句纠正对话，AI 只接收有效编号，正文变化后不沿用旧标注', () async {
    const text = '韩立说道：“你来了。请坐！”她点了点头。';
    final script = NarrationRoles('a', 'c', text, 'engine');
    expect(script.lines, hasLength(2));
    expect(script.speaker(0), '韩立');
    script.enabled = true;
    script.voices['韩立'] = 'v1';
    script.manual[1] = '南宫婉';
    final names = ReaderAiFeaturesStore.parseSpeakers(
      '{"speakers":{"0":"韩立","1":"错误","999":"冒名"}}',
      script.contexts.keys.toSet(),
    );
    expect(names, {0: '韩立'});
    script.inferred.addAll(names);
    await script.save();
    final loaded = NarrationRoles('a', 'c', text, 'engine');
    await loaded.load();
    expect(loaded.speaker(1), '南宫婉');
    expect(loaded.segment(text.indexOf('你'), text.length).voice, 'v1');
    final changed = NarrationRoles('a', 'c', '新版$text', 'engine');
    await changed.load();
    expect(changed.manual, isEmpty);
    expect(changed.voices['韩立'], 'v1');
    final next = NarrationRoles('a', 'next', '“你好”', 'engine');
    await next.load();
    expect(next.cast, contains('韩立'));
    expect(next.manual, isEmpty);
    expect(loaded.relatedLines(0), [0]);
  });

  test('跨引擎别名归并保留主名音色，音色标签可用旁白和对话', () async {
    const text = '小玉说：“台词乙”';
    final old = NarrationRoles('shared', 'a', text, 'b')..enabled = true;
    old.voices.addAll({'小玉': 'v1', '阿林': 'v2', '林生': 'v3'});
    await old.save();
    final edit = NarrationRoles('shared', 'b', text, 'a')..enabled = true;
    edit.setIdentity('玉儿', '小玉', '旁白');
    edit.setIdentity('林生', '阿林', '对话');
    await edit.save();
    final restored = NarrationRoles('shared', 'c', text, 'b');
    await restored.load();
    expect(restored.enabled, isTrue);
    expect(restored.voices, {'玉儿': 'v1', '林生': 'v3'});
    expect(restored.cast, isNot(contains('小玉')));
    expect(restored.segment(4, 9).voice, 'v1');
    final copy = NarrationRoles('copy', 'd', text, 'b')
      ..importCast(restored.exportCast(), {'v1', 'v2', 'v3'});
    expect(copy.voices, restored.voices);
    expect(copy.profiles, {'玉儿': '旁白', '林生': '对话'});
  });

  test('别名与角色画像跨章生效，配置迁移不包含正文', () async {
    final roles = NarrationRoles('novel', 'a', '小玉问：“台词甲”', 'e')
      ..enabled = true;
    roles.setIdentity('玉儿', '小玉，阿玉', '青年女声');
    expect(roles.autoAssign({'a': '男声', 'b': '青年女声'}), 1);
    expect(roles.speaker(0), '玉儿');
    await roles.save();
    final next = NarrationRoles('novel', 'b', '阿玉说：“台词乙”', 'e');
    await next.load();
    expect(next.speaker(0), '玉儿');
    expect(next.speakerHints['阿玉'], '玉儿');
    expect(next.speakerHints['小玉'], '玉儿');
    expect(next.segment(4, 9).voice, 'b');
    final exported = roles.exportCast();
    expect(exported, isNot(contains('台词甲')));
    final other = NarrationRoles('another', 'a', '', null)
      ..importCast(exported, {'a'});
    expect(other.voices, isEmpty);
    expect(other.canonical('小玉'), '玉儿');
    expect(() => other.importCast('{"version":1}', {}), throwsFormatException);
    expect(other.canonical('小玉'), '玉儿');
  });

  test('配乐按书保存，AI 返回必须是内置选项，截取不越过当前位置', () async {
    const defaults = NarrationMix();
    final mix = defaults.match('{"score":"night","effect":"surf"}');
    expect(mix.score, Score.night);
    expect(mix.effect, Ambience.surf);
    expect(
      () => mix.match('{"score":"http://untrusted","effect":"rain"}'),
      throwsFormatException,
    );
    expect(NarrationMix.excerpt('🌊${"雨" * 319}后文', 321), '雨' * 319);
    await mix.save('one');
    expect((await NarrationMix.load('one')).levels(.5)['musicVolume'], .11);
    expect((await NarrationMix.load('two')).enabled, isFalse);
  });

  test('角色语气跨章与迁移，自动语气限制在引擎允许范围', () async {
    final role = NarrationRoles('b', 'c', '', null);
    role.deliveries['林舟'] = const RoleDelivery(
      mood: SpeechMood.automatic,
      volume: .65,
    );
    role.balance = true;
    await role.save();
    final restored = NarrationRoles('b', 'd', '', null);
    await restored.load();
    final copy = NarrationRoles('new', 'a', '', null)
      ..importCast(restored.exportCast(), {});
    expect(copy.balance, isTrue);
    expect(
      copy.draft().deliveryFor('林舟')!.parameters('小心！', rate: 3, basePitch: 2),
      {'roleRate': 3.0, 'rolePitch': 2.0, 'roleVolume': .65},
    );
    expect(SpeechMood.automatic.resolve('晚安'), SpeechMood.soft);
    expect(SpeechMood.automatic.resolve('哈哈'), SpeechMood.lively);
    expect(copy.deliveryFor('旁白'), isNull);
  });

  test('多角色串行切换对话与旁白，原文和队列顺序保持不变', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const text = '韩立说道：“你来了。”她点了点头。';
    final script = NarrationRoles('roles', 'c', text, null)..enabled = true;
    script.voices['韩立'] = 'zh-cn-local-1';
    script.deliveries['韩立'] = const RoleDelivery(
      speed: 1.1,
      pitch: .8,
      volume: .75,
      mood: SpeechMood.soft,
    );
    script.balance = true;
    await script.save();
    final playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'roles',
        title: '测试',
        chapters: [Chapter(itemId: 'c', title: '', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText(text),
        historyStore: MemoryReaderStore(),
      ),
      beforePlay: () async {},
      onStop: () {},
    );
    addTearDown(playback.close);
    playback.start();
    Future<void> waitFor(int count) async {
      for (
        var i = 0;
        i < 100 && calls.where((c) => c.method == 'speak').length < count;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(calls.where((c) => c.method == 'speak'), hasLength(count));
    }

    await waitFor(1);
    for (var i = 1; i <= 2; i++) {
      final id = calls.lastWhere((c) => c.method == 'speak').arguments['id'];
      await emitTtsEvent({'type': 'done', 'id': id});
      await waitFor(i + 1);
    }
    expect(
      calls
          .where((c) => c.method == 'speak')
          .map((c) => c.arguments['text'])
          .join(),
      text,
    );
    expect(
      calls
          .where((c) => c.method == 'setVoice')
          .map((c) => c.arguments['voice']),
      ['zh-cn-local-1', null],
    );
    final spoken = calls.where((c) => c.method == 'speak').toList();
    expect(spoken[1].arguments['roleVolume'], .75);
    expect(spoken[1].arguments['rolePitch'], closeTo(.768, .0001));
    expect(spoken[1].arguments['balance'], isTrue);
    expect(spoken.last.arguments['rolePitch'], isNull);
    expect(calls.any((c) => c.method == 'narrationMix'), isFalse);
    await playback.setMix(
      const NarrationMix(score: Score.dawn, effect: Ambience.rain),
    );
    MethodCall lastMix() => calls.lastWhere((c) => c.method == 'narrationMix');
    expect(lastMix().arguments['score'], 'dawn');
    await playback.pause();
    expect(lastMix().arguments['musicVolume'], 0);
    await playback.resume();
    expect(lastMix().arguments['effectVolume'], .16);
    await playback.close();
    expect(lastMix().arguments['effectVolume'], 0);
  });

  test('旁白选声生效，重建引擎恢复双层混音，过期错误不干扰新配置', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const text = '夜色已深。';
    final cast = NarrationRoles('night', 'c', text, null)..enabled = true;
    cast.voices[NarrationRoles.narrator] = 'story';
    await cast.save();
    final playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'night',
        title: '夜色',
        chapters: [Chapter(itemId: 'c', title: '', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText(text),
        historyStore: MemoryReaderStore(),
      ),
      beforePlay: () async {},
      onStop: () {},
    );
    addTearDown(playback.close);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 150 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(playback.error, isNull);
      expect(done(), isTrue);
    }

    playback.start();
    await until(() => calls.any((c) => c.method == 'speak'));
    expect(
      calls.lastWhere((c) => c.method == 'setVoice').arguments['voice'],
      'story',
    );
    const mix = NarrationMix(score: Score.night, effect: Ambience.surf);
    MethodCall lastMix() => calls.lastWhere((c) => c.method == 'narrationMix');
    failNextMix = true;
    await playback.setMix(mix);
    await until(() => playback.mixError != null);
    final failed = lastMix();
    await playback.setMix(mix);
    await until(() => playback.mixError == null);
    expect(lastMix(), isNot(same(failed)));
    final previous = lastMix().arguments['request'];
    final prefs = const SystemTtsPreferences(engine: 'next');
    await prefs.save();
    await playback.applyPreferences(prefs);
    await until(
      () =>
          calls.where((c) => c.method == 'initialize').length == 2 &&
          lastMix().arguments['musicVolume'] == .22,
    );
    expect(lastMix().arguments['effectVolume'], .16);
    expect(lastMix().arguments['request'], isNot(previous));
    await emitTtsEvent({'type': 'mixError', 'request': previous});
    expect(playback.mixError, isNull);
    await emitTtsEvent({
      'type': 'mixError',
      'request': lastMix().arguments['request'],
    });
    await until(() => playback.mixError != null);
    await playback.setMix(mix);
    await until(() => playback.mixError == null);
    expect(playback.wantPlay, isTrue);
  });

  test('本书旁白音色在导出、导入和重开后同时用于旁白、纠正和继承', () async {
    const text = '山风吹过。“旁白。”“继承。”';
    final source = NarrationRoles('src', 'c', text, null);
    source.voices[NarrationRoles.narrator] = 'story';
    final target = NarrationRoles('target', 'c', text, null)
      ..importCast(source.exportCast(), {'story'})
      ..enabled = true;
    target.manual[0] = NarrationRoles.narrator;
    await target.save();
    final reopened = NarrationRoles('target', 'c', text, null);
    await reopened.load();
    expect(reopened.segment(0, text.length).voice, 'story');
    expect(reopened.segment(text.indexOf('“'), text.length).voice, 'story');
    expect(reopened.segment(text.lastIndexOf('“'), text.length).voice, 'story');
    reopened.voices[NarrationRoles.fallback] = 'dialogue';
    expect(reopened.segment(text.indexOf('“'), text.length).voice, 'story');
    expect(
      reopened.segment(text.lastIndexOf('“'), text.length).voice,
      'dialogue',
    );
    reopened.enabled = false;
    expect(reopened.segment(0, text.length).voice, isNull);
  });

  test('相邻角色语音包被移除后使用默认对话，再恢复旁白', () async {
    const text = '“你来了。”“是的。”她点了点头。';
    final script = NarrationRoles('roles', 'c', text, null)..enabled = true;
    script.manual.addAll({0: '韩立', 1: '小马'});
    script.voices['小马'] = 'removed';
    script.voices[NarrationRoles.fallback] = 'dialogue';
    script.voices['韩立'] = 'zh-cn-local-1';
    await script.save();
    final playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'roles',
        title: '测试',
        chapters: [Chapter(itemId: 'c', title: '', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText(text),
        historyStore: MemoryReaderStore(),
      ),
      beforePlay: () async {},
      onStop: () {},
    );
    addTearDown(playback.close);
    playback.start();
    Future<void> waitFor(int count) async {
      for (
        var i = 0;
        i < 100 && calls.where((c) => c.method == 'speak').length < count;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(calls.where((c) => c.method == 'speak'), hasLength(count));
    }

    await waitFor(1);
    for (var i = 1; i <= 2; i++) {
      final id = calls.lastWhere((c) => c.method == 'speak').arguments['id'];
      await emitTtsEvent({'type': 'done', 'id': id});
      await waitFor(i + 1);
    }
    expect(
      calls
          .where((c) => c.method == 'speak')
          .map((c) => c.arguments['text'])
          .join(),
      text,
    );
    expect(
      calls
          .where((c) => c.method == 'setVoice')
          .map((c) => c.arguments['voice']),
      ['zh-cn-local-1', 'removed', 'dialogue', null],
    );
  });

  for (final brightness in Brightness.values) {
    testWidgets('系统朗读面板可分配人物音色并手动纠正台词 $brightness', (tester) async {
      final compact = brightness == Brightness.dark;
      final size = compact ? const Size(320, 568) : const Size(430, 932);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final playback = SystemTtsPlayback(
        SystemTtsBook(
          bookId: 'cast',
          title: '测试',
          chapters: [Chapter(itemId: 'c', title: '', volumeName: '')],
          startIndex: 0,
          initialContent: ChapterContent.fromCacheText(
            '韩立说道：“你来了。”\n韩立问道：“路上还顺利吗？”'
            '${compact ? '\n“还好。”' * 80 : ''}',
          ),
          historyStore: MemoryReaderStore(),
        ),
        beforePlay: () async {},
        onStop: () {},
      );
      playback.start();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(brightness),
          debugShowCheckedModeBanner: false,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showTtsLiveControlSheet(context, playback),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final entry = find.byKey(const ValueKey('tts-live-roles'));
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      final panel = find.byWidgetPredicate(
        (widget) => widget is HomeSheetFrame && widget.title == '多角色朗读',
      );
      expect(panel, findsOneWidget);
      expect(tester.getSize(panel).height, lessThan(size.height * .6));
      expect(
        find.descendant(of: panel, matching: find.byType(SettingsSwitch)),
        findsOneWidget,
      );
      await tester.tap(find.text('本书启用'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('韩立').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('韩立').first);
      await tester.pumpAndSettle();
      if (!compact) {
        final progress = playback.progress;
        await tester.tap(find.byTooltip('试听 中文 (离线) · 晓晓'));
        await tester.pumpAndSettle();
        expect(
          calls.lastWhere((c) => c.method == 'speak').arguments['text'],
          '你好，这是我的声音。',
        );
        expect(playback.progress, progress);
        expect(playback.wantPlay, isFalse);
      }
      await tester.tap(
        find.byKey(const ValueKey('tts-voice-option-zh-cn-local-1')),
      );
      await tester.pumpAndSettle();
      final line = find.text('“你来了。”');
      await tester.ensureVisible(line);
      await tester.pumpAndSettle();
      await tester.tap(line);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '南宫婉');
      if (!compact) await tester.tap(find.text('一起修改本章同角色的 2 句'));
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      if (compact) {
        expect(find.text('“还好。”').evaluate().length, lessThan(80));
        await tester.drag(
          find.descendant(of: panel, matching: find.byType(ListView)),
          const Offset(0, -300),
        );
        await tester.pumpAndSettle();
        expect(find.text('应用').hitTestable(), findsOneWidget);
      }
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(playback.roles!.voices['韩立'], 'zh-cn-local-1');
      expect(playback.roles!.speaker(0), '南宫婉');
      expect(playback.roles!.speaker(1), compact ? '韩立' : '南宫婉');
      await playback.close();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test(
    'SystemTtsPreferences clamps/persists pitch & voice, copyWith keeps volume, and SystemTtsVoice sorts Chinese local first',
    () async {
      const initial = SystemTtsPreferences(
        engine: 'com.google.android.tts',
        rate: 1.4,
        pitch: 1.3,
        voice: 'zh-cn-local-1',
        volume: 0.75,
      );
      await initial.save();

      final loaded = await SystemTtsPreferences.load();
      expect(loaded.engine, 'com.google.android.tts');
      expect(loaded.rate, 1.4);
      expect(loaded.pitch, 1.3);
      expect(loaded.voice, 'zh-cn-local-1');
      expect(loaded.volume, 0.75);

      // copyWith preserves volume when updating pitch/rate.
      final updated = loaded.copyWith(pitch: 1.8);
      expect(updated.volume, 0.75);
      expect(updated.voice, 'zh-cn-local-1');
      expect(updated.pitch, 1.8);

      // Voice sorting puts Chinese local first, then Chinese network, then non-Chinese.
      final voices = await SystemTts.voices();
      expect(voices.map((v) => v.name).toList(), [
        'zh-cn-local-1',
        'zh-cn-network-1',
        'en-us-x-sfg-local',
      ]);
    },
  );

  test(
    'SystemTtsPlayback supports live mid-narration speed, pitch, and voice changes via QUEUE_FLUSH without losing position',
    () async {
      final book = SystemTtsBook(
        bookId: 'book-1',
        title: '测试书',
        chapters: [
          Chapter(itemId: 'ch-1', title: '第一章', volumeName: ''),
          Chapter(itemId: 'ch-2', title: '第二章', volumeName: ''),
        ],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText(
          '第一句朗读测试。第二句紧随其后。第三句压轴登场。',
        ),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);

      playback.start();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final initialSpeaks = calls.where((c) => c.method == 'speak').toList();
      expect(initialSpeaks, isNotEmpty);
      expect(initialSpeaks.first.arguments['queue'], isFalse);

      // Live rate adjustment while narrating -> calls setRate + flushes queue from current sentence!
      calls.clear();
      await playback.setLiveRate(1.8);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.rate, 1.8);
      expect(
        calls.any((c) => c.method == 'setRate' && c.arguments['rate'] == 1.8),
        isTrue,
      );
      final afterRateSpeaks = calls.where((c) => c.method == 'speak').toList();
      expect(afterRateSpeaks, isNotEmpty);
      expect(afterRateSpeaks.first.arguments['queue'], isFalse);
      expect(afterRateSpeaks.first.arguments['text'], '第一章\n');

      // Live pitch & voice changes -> call setPitch / setVoice + flush current sentence!
      calls.clear();
      await playback.setLivePitch(1.4);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.pitch, 1.4);
      expect(
        calls.any((c) => c.method == 'setPitch' && c.arguments['pitch'] == 1.4),
        isTrue,
      );

      calls.clear();
      await playback.setLiveVoice('zh-cn-local-1');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.voice, 'zh-cn-local-1');
      expect(
        calls.any(
          (c) =>
              c.method == 'setVoice' && c.arguments['voice'] == 'zh-cn-local-1',
        ),
        isTrue,
      );
    },
  );

  test(
    'SystemTtsPlayback sleep timer supports end-of-chapter pause isolated from AudioPreferences and timed countdown',
    () async {
      final book = SystemTtsBook(
        bookId: 'book-2',
        title: '定时测试书',
        chapters: [
          Chapter(itemId: 'ch-1', title: '第一章', volumeName: ''),
          Chapter(itemId: 'ch-2', title: '第二章', volumeName: ''),
        ],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText('本章只有一句话。'),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);

      playback.start();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      // Minute timer sets countdown & cancels cleanly.
      playback.setSleepTimer(const SleepTimerChoice.minutes(15));
      expect(playback.hasSleepTimer, isTrue);
      expect(playback.sleepRemaining, isNotNull);
      expect(playback.sleepRemaining!.inMinutes, greaterThanOrEqualTo(14));
      playback.cancelSleepTimer();
      expect(playback.hasSleepTimer, isFalse);

      // End-of-chapter timer pauses after current chapter finishes without advancing to ch-2.
      playback.setSleepTimer(const SleepTimerChoice.endOfChapter());
      expect(playback.sleepAtChapterEnd, isTrue);
      expect(AudioPreferences.instance.sleepAtChapterEnd, isFalse);

      final spokenCalls = calls.where((c) => c.method == 'speak').toList();
      expect(spokenCalls.map((c) => c.arguments['text']), [
        '第一章\n',
        '本章只有一句话。',
      ]);
      for (final call in spokenCalls) {
        final utteranceId = call.arguments['id'] as String;
        await emitTtsEvent({'type': 'start', 'id': utteranceId});
        await emitTtsEvent({'type': 'done', 'id': utteranceId});
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(playback.index, 0);
      expect(playback.wantPlay, isFalse);
      expect(playback.sleepAtChapterEnd, isFalse);
    },
  );

  test(
    'TTS counts whole chapters and stops before opening the third chapter',
    () async {
      final playback = SystemTtsPlayback(
        SystemTtsBook(
          bookId: 'timed-book',
          title: '定时测试',
          chapters: [
            for (var i = 1; i <= 3; i++)
              Chapter(itemId: 'ch-$i', title: '第$i章', volumeName: ''),
          ],
          startIndex: 0,
          initialContent: ChapterContent.fromCacheText('第一段。'),
          textLoader: (chapter) async => '下一段。',
          historyStore: MemoryReaderStore(),
        ),
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);
      playback.start();
      playback.setSleepTimer(const SleepTimerChoice.chapters(2));
      Future<void> finishChapter() async {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        final pieces = calls.where((c) => c.method == 'speak').toList();
        expect(pieces, hasLength(2));
        calls.clear();
        for (final piece in pieces) {
          final id = piece.arguments['id'];
          await emitTtsEvent({'type': 'start', 'id': id});
          await emitTtsEvent({'type': 'done', 'id': id});
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      await finishChapter();
      expect(playback.index, 1);
      expect(playback.wantPlay, isTrue);
      expect(playback.sleepChoice, const SleepTimerChoice.endOfChapter());
      await finishChapter();
      expect(playback.index, 1);
      expect(playback.wantPlay, isFalse);
      expect(playback.hasSleepTimer, isFalse);
      expect(calls.where((c) => c.method == 'speak'), isEmpty);
    },
  );

  test(
    'Android HTTP TTS permanent focus loss permits one-tap resume',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(
        pathChannel,
        (_) async => Directory.systemTemp.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
      final notices = <Map>[];
      messenger.setMockMethodCallHandler(_playerMethods, (call) async {
        if (call.method == 'startListenForeground') {
          notices.add(call.arguments as Map);
        }
        return null;
      });
      final players = <ControlledNativePlayer>[];
      final synth = _TestSynthesizer();
      final playback = SystemTtsPlayback(
        SystemTtsBook(
          bookId: 'http-focus',
          title: '朗读焦点测试',
          chapters: [Chapter(itemId: '1', title: '第一章', volumeName: '')],
          startIndex: 0,
          initialContent: ChapterContent.fromCacheText('第一段。第二段。'),
          historyStore: MemoryReaderStore(),
        ),
        httpRule: const LegadoHttpTtsRule(
          id: '1',
          name: 'mock',
          urlRule: 'https://example.invalid',
        ),
        httpSynthesizer: synth,
        httpPlayerFactory: () {
          final player = ControlledNativePlayer();
          players.add(player);
          return player;
        },
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);
      Future<void> until(bool Function() ready) async {
        final watch = Stopwatch()..start();
        while (!ready() &&
            playback.error == null &&
            watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(playback.error, isNull);
        expect(ready(), isTrue);
      }

      playback.start();
      await until(() => players.isNotEmpty && players.first.isPlaying);
      final first = players.first;
      await playback.setMix(
        const NarrationMix(score: Score.dawn, effect: Ambience.rain),
      );
      Map mix() =>
          calls.lastWhere((c) => c.method == 'narrationMix').arguments as Map;
      expect(mix()['musicVolume'], .22);
      // Suppression changes isPlaying without changing the intent to play.
      first.playingEvents.add(false);
      await until(() => mix()['hold'] == true);
      expect(playback.wantPlay, isTrue);
      expect(mix()['musicVolume'], 0);
      first.playingEvents.add(true);
      await until(() => mix()['effectVolume'] == .16);
      first.emitPosition(const Duration(seconds: 60));
      final progress = playback.progress;
      expect(progress, greaterThan(0));
      // Media3 stops playback before emitting its permanent focus-loss event.
      await first.pause();
      first.onAudioFocusLost!();
      await until(() => !playback.wantPlay && first.disposed);
      await until(
        () => notices.isNotEmpty && notices.last['playWhenReady'] == false,
      );
      expect(notices.last['playing'], isFalse);
      expect(playback.progress, progress);
      await playback.resume();
      await until(() => players.length == 2 && players.last.isPlaying);
      expect(playback.wantPlay, isTrue);
      // A delayed event from the disposed decoder cannot stop its successor.
      first.onAudioFocusLost!();
      expect(playback.wantPlay, isTrue);
      expect(players.last.isPlaying, isTrue);
      final old = players.last;
      final target = playback.spokenText.indexOf('第二段');
      playback.seekToSentence('other', target);
      expect(players, hasLength(2));
      playback.seekToSentence('1', target);
      await until(() => players.length == 3 && players.last.isPlaying);
      expect(old.disposed, isTrue);
      expect(playback.spokenOffset, target);
      await playback.pause();
      final previous = playback.spokenText.indexOf('第一段');
      playback.seekToSentence('1', previous);
      expect(playback.spokenOffset, previous);
      expect(playback.wantPlay, isFalse);
      expect(players, hasLength(3));
      await playback.resume();
      await until(() => players.length == 4 && players.last.isPlaying);
      expect(playback.spokenOffset, previous);
      final nextSentence = Completer<void>();
      synth.delayNext = nextSentence.future;
      players.last.emitCompleted();
      await until(() => players.last.disposed && playback.loading);
      expect(mix()['hold'], true);
      expect(mix()['effectVolume'], 0);
      nextSentence.complete();
      await until(() => players.length == 5 && players.last.isPlaying);
      final events = calls.where((c) => c.method == 'narrationMix').toList();
      expect(events[events.length - 2].arguments['hold'], true);
      expect(mix()['musicVolume'], .22);
      await playback.close();
      expect(players.last.disposed, isTrue);
      expect(mix()['musicVolume'], 0);
      expect(mix()['hold'], false);
    },
  );

  for (final http in [false, true]) {
    test(
      'desktop speech applies listening volume before output and during playback (http=$http)',
      () async {
        debugDefaultTargetPlatformOverride = http
            ? TargetPlatform.windows
            : TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        DesktopListeningVolume.resetForTest();
        addTearDown(DesktopListeningVolume.resetForTest);
        DesktopListeningVolume.select(.34);
        const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
        messenger.setMockMethodCallHandler(
          pathChannel,
          (_) async => Directory.systemTemp.path,
        );
        addTearDown(
          () => messenger.setMockMethodCallHandler(pathChannel, null),
        );
        final players = <ControlledNativePlayer>[];
        final playback = SystemTtsPlayback(
          SystemTtsBook(
            bookId: 'desktop-speech',
            title: '音量测试',
            chapters: [Chapter(itemId: 'ch-1', title: '第一章', volumeName: '')],
            startIndex: 0,
            initialContent: ChapterContent.fromCacheText('第二句。'),
            historyStore: MemoryReaderStore(),
          ),
          httpRule: http
              ? const LegadoHttpTtsRule(
                  id: '1',
                  name: 'mock',
                  urlRule: 'https://example.invalid',
                )
              : null,
          httpSynthesizer: _TestSynthesizer(),
          httpPlayerFactory: () {
            final player = ControlledNativePlayer();
            players.add(player);
            return player;
          },
          beforePlay: () async {},
          onStop: () {},
        );
        addTearDown(playback.close);
        playback.start();
        Future<void> until(bool Function() ready) async {
          final watch = Stopwatch()..start();
          while (!ready() &&
              playback.error == null &&
              watch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          expect(playback.error, isNull);
          expect(ready(), isTrue);
        }

        await until(
          () => http
              ? players.isNotEmpty && players.first.isPlaying
              : calls.any((c) => c.method == 'speak'),
        );
        if (http) {
          expect(
            players.first.calls,
            containsAllInOrder(['volume:0.34', 'play']),
          );
        } else {
          expect(
            calls.map((c) => c.method),
            containsAllInOrder(['initialize', 'setVolume', 'speak']),
          );
          expect(
            calls
                .firstWhere((c) => c.method == 'setVolume')
                .arguments['volume'],
            .34,
          );
        }
        DesktopListeningVolume.select(.21);
        await playback.applyListeningVolume();
        if (http) {
          expect(players.first.calls, contains('volume:0.21'));
          players.first.emitCompleted();
          await until(() => players.length == 2 && players.last.isPlaying);
          expect(
            players.last.calls,
            containsAllInOrder(['volume:0.21', 'play']),
          );
        } else {
          expect(
            calls.lastWhere((c) => c.method == 'setVolume').arguments['volume'],
            .21,
          );
          final oldId = calls
              .lastWhere((c) => c.method == 'speak')
              .arguments['id'];
          final beforeMute = calls.length;
          DesktopListeningVolume.select(.6);
          final dragging = playback.applyListeningVolume();
          DesktopListeningVolume.select(0);
          await playback.applyListeningVolume();
          await dragging;
          final restarted = calls.skip(beforeMute);
          expect(
            restarted.map((c) => c.method),
            containsAllInOrder(['stop', 'setVolume', 'speak']),
          );
          expect(
            restarted
                .firstWhere((c) => c.method == 'setVolume')
                .arguments['volume'],
            0,
          );
          final current = restarted.singleWhere((c) => c.method == 'speak');
          expect(current.arguments['id'], isNot(oldId));
          expect(
            restarted
                .lastWhere((c) => c.method == 'setVolume')
                .arguments['volume'],
            0,
          );
          await emitTtsEvent({'type': 'done', 'id': oldId});
          expect(playback.completed, isFalse);
          expect(restarted.where((c) => c.method == 'speak'), hasLength(1));
          await emitTtsEvent({'type': 'done', 'id': current.arguments['id']});
          await until(
            () => restarted.where((c) => c.method == 'speak').length == 2,
          );
          expect(
            restarted.lastWhere((c) => c.method == 'speak').arguments['text'],
            '第二句。',
          );
          await playback.pause();
          final paused = calls.length;
          DesktopListeningVolume.select(.4);
          await playback.applyListeningVolume();
          expect(
            calls.skip(paused).map((c) => c.method),
            isNot(contains('speak')),
          );
        }
      },
    );
  }

  for (final http in [false, true]) {
    for (final chapterCount in [2, 3]) {
      test(
        'resume after two timed chapters (http=$http, chapters=$chapterCount)',
        () async {
          const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
          final notices = <Map>[];
          final bodyGate = Completer<void>();
          if (http) {
            messenger.setMockMethodCallHandler(_playerMethods, (call) async {
              if (call.method == 'startListenForeground') {
                notices.add(call.arguments as Map);
              }
              return null;
            });
            messenger.setMockMethodCallHandler(
              pathChannel,
              (_) async => Directory.systemTemp.path,
            );
            addTearDown(
              () => messenger.setMockMethodCallHandler(pathChannel, null),
            );
          }
          final players = <ControlledNativePlayer>[];
          final playback = SystemTtsPlayback(
            SystemTtsBook(
              bookId: 'resume-test',
              title: '定时续播',
              chapters: [
                for (var i = 1; i <= chapterCount; i++)
                  Chapter(itemId: 'ch-$i', title: '第$i章', volumeName: ''),
              ],
              startIndex: 0,
              initialContent: ChapterContent.fromCacheText('第一段。'),
              textLoader: (_) async => '下一段。',
              historyStore: MemoryReaderStore(),
            ),
            httpRule: http
                ? const LegadoHttpTtsRule(
                    id: '1',
                    name: 'mock',
                    urlRule: 'https://example.invalid',
                  )
                : null,
            httpSynthesizer: _TestSynthesizer(bodyGate.future),
            httpPlayerFactory: () {
              final player = ControlledNativePlayer();
              players.add(player);
              return player;
            },
            beforePlay: () async {},
            onStop: () {},
          );
          addTearDown(playback.close);
          addTearDown(() {
            if (!bodyGate.isCompleted) bodyGate.complete();
          });
          playback.start();
          playback.setSleepTimer(const SleepTimerChoice.chapters(2));

          // 等到播放器真正起播或引擎收到指令，避免靠固定延时猜测异步队列状态。
          Future<void> waitFor(bool Function() ready) async {
            final watch = Stopwatch()..start();
            while (!ready() &&
                playback.error == null &&
                watch.elapsed < const Duration(seconds: 5)) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            expect(playback.error, isNull);
            expect(ready(), isTrue);
          }

          final spoken = calls.where((c) => c.method == 'speak');
          Future<void> waitForAudio(int i) => waitFor(
            () => http
                ? players.length > i && players[i].isPlaying
                : spoken.length > i,
          );

          // 每章各有标题和一个正文片段。
          for (var i = 0; i < 4; i++) {
            await waitForAudio(i);
            if (http) {
              notices.clear();
              players[i].emitCompleted();
              if (i == 0) {
                // Title finished. Keep the next HTTP request pending.
                await waitFor(() => playback.loading && notices.isNotEmpty);
                expect(notices.last['playing'], isFalse);
                expect(notices.last['playWhenReady'], isTrue);
                expect(notices.last['textProgressPercent'], 50);
                bodyGate.complete();
              }
            } else {
              final id = spoken.elementAt(i).arguments['id'];
              await emitTtsEvent({'type': 'start', 'id': id});
              await emitTtsEvent({'type': 'done', 'id': id});
            }
          }
          await waitFor(() => !playback.wantPlay);
          expect(playback.index, 1);
          expect(playback.completed, isTrue);
          expect(playback.hasSleepTimer, isFalse);
          expect(http ? players.length : spoken.length, 4);
          await playback.resume();
          await waitForAudio(4);
          expect(playback.index, chapterCount - 1);
          expect(playback.completed, isFalse);
          expect(ListeningSession.instance.playing, isTrue);
        },
      );
    }
  }

  testWidgets(
    'SystemTtsSettingsPage renders voice picker, rate & pitch sliders, and preview button',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: const SystemTtsSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('tts-voice-picker')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-rate-slider')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-pitch-slider')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-preview-button')), findsOneWidget);

      // Pick Chinese local voice from sheet.
      await tester.tap(find.byKey(const ValueKey('tts-voice-picker')));
      await tester.pumpAndSettle();
      expect(find.text('中文 (离线) · 晓晓'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('tts-voice-option-zh-cn-local-1')),
      );
      await tester.pumpAndSettle();

      final saved = await SystemTtsPreferences.load();
      expect(saved.voice, 'zh-cn-local-1');

      // Tap preview button -> invokes native preview method.
      await tester.tap(find.byKey(const ValueKey('tts-preview-button')));
      await tester.pumpAndSettle();
      expect(calls.any((c) => c.method == 'preview'), isTrue);
    },
  );

  testWidgets(
    'showTtsLiveControlSheet adjusts rate, pitch, and sleep timer live',
    (tester) async {
      final book = SystemTtsBook(
        bookId: 'book-3',
        title: '面板测试书',
        chapters: [Chapter(itemId: 'ch-1', title: '第一章', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText('测试朗读正文。'),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showTtsLiveControlSheet(context, playback),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('tts-live-control-sheet')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('tts-live-rate-1.5')));
      await tester.pumpAndSettle();
      expect(playback.rate, 1.5);

      await tester.tap(find.byKey(const ValueKey('tts-timer-30')));
      await tester.pump();
      expect(playback.hasSleepTimer, isTrue);
      expect(find.textContaining('剩余播放'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tts-timer-chapter')));
      await tester.pump();
      expect(playback.sleepAtChapterEnd, isTrue);
      expect(find.text('剩余本章'), findsOneWidget);

      for (final chapters in [true, false]) {
        final chip = find.byKey(
          ValueKey(chapters ? 'tts-timer-chapters' : 'tts-timer-minutes'),
        );
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('sleep_custom_value')),
          '8',
        );
        await tester.pump();
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(
          playback.sleepChoice,
          chapters
              ? const SleepTimerChoice.chapters(8)
              : const SleepTimerChoice.minutes(8),
        );
        if (chapters) expect(find.text('剩余 8 章'), findsOneWidget);
      }

      playback.cancelSleepTimer();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await playback.close();
    },
  );
}

class _TestSynthesizer extends LegadoHttpTtsSynthesizer {
  _TestSynthesizer([this.bodyGate]);
  final Future<void>? bodyGate;
  Future<void>? delayNext;

  @override
  Future<LegadoHttpTtsAudio> synthesize({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    if (text == '第一段。') await bodyGate;
    if (delayNext case final delay?) {
      delayNext = null;
      await delay;
    }
    return LegadoHttpTtsAudio(
      bytes: Uint8List.fromList([1, 2, 3]),
      contentType: 'audio/mpeg',
    );
  }
}
