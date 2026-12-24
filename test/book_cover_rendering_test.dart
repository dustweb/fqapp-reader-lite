import 'package:flutter/rendering.dart' show RenderParagraph;
import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_cover_preferences.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/book_cover_template.dart';
import 'package:fqapp/widgets/detail/detail_cover_tile.dart';
import 'package:fqapp/widgets/home/home_media_card.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';

const url = 'https://example.test/cover.heic';
MediaItem book({
  String cover = url,
  String kind = 'book',
  String source = 'fanqie',
}) => MediaItem(
  id: '123',
  title: '山海來信與漫長的旅程',
  author: '林间',
  kind: kind,
  source: source,
  cover: cover,
  badge: '',
  ep: '',
);

void main() {
  late BookCoverPreferences store;
  late ValueChanged<bool> wifi;
  late int reads, requests;
  late bool stopped;
  String? cachePath;
  late String expectedUrl;
  late Directory dir;
  late File png;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    reads = requests = 0;
    stopped = false;
    cachePath = null;
    expectedUrl = url;
    dir = Directory.systemTemp.createTempSync('fqapp_test_images');
    png = File('${dir.path}/pixel.png')
      ..writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
        ),
      );
    store = BookCoverPreferences(
      observeWifi: (listener) {
        wifi = listener;
        return () => stopped = true;
      },
      lookupCached: (key) async {
        reads++;
        expect(key, expectedUrl);
        return cachePath;
      },
    );
  });
  tearDown(() {
    store.dispose();
    dir.deleteSync(recursive: true);
  });
  Widget host(Widget child, {bool dark = false}) => BookCoverScope(
    notifier: store,
    child: MaterialApp(
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      home: Scaffold(
        body: Center(child: SizedBox(width: 120, height: 160, child: child)),
      ),
    ),
  );
  Widget face(MediaItem item) => ShelfCoverImage(
    item: item,
    width: 120,
    height: 160,
    useHeifBridge: true,
    heifLoader: (_) async {
      requests++;
      throw StateError('unavailable');
    },
  );
  Future<void> decode(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await t.pump();
  }

  Future<void> waitForDecodedFile(WidgetTester t) async {
    // Image.file completes in real time, independently of the fake test clock.
    final decoded = find.byWidgetPredicate(
      (w) => w is RawImage && w.image != null,
    );
    for (var i = 0; i < 30 && decoded.evaluate().isEmpty; i++) {
      await decode(t);
    }
    expect(decoded, findsOneWidget);
  }

  testWidgets(
    'unknown or mobile network only checks disk once, wifi requests once, decode failure falls back',
    (t) async {
      await store.save(const BookCoverOptions(custom: true, wifiOnly: true));
      await t.pumpWidget(host(face(book())));
      await t.pumpAndSettle();
      expect(reads, 1);
      expect(requests, 0);
      expect(find.byType(BookCoverTemplate), findsOneWidget);
      wifi(false);
      await t.pumpWidget(host(face(book())));
      expect(reads, 1);
      expect(requests, 0);
      wifi(true);
      await t.pump();
      await decode(t);
      expect(requests, 1);
      expect(find.text('林间'), findsOneWidget);
      wifi(false);
      await t.pumpAndSettle();
      expect(requests, 1);
      expect(reads, 2);
      await store.save(
        const BookCoverOptions(custom: true, preferTemplate: true),
      );
      await t.pumpAndSettle();
      expect(stopped, isTrue);
      expect(requests, 1);
    },
  );
  testWidgets(
    'offline cached artwork survives without text overlay or remote refresh',
    (t) async {
      cachePath = png.path;
      await store.save(const BookCoverOptions(custom: true, wifiOnly: true));
      await t.pumpWidget(host(face(book())));
      await t.pumpAndSettle();
      await waitForDecodedFile(t);
      expect(reads, 1);
      expect(requests, 0);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(BookCoverTemplate), findsNothing);
      expect(find.text('林间'), findsNothing);
    },
  );
  testWidgets('missing local images fall back without network', (t) async {
    await store.save(
      const BookCoverOptions(custom: true, preferTemplate: true),
    );
    await t.pumpWidget(host(face(book(cover: '${dir.path}/gone.png'))));
    await decode(t);
    expect(find.text('林间'), findsOneWidget);
    expect(requests, 0);
  });
  testWidgets(
    'manual local edit wins across search and detail only for the same source',
    (t) async {
      final shelf = ShelfStore.instance;
      await t.runAsync(() async {
        Hive.init(dir.path);
        await shelf.init();
        await shelf.updateRecord(
          ShelfRecord(
            item: book(cover: png.path),
            addedAt: DateTime.now(),
            editedFields: const {'cover'},
          ),
        );
      });
      try {
        await store.save(
          const BookCoverOptions(custom: true, preferTemplate: true),
        );
        for (final widget in [
          StoryCover(item: book(), cacheWidth: 120),
          DetailCoverTile(item: book()),
        ]) {
          await t.pumpWidget(host(widget));
          await waitForDecodedFile(t);
          expect(find.byType(Image), findsOneWidget);
          expect(find.byType(BookCoverTemplate), findsNothing);
        }
        await t.pumpWidget(host(DetailCoverTile(item: book(source: 'shuqi'))));
        expect(find.byType(BookCoverTemplate), findsOneWidget);
        await t.runAsync(() => shelf.removeKeys([ShelfStore.keyOf(book())]));
        await t.pumpWidget(host(StoryCover(item: book(), cacheWidth: 120)));
        expect(find.byType(BookCoverTemplate), findsOneWidget);
      } finally {
        await t.runAsync(() => Hive.close());
      }
    },
  );
  testWidgets(
    'missing album entry falls back to the local default before generated artwork',
    (t) async {
      await store.save(
        BookCoverOptions(
          custom: true,
          preferTemplate: true,
          day: CoverDesign(
            spec: ThemeCoverSpec(
              defaultCoverPath: png.path,
              albumPaths: ['${dir.path}/removed.png'],
              rotateAlbum: true,
            ),
          ),
        ),
      );
      await t.pumpWidget(host(face(book())));
      await waitForDecodedFile(t);
      final paths = t.widgetList<Image>(find.byType(Image)).map((image) {
        final provider = image.image;
        if (provider is! ResizeImage) return null;
        final source = provider.imageProvider;
        return source is FileImage ? source.file.path : null;
      });
      expect(paths, contains(png.path));
      expect(find.byIcon(Icons.auto_stories_outlined), findsNothing);
      expect(requests, 0);
    },
  );
  testWidgets('manual remote edit still obeys the offline rule', (t) async {
    expectedUrl = 'https://example.test/manual.heic';
    final shelf = ShelfStore.instance;
    await t.runAsync(() async {
      Hive.init(dir.path);
      await shelf.init();
      await shelf.updateRecord(
        ShelfRecord(
          item: book(cover: expectedUrl),
          addedAt: DateTime.now(),
          editedFields: const {'cover'},
        ),
      );
    });
    try {
      await store.save(
        const BookCoverOptions(
          custom: true,
          wifiOnly: true,
          preferTemplate: true,
        ),
      );
      await t.pumpWidget(
        host(face(book(cover: 'https://example.test/original'))),
      );
      await t.pumpAndSettle();
      expect(reads, 1);
      expect(requests, 0);
      wifi(true);
      await t.pump();
      await decode(t);
      expect(requests, 1);
    } finally {
      await t.runAsync(() => Hive.close());
    }
  });
  testWidgets(
    'day and night shapes, aspect and text apply on book surfaces only',
    (t) async {
      await store.save(
        const BookCoverOptions(
          custom: true,
          preferTemplate: true,
          nightFollowsDay: false,
          day: CoverDesign(spec: ThemeCoverSpec(shape: 'oval', overlay: true)),
          night: CoverDesign(author: false, ratio: CoverRatio.square),
        ),
      );
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      for (final kind in ['book', 'manga', 'audio']) {
        await t.pumpWidget(
          host(StoryCover(item: book(kind: kind), cacheWidth: 120)),
        );
        await t.pumpAndSettle();
        expect(find.text('林间'), findsOneWidget);
        expect(find.byType(ClipOval), findsOneWidget);
        expect(
          find.byKey(const ValueKey('theme-cover-overlay')),
          findsOneWidget,
        );
        expect(find.byType(CachedNetworkImage), findsNothing);
        await t.pumpWidget(
          host(StoryCover(item: book(kind: kind), cacheWidth: 120), dark: true),
        );
        await t.pumpAndSettle();
        expect(find.text('林间'), findsNothing);
        expect(find.text(book().title), findsOneWidget);
        expect(
          t.getSize(find.byType(BookCoverTemplate)),
          const Size.square(120),
        );
        expect(find.byType(ClipOval), findsNothing);
      }
      for (final kind in ['video', 'manju']) {
        await t.pumpWidget(
          host(
            StoryCover(
              item: book(kind: kind, cover: ''),
              cacheWidth: 120,
            ),
          ),
        );
        expect(find.byType(BookCoverTemplate), findsNothing);
        expect(find.byType(ShelfCoverImage), findsNothing);
      }
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('follow theme should preserve edited cover', (t) async {
    final shelf = ShelfStore.instance;
    await t.runAsync(() async {
      Hive.init(dir.path);
      await shelf.init();
      await shelf.updateRecord(
        ShelfRecord(
          item: book(cover: png.path),
          addedAt: DateTime.now(),
          editedFields: const {'cover'},
        ),
      );
    });
    try {
      await store.save(const BookCoverOptions(custom: true));
      await t.pumpWidget(
        host(StoryCover(item: book(cover: ''), cacheWidth: 120)),
      );
      await waitForDecodedFile(t);
      await store.save(const BookCoverOptions());
      await t.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
    } finally {
      await t.runAsync(() => Hive.close());
    }
  });
  testWidgets('local imported original under prefer-template', (t) async {
    await store.save(
      const BookCoverOptions(custom: true, preferTemplate: true),
    );
    await t.pumpWidget(
      host(face(book(cover: png.path).copyWith(id: 'local_123_abc'))),
    );
    expect(find.byType(Image), findsNothing);
    expect(find.byType(BookCoverTemplate), findsOneWidget);
  });
  testWidgets('unavailable manual remote can still show cached original', (
    t,
  ) async {
    final shelf = ShelfStore.instance;
    final keys = <String>[];
    final offline = BookCoverPreferences(
      observeWifi: (_) => () {},
      lookupCached: (k) async {
        keys.add(k);
        return k == url ? png.path : null;
      },
    );
    await t.runAsync(() async {
      Hive.init(dir.path);
      await shelf.init();
      await shelf.updateRecord(
        ShelfRecord(
          item: book(cover: 'https://example.test/unavailable'),
          addedAt: DateTime.now(),
          editedFields: const {'cover'},
        ),
      );
    });
    try {
      await offline.save(const BookCoverOptions(custom: true, wifiOnly: true));
      await t.pumpWidget(
        BookCoverScope(
          notifier: offline,
          child: MaterialApp(
            home: Scaffold(body: Center(child: face(book()))),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(keys, ['https://example.test/unavailable', url]);
      await waitForDecodedFile(t);
      expect(requests, 0);
    } finally {
      await t.runAsync(() => Hive.close());
    }
  });
  for (final height in [120.0, 180.0]) {
    for (final author in ['林间', '']) {
      testWidgets('2x text on 120 x $height author "$author"', (t) async {
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final item = MediaItem(
          id: '1',
          cover: '',
          author: author,
          title: '山海來信與漫長的旅程',
          kind: 'book',
          ep: '',
          badge: '',
        );
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 120,
                  height: height,
                  child: BookCoverTemplate(
                    item: item,
                    design: CoverDesign(
                      ratio: height == 120
                          ? CoverRatio.square
                          : CoverRatio.portrait,
                    ),
                    brightness: Brightness.light,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(t.takeException(), isNull);
        expect(find.text(item.title), findsOneWidget);
        expect(find.text('林间'), author.isEmpty ? findsNothing : findsOneWidget);
        if (author.isNotEmpty) {
          final p = t.renderObject<RenderParagraph>(find.text(author));
          expect(
            p.size.height,
            greaterThanOrEqualTo(p.getMaxIntrinsicHeight(p.size.width)),
          );
          expect(
            t.getTopLeft(find.text(author)).dy,
            greaterThanOrEqualTo(t.getBottomLeft(find.text(item.title)).dy),
          );
        }
      });
    }
  }
}
