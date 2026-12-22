// Run this same test in three fresh Flutter processes, using the source
// revisions of the two releases. See README.md for the phase order.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/windows_portable_profile.dart';

void check(bool ok, String condition) {
  if (!ok) throw StateError(condition);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const step = String.fromEnvironment('FQAPP_COMPAT_PHASE');
  const run = String.fromEnvironment('FQAPP_COMPAT_RUN');
  test('portable profile round trip $step', () async {
    check(['seed', 'write', 'verify'].contains(step), 'phase');
    check(RegExp(r'^[a-f0-9]{32}$').hasMatch(run), 'temporary run ID');
    final temp = Directory.systemTemp.resolveSymbolicLinksSync();
    final root = p.join(temp, 'fq-profile-$run');
    final dir = Directory(root);
    if (step == 'seed') {
      check(!dir.existsSync(), 'the first phase requires a new directory');
      dir.createSync();
    }
    check(p.equals(root, dir.resolveSymbolicLinksSync()), 'profile path');
    final slot = step == 'write' ? 'B' : 'A';
    final profile = WindowsPortableProfile.open({
      'FQ_PORTABLE_ROOT': root,
      'FQ_PORTABLE_SLOT': slot,
      'FQ_PORTABLE_READY': p.join(root, 'state', '01234567.ready'),
      'TMP': p.join(root, 'profile', 'temp'),
      'TEMP': p.join(root, 'profile', 'temp'),
    }, p.join(root, 'versions', slot, 'fqapp.exe'));
    profile.register();
    Hive.init(profile.hive);
    addTearDown(Hive.close);
    check(
      p.isWithin(root, (await getApplicationSupportDirectory()).path),
      'profile',
    );
    await ShelfStore.instance.init();
    await LibraryStore.instance.init();
    void note(String message) => printOnFailure(message);
    final shelf = ShelfStore.instance;
    final library = LibraryStore.instance;
    final preferences = await SharedPreferences.getInstance();
    final marks = ReaderBookmarkStore.instance;
    final lines = ReaderUnderlineStore.instance;
    final cache = ChapterCacheStore.instance;
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    const id = '987650001';
    const url = 'https://invalid.example/fixture.png';
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
        'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
        'AAAAAElFTkSuQmCC';
    Future<void> write(String stamp, double progress) async {
      await shelf.add(
        MediaItem(
          id: stamp == 'A' ? id : '987650002',
          title: 'Synthetic $stamp',
          cover: '',
          author: 'Test',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      );
      await library.addHistory({
        'id': id,
        'kind': 'book',
        'title': 'Synthetic',
        'time': DateTime.now().millisecondsSinceEpoch,
      });
      await library.updateProgress(id, 7, progress, chapterId: stamp);
      check(await preferences.setString('ab_probe', stamp), 'settings write');
      await marks.add(
        ReaderBookmark(
          bookId: id,
          chapterId: stamp,
          title: stamp,
          text: 'excerpt-$stamp',
          sourceOffset: 11,
          createdAt: 100,
        ),
      );
      await lines.add(
        ReaderUnderline(
          bookId: id,
          chapterId: stamp,
          blockIndex: 1,
          paraIndex: 2,
          text: 'underline-$stamp',
          createdAt: 101,
        ),
      );
      await cache.write(
        bookId: id,
        chapterId: stamp,
        title: 'Test',
        text: 'offline-$stamp',
        pinned: true,
      );
      check(
        await cache.saveOfflineIllustration(id, stamp, url, base64Decode(png)),
        'offline image write',
      );
      for (final name in [
        'shelf',
        'history',
        'reader_bookmarks_v1',
        'reader_underlines_v1',
        'chapter_cache_v1',
        'chapter_cache_catalog_v1',
      ]) {
        await Hive.box<dynamic>(name).flush();
      }
      await Hive.lazyBox<Uint8List>('chapter_offline_images_v1').flush();
      note('flushed $stamp');
    }

    Future<void> verify(String latest, double progress) async {
      await preferences.reload();
      check(preferences.getString('ab_probe') == latest, 'settings');
      final item = (await library.history()).singleWhere((h) => h['id'] == id);
      check(
        item['progress'] == progress && item['chapterId'] == latest,
        'progress',
      );
      for (final stamp in ['A', if (latest == 'B') 'B']) {
        check(shelf.contains('book', stamp == 'A' ? id : '987650002'), 'shelf');
        check(
          (await marks.loadBook(
            id,
          )).any((m) => m.text == 'excerpt-$stamp' && m.sourceOffset == 11),
          'bookmark',
        );
        check(
          (await lines.loadBook(id)).any((m) => m.text == 'underline-$stamp'),
          'underline',
        );
        check(
          await cache.read(bookId: id, chapterId: stamp) == 'offline-$stamp',
          'chapter',
        );
        final image = await cache.offlineIllustration(id, stamp, url);
        check(image != null && base64Encode(image) == png, 'image bytes');
      }
      note(
        'read $latest progress=$progress shelf bookmarks underlines preferences chapter image OK',
      );
    }

    if (step == 'seed') await write('A', 0.25);
    if (step == 'write') {
      await verify('A', 0.25);
      await write('B', 0.75);
    }
    await verify(step == 'seed' ? 'A' : 'B', step == 'seed' ? 0.25 : 0.75);
  });
}
