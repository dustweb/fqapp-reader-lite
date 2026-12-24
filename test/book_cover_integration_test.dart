import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/book_cover_preferences.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/shelf/shelf_book_edit_sheet.dart';
import 'package:fqapp/widgets/book_cover_template.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/shuqi_detail_page.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';

Future<void> _expectDecodedCover(WidgetTester tester, File file) async {
  final cover = find.byWidgetPredicate(
    (w) =>
        w is Image &&
        w.image is ResizeImage &&
        (w.image as ResizeImage).imageProvider == FileImage(file),
    description: 'cover from ${file.path}',
  );
  expect(cover, findsOneWidget);
  final decoded = find.descendant(
    of: cover,
    matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
  );

  // pumpAndSettle 不等待真实文件 I/O。等预览首帧解码完成再移除图片，
  // 避免 Windows 清理临时目录时 PNG 仍被占用。
  final watch = Stopwatch()..start();
  while (decoded.evaluate().isEmpty &&
      watch.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(decoded, findsOneWidget, reason: '未能解码封面 ${file.path}');
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  testWidgets('clear single book cover preview', (t) async {
    final store = BookCoverPreferences();
    await store.save(const BookCoverOptions(custom: true));
    final dir = Directory.systemTemp.createTempSync('reviewCover');
    final png = File('${dir.path}/test.png')
      ..writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
        ),
      );
    final record = ShelfRecord(
      item: MediaItem(
        id: '90000',
        title: 'x',
        author: 'abc',
        kind: 'book',
        badge: '',
        ep: '',
        cover: png.path,
      ),
      addedAt: DateTime.now(),
      editedFields: const {'cover'},
    );
    await t.runAsync(() async {
      Hive.init(dir.path);
      await ShelfStore.instance.init();
      await ShelfStore.instance.updateRecord(record);
    });
    try {
      await t.pumpWidget(
        BookCoverScope(
          notifier: store,
          child: const MaterialApp(home: Scaffold(body: SizedBox())),
        ),
      );
      late Future<bool> saving;
      await t.runAsync(() async {
        saving = showShelfBookEditSheet(
          t.element(find.byType(Scaffold)),
          record: record,
        );
      });
      await t.pumpAndSettle();
      await _expectDecodedCover(t, png);
      await t.tap(find.byKey(const Key('book-edit-clear-cover')));
      await t.pumpAndSettle();
      expect(find.byType(BookCoverTemplate), findsOneWidget);
      await t.tap(find.byKey(const Key('book-edit-save')));
      await t.pumpAndSettle();
      await t.runAsync(() async {
        final shelf = ShelfStore.instance;
        expect(await saving, isTrue);
        expect(
          shelf.recordOf(record.item)!.editedFields,
          isNot(contains('cover')),
        );
        const original = 'https://example.test/original.png';
        expect(
          await shelf.backfillMetadata(record.item, cover: original),
          isTrue,
        );
        await Hive.close();
        await shelf.init();
        expect(shelf.recordOf(record.item)!.item.cover, original);
      });
    } finally {
      await t.runAsync(() => Hive.close());
      dir.deleteSync(recursive: true);
    }
  });
  for (final style in [AppThemeStyle.classic, AppThemeStyle.archive]) {
    for (final variant in ['missing', 'cached', 'edited']) {
      testWidgets('shuqi offline $style $variant with same-id Fanqie book', (
        t,
      ) async {
        final dir = Directory.systemTemp.createTempSync('shuqi-cover');
        final png = File('${dir.path}/pixel.png')
          ..writeAsBytesSync(
            base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
            ),
          );
        addTearDown(() async {
          await Hive.close();
          dir.deleteSync(recursive: true);
        });
        const original = 'https://example.test/blocked.png';
        const edited = 'https://example.test/edited.png';
        await t.runAsync(() async {
          Hive.init(dir.path);
          await ShelfStore.instance.init();
          for (final source in ['fanqie', if (variant == 'edited') 'shuqi']) {
            await ShelfStore.instance.updateRecord(
              ShelfRecord(
                item: MediaItem(
                  id: '34078',
                  source: source,
                  kind: 'book',
                  title: 'test',
                  author: '',
                  badge: '',
                  ep: '',
                  cover: source == 'shuqi'
                      ? edited
                      : 'https://example.test/wrong.png',
                ),
                addedAt: DateTime.now(),
                editedFields: const {'cover'},
              ),
            );
          }
        });
        final lookups = <String>[];
        final store = BookCoverPreferences(
          observeWifi: (fn) => () {},
          lookupCached: (url) async {
            lookups.add(url);
            return variant == 'missing' ? null : png.path;
          },
        );
        await store.save(const BookCoverOptions(custom: true, wifiOnly: true));
        final ui = AppThemeStyleStore(missingStyle: style);
        await t.pumpWidget(
          BookCoverScope(
            notifier: store,
            child: MaterialApp(
              theme: AppTheme.createTheme(Brightness.light, style: style),
              home: AppUiScope(
                store: ui,
                child: ShuqiDetailPage(
                  bookId: '34078',
                  bookLoader: (_) async => {
                    'data': {
                      'bookId': '34078',
                      'name': 'test',
                      'coverUrl': original,
                      'chapterTotalNum': 1,
                    },
                  },
                  tocLoader: (_) async => {
                    'data': {
                      'total': 1,
                      'chapters': [
                        {
                          'chapterId': '2180322',
                          'title': 'chapter1',
                          'isVip': false,
                        },
                      ],
                    },
                  },
                ),
              ),
            ),
          ),
        );
        for (var i = 0; i < 12; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(lookups, [variant == 'edited' ? edited : original]);
        expect(find.byType(CachedNetworkImage), findsNothing);
        if (variant == 'missing') {
          expect(find.byType(BookCoverTemplate), findsOneWidget);
        } else {
          await _expectDecodedCover(t, png);
        }
        expect(
          t
              .widgetList<Image>(find.byType(Image))
              .where((w) => w.image is NetworkImage),
          isEmpty,
        );
      });
    }
  }
}
