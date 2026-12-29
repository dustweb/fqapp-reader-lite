import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/portable_settings_store.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/text_replacement_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart' show MemoryReaderStore;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('theme refresh keeps speech going until rules change', () async {
    const wait = Duration(seconds: 5);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await TextReplacementStore.instance.reload();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const methods = MethodChannel('fqapp/system_tts');
    const events = MethodChannel('fqapp/system_tts_events');
    const player = MethodChannel('fqapp/native_player');
    const haptics = MethodChannel('fqapp/haptics');
    final messenger = binding.defaultBinaryMessenger;
    final spoken = <String>[];
    final queued = Completer<void>();
    final refilled = Completer<void>();
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(player, (_) async => null);
    messenger.setMockMethodCallHandler(haptics, (_) async => true);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'initialize') return 4000;
      if (call.method == 'speak') {
        spoken.add((call.arguments as Map)['id'] as String);
        if (spoken.length == 2) queued.complete();
        if (spoken.length == 3) refilled.complete();
      }
      return null;
    });
    final playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'local:refresh',
        title: 'Book',
        chapters: [Chapter(itemId: '1', title: 'C1', volumeName: '')],
        startIndex: 0,
        localOnly: true,
        historyStore: MemoryReaderStore(),
        initialContent: ChapterContent.fromPlainText('第一句。第二句。第三句。'),
      ),
      beforePlay: () async {},
      onStop: () {},
    );
    try {
      playback.start();
      await queued.future.timeout(wait);
      await prefs.setString(themeModeKey, 'dark');
      await PortableSettingsStore.reloadAllInMemoryStores(prefs).timeout(wait);
      expect(playback.closed, isFalse);
      expect(spoken, hasLength(2));
      await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'type': 'done',
          'id': spoken.first,
        }),
        (_) {},
      );
      await refilled.future.timeout(wait);
      expect(spoken.toSet(), hasLength(3));

      await TextReplacementStore().save(
        enabled: true,
        rules: const [
          TextReplacementRule(id: '1', pattern: '句', replacement: '段'),
        ],
      );
      await PortableSettingsStore.reloadAllInMemoryStores(prefs).timeout(wait);
      expect(playback.closed, isTrue);
    } finally {
      await playback.close().timeout(wait);
      for (final channel in [methods, events, player, haptics]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      await prefs.remove(TextReplacementStore.preferenceKey);
      await prefs.remove(themeModeKey);
      await PortableSettingsStore.reloadAllInMemoryStores(prefs).timeout(wait);
    }
  });
  test(
    'TTS transforms raw initial and next local chapter exactly once',
    () async {
      final book = SystemTtsBook(
        bookId: 'local:tts',
        title: 'Book',
        chapters: [
          Chapter(itemId: '1', title: 'C1', volumeName: ''),
          Chapter(itemId: '2', title: 'C2', volumeName: ''),
        ],
        startIndex: 0,
        localOnly: true,
        initialContent: ChapterContent.fromPlainText('A'),
        textLoader: (_) async => 'A',
        replacementSnapshot: TextReplacementSnapshot(
          enabled: true,
          revision: 1,
          rules: [
            const TextReplacementRule(id: '1', pattern: 'A', replacement: 'AA'),
          ],
        ),
      );
      for (final index in [0, 1]) {
        final result = await book.loadDisplay(index);
        expect(
          result
              .bodyBlocks(book.chapters[index].title)
              .whereType<ChapterParagraph>()
              .map((p) => p.text)
              .join('\n'),
          'AA',
        );
      }
      expect((book.initialContent.blocks.single as ChapterParagraph).text, 'A');
    },
  );
  test(
    'TTS does not strip body that becomes identical to chapter title',
    () async {
      final book = SystemTtsBook(
        bookId: 'local:title',
        title: 'Book',
        chapters: [Chapter(itemId: '1', title: 'Title', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent.fromPlainText('body'),
        replacementSnapshot: TextReplacementSnapshot(
          enabled: true,
          rules: [
            const TextReplacementRule(
              id: '1',
              pattern: 'body',
              replacement: 'Title',
            ),
          ],
        ),
      );
      final result = await book.loadDisplay(0);
      expect(
        result.bodyBlocks('Title').whereType<ChapterParagraph>().single.text,
        'Title',
      );
    },
  );
}
