import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_history.dart';
import 'package:fqapp/services/book_resume.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_history.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final chapters = [
    Chapter(itemId: 'a', title: '甲', volumeName: ''),
    Chapter(itemId: 'b', title: '乙', volumeName: ''),
  ];
  final store = LibraryStore.instance;
  late Directory directory;
  late ReaderHistory reader;
  late AudioHistory player;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('book-resume-');
    Hive.init(directory.path);
    await store.init();
    reader = ReaderHistory(store);
    player = AudioHistory(store);
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  const book = <String, dynamic>{
    'id': 'book',
    'kind': 'book',
    'chapterId': 'a',
    'episode': 0,
    'positionVersion': 2,
    'textOffset': 300,
    'sourceTextLength': 1200,
    'position': 120.0,
    'maxScroll': 200.0,
    'time': 10,
  };
  const audio = <String, dynamic>{
    'id': 'book',
    'chapterId': 'b',
    'episode': 1,
    'position': 60.0,
    'duration': 100.0,
    'toneId': 'voice',
    'time': 20,
  };
  Future<BookResume> resume() => BookResume.load(store, 'book', chapters);

  test(
    'pending audio wins and survives close without replacing the text record',
    () async {
      await reader.save(book);
      final pending = player.save(audio, listenedSeconds: 3);
      expect((await resume()).reading?['chapterId'], 'b');
      await pending;
      final offline = await BookResume.load(
        store,
        'book',
        chapters,
        available: {'a'},
      );
      expect(offline.reading?['chapterId'], 'a');
      await Hive.close();
      await store.init();
      final restored = await BookResume.load(
        store,
        'book',
        chapters.reversed.toList(),
      );
      expect(restored.reading?['chapterId'], 'b');
      expect(restored.reading?['listeningFraction'], 0.6);
      expect(restored.reading?['position'], isNull);
      expect((await reader.load('book'))?['textOffset'], 300);
      expect((await player.load('book'))?['position'], 60.0);
      expect((await player.load('book'))?['toneId'], 'voice');
    },
  );

  test(
    'intentional rewind wins over a delayed flush of a paused player',
    () async {
      await player.save(audio);
      final pending = reader.save({...book, 'time': 30});
      expect((await resume()).startFraction, 0.25);
      await pending;
      await player.save({...audio, 'rate': 1.5, 'time': 40});
      final result = await resume();
      expect(result.listening?['chapterId'], 'a');
      expect(result.startFraction, 0.25);
      expect((await player.load('book'))?['rate'], 1.5);
      await player.save({...audio, 'position': 5.0, 'time': 50});
      expect((await resume()).reading?['listeningFraction'], 0.05);
    },
  );

  test(
    'chapter timing beats fractions, equal times keep native coordinates',
    () async {
      await reader.save({...book, 'readingStartMs': 32000});
      expect((await resume()).startPosition, const Duration(seconds: 32));
      await player.save({...audio, 'chapterId': 'a', 'time': 10});
      final tie = await resume();
      expect(tie.startPosition, isNull);
      expect(tie.startFraction, isNull);
      expect(tie.listening?['position'], 60.0);
      expect(tie.reading?['textOffset'], 300);
    },
  );

  test(
    'missing chapters, foreign sources and unmeasured seconds stay separate',
    () async {
      await reader.save(book);
      for (final variant in [
        {'chapterId': 'removed'},
        {'source': 'shuqi'},
        {'duration': 0},
        {'chapterId': null},
        {'position': -3.0},
      ]) {
        await player.save({...audio, ...variant});
        expect(
          (await resume()).reading?['textOffset'],
          300,
          reason: '$variant',
        );
      }
    },
  );
}
