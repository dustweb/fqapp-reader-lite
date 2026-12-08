import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legacy_encrypted_hive_migration.dart';
import 'package:fqapp/services/secure_key_provider.dart';

import 'package:fqapp/widgets/reader/reader_downloaded_illustration.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const _url = 'https://images.example.test/a.png?variant=original';
const _renewed = '$_url&x-expires=1&x-signature=rotated';
const _png64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
    'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
    'AAAAAElFTkSuQmCC';
final _book = CachedBook(
  id: 'book',
  title: '测试书',
  chapters: [Chapter(itemId: 'chapter', title: '正文', volumeName: '')],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  late ChapterCacheStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fqapp-offline-illustration-');
    Hive.init(dir.path);

    store = ChapterCacheStore();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  ChapterDownload batch() => ChapterDownload(
    cache: store,
    book: _book,
    loader: (_) async => ChapterContent(
      blocks: const [
        ChapterParagraph('测试正文'),
        ChapterImage(url: _url),
      ],
    ).toCacheText(),
  );

  testWidgets('downloaded illustration renders after reopening while offline', (
    tester,
  ) async {
    final png = base64Decode(_png64);
    var requests = 0;
    final download = batch();
    await tester.runAsync(() async {
      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 1, includeIllustrations: true),
        () => MockClient((request) async {
          expect(request.url.toString(), _url);
          requests++;
          return http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      expect(download.value.incompleteImages, 0);
      expect(requests, 1);
      await Hive.close();
      store = ChapterCacheStore();
      expect(await store.offlineIllustration('book', 'chapter', _renewed), png);
      expect(
        await store.offlineIllustration(
          'book',
          'chapter',
          'https://images.example.test/a.png?variant=other',
        ),
        isNull,
      );
    });

    var offlineAttempts = 0;
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _Disconnected(() => offlineAttempts++);
    addTearDown(() => HttpOverrides.global = previousOverrides);
    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 260,
              child: ReaderDownloadedIllustration(
                image: const ChapterImage(url: _renewed),
                scope: (cache: store, bookId: 'book', chapterId: 'chapter'),
              ),
            ),
          ),
        ),
      ),
    );
    await _expectPainted(tester, find.byType(RawImage));
    await tester.tap(find.byType(ReaderDownloadedIllustration));
    await tester.pumpAndSettle();
    final viewer = find.byKey(const ValueKey('reader-illustration-viewer'));
    expect(viewer, findsOneWidget);
    await _expectPainted(
      tester,
      find.descendant(of: viewer, matching: find.byType(RawImage)),
    );
    expect(offlineAttempts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Hive.close().timeout(const Duration(seconds: 10)),
    );
    download.dispose();
  });

  test('startup migration preserves downloaded image bytes', () async {
    const boxName = 'chapter_offline_images_v1';
    const encryptedName = '${boxName}_enc';
    final png = base64Decode(_png64);
    await store.write(
      bookId: 'book',
      chapterId: 'chapter',
      title: '正文',
      text: '章节',
      pinned: true,
    );
    expect(
      await store.saveOfflineIllustration('book', 'chapter', _url, png),
      isTrue,
    );
    final imageKey = Hive.lazyBox<Uint8List>(boxName).keys.single;
    await Hive.close();
    await Hive.deleteBoxFromDisk(boxName);

    final key = List<int>.generate(32, (i) => i);
    final encrypted = await Hive.openLazyBox<Uint8List>(
      encryptedName,
      encryptionCipher: HiveAesCipher(key),
    );
    await encrypted.put(imageKey, png);
    await encrypted.close();
    final storage = InMemorySecureKeyStorage();
    await storage.write(SecureKeyProvider.hiveBoxKeyName, base64Encode(key));
    await LegacyEncryptedHiveMigration.run(
      keys: SecureKeyProvider(storage: storage),
    );

    store = ChapterCacheStore();
    expect(await store.offlineIllustration('book', 'chapter', _renewed), png);
    expect(await Hive.boxExists(encryptedName), isFalse);
  });

  test(
    'invalid responses retain text and leave the illustration retryable',
    () async {
      final download = batch();
      addTearDown(download.dispose);
      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 1, includeIllustrations: true),
        () =>
            MockClient((_) async => http.Response('<html>expired</html>', 200)),
      );
      expect(download.value.completed, 1);
      expect(download.value.incompleteImages, 1);
      expect(await store.read(bookId: 'book', chapterId: 'chapter'), isNotNull);
      expect(await store.offlineIllustration('book', 'chapter', _url), isNull);
    },
  );

  test('clearing one book removes only its offline illustrations', () async {
    final png = base64Decode(_png64);
    for (final book in ['book', 'other']) {
      await store.write(
        bookId: book,
        chapterId: 'chapter',
        title: '正文',
        text: '章节',
        pinned: true,
      );
      expect(
        await store.saveOfflineIllustration(book, 'chapter', _url, png),
        isTrue,
      );
    }
    await store.clear(bookId: 'book');
    expect(await store.offlineIllustration('book', 'chapter', _url), isNull);
    expect(
      await store.saveOfflineIllustration('book', 'chapter', _url, png),
      isFalse,
    );
    expect(await store.offlineIllustration('other', 'chapter', _url), png);
  });
}

Future<void> _expectPainted(WidgetTester tester, Finder image) async {
  bool ready() =>
      tester.widgetList<RawImage>(image).any((raw) => raw.image != null);
  final watch = Stopwatch()..start();
  while (!ready() && watch.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(
    ready(),
    isTrue,
    reason: 'Expected a decoded frame in the offline reader',
  );
}

class _Disconnected extends HttpOverrides {
  _Disconnected(this.onAttempt);
  final void Function() onAttempt;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    onAttempt();
    throw const SocketException('offline');
  }
}
