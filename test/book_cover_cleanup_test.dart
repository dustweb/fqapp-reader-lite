import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/book_cover_preferences.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/services/theme_package_files.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/book_cover_settings_page.dart';

void main() {
  for (final uri in [false, true]) {
    testWidgets('referenced preset survives template reset (URI $uri)', (
      t,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync('cover_retain_review');
      final sub = Directory('${root.path}/cover-presets/theme-backgrounds')
        ..createSync(recursive: true);
      final file = File('${sub.path}/theme-0123456789abcdef0123456789abcdef.png')
        ..writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
          ),
        );
      final files = ThemePackageFiles(supportDirectory: () async => sub.parent);
      final unused = File(
        '${sub.path}/theme-fedcba9876543210fedcba9876543210.png',
      )..writeAsBytesSync(file.readAsBytesSync());
      final book = MediaItem(
        id: '99000',
        title: 'test',
        cover: uri ? file.uri.toString() : file.path,
        author: 'a',
        badge: '',
        ep: '',
        kind: 'book',
      );
      final store = BookCoverPreferences.instance;
      await store.save(
        BookCoverOptions(
          custom: true,
          day: CoverDesign(
            spec: ThemeCoverSpec(
              defaultCoverPath: file.path,
              albumPaths: [unused.path],
            ),
          ),
        ),
      );
      await t.runAsync(() async {
        Hive.init(root.path);
        await ShelfStore.instance.init();
        await ShelfStore.instance.updateRecord(
          ShelfRecord(
            item: book,
            addedAt: DateTime.now(),
            editedFields: const {'cover'},
          ),
        );
      });
      try {
        await t.pumpWidget(
          MaterialApp(
            theme: AppTheme.createTheme(
              Brightness.light,
              style: AppThemeStyle.classic,
            ),
            home: Scaffold(
              body: Builder(
                builder: (c) => TextButton(
                  onPressed: () => Navigator.push(
                    c,
                    MaterialPageRoute<void>(
                      builder: (_) => BookCoverSettingsPage(files: files),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        for (final label in ['open', '恢复默认', '应用']) {
          await t.ensureVisible(find.text(label));
          await t.pumpAndSettle();
          await t.tap(find.text(label));
          await t.pumpAndSettle();
        }
        for (var i = 0; i < 40 && unused.existsSync(); i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await t.pump();
        }
        expect(ShelfStore.instance.editedCoverOf(book), book.cover);
        expect(unused.existsSync(), isFalse);
        expect(file.existsSync(), isTrue);
      } finally {
        await t.runAsync(() => Hive.close());
        root.deleteSync(recursive: true);
      }
    });
  }
}
