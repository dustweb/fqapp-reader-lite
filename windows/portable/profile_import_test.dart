// Run seed, the native importer, verify and source in separate processes.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/windows_hive_data_migration.dart';
import 'package:fqapp/services/windows_portable_profile.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_windows/shared_preferences_windows.dart';

class _OrdinaryPaths extends PathProviderWindows {
  _OrdinaryPaths(this.support);
  final String support;

  @override
  Future<String> getApplicationSupportPath() async => support;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const phase = String.fromEnvironment('FQAPP_IMPORT_PHASE');
  const run = String.fromEnvironment('FQAPP_IMPORT_RUN');
  test('Windows profile import $phase', () async {
    expect(phase, isIn(['seed', 'verify', 'source']));
    expect(run, matches(RegExp(r'^[a-f0-9]{32}$')));
    final root = p.join(
      Directory.systemTemp.resolveSymbolicLinksSync(),
      'fq-import-$run',
    );
    if (phase == 'seed') {
      expect(Directory(root).existsSync(), isFalse);
      Directory(root).createSync();
    }
    expect(Directory(root).resolveSymbolicLinksSync(), root);
    final portable = phase == 'verify';
    if (portable) {
      final app = p.join(root, 'portable');
      final temp = p.join(app, 'profile', 'temp');
      expect(Directory(app).resolveSymbolicLinksSync(), app);
      final profile = WindowsPortableProfile.open({
        'FQ_PORTABLE_ROOT': app,
        'FQ_PORTABLE_SLOT': 'A',
        'FQ_PORTABLE_READY': p.join(app, 'state', '01234567.ready'),
        'TMP': temp,
        'TEMP': temp,
      }, p.join(app, 'versions', 'A', 'fqapp.exe'));
      profile.register();
      Hive.init(profile.hive);
    } else {
      final support = p.join(root, 'ordinary');
      SharedPreferencesStorePlatform.instance = SharedPreferencesWindows()
        ..pathProvider = _OrdinaryPaths(support);
      if (phase == 'seed') {
        await WindowsHiveDataMigration.prepare(
          documentsDirectory: () =>
              Directory(p.join(root, 'documents')).create(),
          supportDirectory: () async => Directory(support),
        );
      }
      final hive = p.join(support, 'hive');
      expect(Directory(hive).resolveSymbolicLinksSync(), hive);
      expect(File(p.join(hive, '.migration-v1.json')).existsSync(), isTrue);
      Hive.init(hive);
    }
    addTearDown(Hive.close);
    final prefs = await SharedPreferences.getInstance();
    final shelf = ShelfStore.instance;
    final library = LibraryStore.instance;
    final marks = ReaderBookmarkStore.instance;
    final lines = ReaderUnderlineStore.instance;
    final cache = ChapterCacheStore.instance;
    await shelf.init();
    await library.init();
    const id = '987650001';
    const chapter = '7';
    const url = 'https://invalid.example/fixture.png';
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
      'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
      'AAAAAElFTkSuQmCC',
    );
    if (phase == 'seed') {
      // A real multi-buffer Hive file for the forced mid-copy termination.
      await Hive.box<dynamic>('watched_episodes').put('fixture', 'a' * 524288);
      await prefs.setDouble('reader_font_size', 21.5);
      await prefs.setString('theme_mode', 'dark');
      await prefs.setBool('fqapp_app_lock_enabled_v1', false);
      await prefs.setString('webdav_password', 'synthetic-only');
      await shelf.add(
        MediaItem(
          id: id,
          title: '测试书',
          cover: '',
          author: 'test',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      );
      await library.addHistory({
        'id': id,
        'kind': 'book',
        'title': '测试书',
        'time': DateTime.now().millisecondsSinceEpoch,
      });
      await library.updateProgress(id, 7, 0.25, chapterId: chapter);
      await marks.add(
        const ReaderBookmark(
          bookId: id,
          chapterId: chapter,
          title: '章',
          text: '书签',
          sourceOffset: 11,
          createdAt: 100,
        ),
      );
      await lines.add(
        const ReaderUnderline(
          bookId: id,
          chapterId: chapter,
          blockIndex: 1,
          paraIndex: 2,
          text: '划线',
          createdAt: 101,
        ),
      );
      await cache.write(
        bookId: id,
        chapterId: chapter,
        title: '章',
        text: '离线正文',
        pinned: true,
      );
      expect(
        await cache.saveOfflineIllustration(id, chapter, url, png),
        isTrue,
      );
    }
    expect(prefs.getDouble('reader_font_size'), 21.5);
    expect(Hive.box<dynamic>('watched_episodes').get('fixture'), 'a' * 524288);
    expect(prefs.getString('theme_mode'), 'dark');
    expect(
      prefs.getString('webdav_password'),
      portable ? null : 'synthetic-only',
    );
    expect(shelf.contains('book', id), isTrue);
    Future<Map<String, dynamic>> history() async =>
        (await library.history()).singleWhere((item) => item['id'] == id);
    final item = await history();
    expect(item['chapterId'], chapter);
    expect(item['progress'], 0.25);
    expect((await marks.loadBook(id)).single.text, '书签');
    expect((await lines.loadBook(id)).single.text, '划线');
    expect(await cache.read(bookId: id, chapterId: chapter), '离线正文');
    expect(await cache.offlineIllustration(id, chapter, url), png);
    if (portable) {
      await library.updateProgress(id, 7, 0.75, chapterId: chapter);
      await Hive.box<dynamic>('history').flush();
      expect((await history())['progress'], 0.75);
    }
  });
}
