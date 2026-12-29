import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/legado_source_backup.dart';
import 'package:fqapp/pages/legado_import_link.dart';
import 'package:fqapp/services/backup_snapshot_store.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_backup_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  const site = LegadoBookSource(
    bookSourceUrl: 'https://example.org/path#1',
    bookSourceName: '示例',
    bookSourceGroup: 'A',
    searchUrl: '/s?q={{key}}',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });
  tearDown(store.resetForTest);

  Future<Directory> openLibrary() async {
    final dir = await Directory.systemTemp.createTemp('fqapp-legado-backup-');
    Hive.init(dir.path);
    addTearDown(() async {
      await ShelfGroupStore.instance.whenIdle();
      await Hive.close();
      await dir.delete(recursive: true);
    });
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    return dir;
  }

  test('Android 仅注册支持的书源导入路径，包含常用大小写和尾斜杠', () {
    final manifest = XmlDocument.parse(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
    );
    final activity = manifest
        .findAllElements('activity')
        .singleWhere(
          (node) => node.getAttribute('android:name') == '.MainActivity',
        );
    final routes = <String>{};
    // Android combines the data elements within each filter.
    for (final filter in activity.findElements('intent-filter')) {
      final data = filter.findElements('data');
      Iterable<String> values(String key) =>
          data.map((e) => e.getAttribute('android:$key')).whereType<String>();
      for (final scheme in values('scheme')) {
        if (scheme != 'legado' && scheme != 'yuedu') continue;
        for (final host in values('host')) {
          for (final path in values('path')) {
            routes.add('$scheme://$host$path');
          }
        }
      }
    }
    expect(routes, {
      for (final scheme in ['legado', 'yuedu'])
        for (final end in ['', '/'])
          for (final host in ['bookSource', 'booksource']) ...{
            '$scheme://import/$host$end',
            '$scheme://$host/importOnline$end',
            '$scheme://$host/importonline$end',
          },
    });
    for (final route in routes) {
      expect(
        LegadoImportLinks.targetOf('$route?src=https://example.org/'),
        Uri.parse('https://example.org/'),
      );
    }
  });

  test('仅接受指向网络书源的外部导入地址，保留内嵌查询参数', () {
    for (final prefix in [
      'legado://import/booksource',
      'yuedu://booksource/importonline',
    ]) {
      expect(
        LegadoImportLinks.targetOf(
          '$prefix?src=https%3A%2F%2Fexample.org%2Fsrc%3Fa%3D1%26b%3D2',
        ).toString(),
        'https://example.org/src?a=1&b=2',
      );
      expect(
        LegadoImportLinks.targetOf(
          '$prefix?src=https://example.org/a?x=1&y=2',
        ).toString(),
        'https://example.org/a?x=1&y=2',
      );
      for (final url in [
        'file:///a',
        'http://name@example.org/',
        'javascript:alert(1)',
        '%XX',
      ]) {
        expect(LegadoImportLinks.targetOf('$prefix?src=$url'), isNull);
      }
    }
    expect(
      LegadoImportLinks.targetOf(
        'legado://import/rsssource?src=https://example.org',
      ),
      isNull,
    );
  });

  test('本地书源或映射无法读取时，回滚快照不会先清空现有书架', () async {
    final dir = await openLibrary();
    final snapshots = BackupSnapshotStore(
      supportDirectoryProvider: () async => dir,
    );
    await store.upsertAll([site]);
    final snapshot = await snapshots.capture(reason: '测试回滚预检');
    expect(snapshot.omittedDomains, isNot(contains('legado')));
    final item = LegadoReaderBridge.toShelfMediaItem(
      site,
      LegadoBookItem(
        sourceUrl: site.sourceId,
        sourceName: site.bookSourceName,
        bookUrl: 'https://example.org/books/new',
        name: '快照之后新增的书',
      ),
    );
    await ShelfStore.instance.add(item);
    final prefs = await SharedPreferences.getInstance();
    for (final key in [
      'fq_legado_saved_books_v1',
      'fq_legado_book_sources_v1',
    ]) {
      final original = prefs.getString(key);
      await prefs.setString(key, '{broken');
      store.resetForTest();
      await expectLater(snapshots.rollback(snapshot.id), throwsFormatException);
      expect(ShelfStore.instance.containsItem(item), isTrue);
      expect(prefs.getString(key), '{broken');
      if (original == null) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, original);
      }
    }
    await snapshots.rollback(snapshot.id);
    expect(ShelfStore.instance.containsItem(item), isFalse);
  });

  test('普通备份恢复失败不撤销期间新增的书源，手动回滚仍可还原书源', () async {
    final dir = await openLibrary();
    final snapshots = BackupSnapshotStore(
      supportDirectoryProvider: () async => dir,
    );
    final service = LibraryBackupService(snapshotStore: snapshots);
    final groups = ShelfGroupStore.instance;
    await groups.addGroup('待恢复');
    final backup = await service.capture(includeAi: false);
    expect(backup.legado, isNull);
    await groups.replaceOrganizationForRollback({});
    final before = groups.listenable.value;
    final book = LegadoBookItem(
      sourceUrl: site.sourceId,
      sourceName: site.bookSourceName,
      bookUrl: 'https://example.org/books/new',
      name: '新书',
    );
    final failure = StateError('分组写入失败');
    groups.writeOrganization = (_, _) async {
      groups.writeOrganization = null;
      // A separate source import completes after the automatic snapshot.
      await store.upsertAll([site]);
      await store.setSourceVariable(site.sourceKey, 'local');
      await LegadoReaderBridge.rememberBook(site, book);
      throw failure;
    };
    addTearDown(() => groups.writeOrganization = null);
    await expectLater(service.restore(backup), throwsA(same(failure)));
    final snapshot = service.lastAutoSnapshot!;
    expect(snapshot.omittedDomains, isNot(contains('legado')));
    expect(groups.listenable.value, greaterThan(before));
    store.resetForTest();
    await store.init();
    expect(store.sources.single.sourceId, site.sourceId);
    expect(await store.getSourceVariable(site.sourceKey), 'local');
    expect(
      await LegadoReaderBridge.loadRememberedBook(book.scopedBookId),
      isNotNull,
    );
    await snapshots.rollback(snapshot.id);
    expect(store.sources, isEmpty);
    expect(await store.getSourceVariable(site.sourceKey), isEmpty);
    expect(
      await LegadoReaderBridge.loadRememberedBook(book.scopedBookId),
      isNull,
    );
  });

  test('同步失败回滚可以跳过本地不可读取的书源，仍恢复其他数据', () async {
    final dir = await openLibrary();
    final snapshots = BackupSnapshotStore(
      supportDirectoryProvider: () async => dir,
    );
    final groups = ShelfGroupStore.instance;
    final snapshot = await snapshots.capture(reason: '云端同步合并前自动快照');
    expect(snapshot.omittedDomains, isNot(contains('legado')));
    await groups.addGroup('同步写入');
    final prefs = await SharedPreferences.getInstance();
    const key = 'fq_legado_saved_books_v1';
    await prefs.setString(key, '{broken');
    await snapshots.rollback(snapshot.id, restoreLegado: false);
    expect(groups.groups, isEmpty);
    expect(prefs.getString(key), '{broken');
  });

  test('可移植备份保留旧同址书源和关联书籍，默认不含书源或运行时会话', () async {
    final dir = await openLibrary();
    final other = site.copyWith(
      bookSourceName: '旧分支',
      variantName: '乙',
      importedName: '乙',
      enabled: false,
    );
    await store.upsertAll([site, other]);
    await store.setSourceVariable(other.sourceKey, 'do-not-export-session');
    final book = LegadoBookItem(
      sourceUrl: other.sourceId,
      sourceName: other.bookSourceName,
      bookUrl: 'https://example.org/books/4',
      name: '测试',
      tocUrl: 'https://example.org/4/toc',
    );
    expect(await LegadoReaderBridge.rememberBook(other, book), isTrue);
    await ShelfStore.instance.add(
      LegadoReaderBridge.toShelfMediaItem(other, book),
    );
    final service = LibraryBackupService();
    expect((await service.capture(includeAi: false)).legado, isNull);
    final bytes = (await service.capture(
      includeAi: false,
      includeLegado: true,
    )).encode();
    expect(utf8.decode(bytes), isNot(contains('do-not-export-session')));
    final backup = LibraryBackup.decode(bytes);
    expect(backup.legado!.sources, hasLength(2));
    expect(backup.legado!.books.keys, [book.scopedBookId]);
    await store.restoreBackup([], replace: true);
    await LegadoReaderBridge.restoreSavedBooks({}, replace: true);
    await service.restore(backup, captureSnapshot: false);
    store.resetForTest();
    await store.init();
    expect(store.findByKey(other.sourceKey)!.enabled, isFalse);
    expect(store.findByKey(other.sourceKey)!.bookSourceName, '旧分支');
    expect(
      (await LegadoReaderBridge.loadRememberedBook(book.scopedBookId))!.tocUrl,
      book.tocUrl,
    );
    expect(await store.getSourceVariable(other.sourceKey), isEmpty);
    expect(await backup.legado!.restore(), (added: 0, updated: 2));
    final snapshots = BackupSnapshotStore(
      supportDirectoryProvider: () async => dir,
    );
    final snapshot = await snapshots.capture(reason: '测试书源回滚');
    await store.restoreBackup([], replace: true);
    await LegadoReaderBridge.restoreSavedBooks({}, replace: true);
    await snapshots.rollback(snapshot.id);
    expect(store.findByKey(other.sourceKey)!.bookSourceName, '旧分支');
    expect(
      (await LegadoReaderBridge.loadRememberedBook(book.scopedBookId))!.bookUrl,
      book.bookUrl,
    );
    final broken = backup.legado!.toJson()
      ..['books'] = {'invalid': backup.legado!.books.values.first};
    expect(() => LegadoSourceBackup.fromJson(broken), throwsFormatException);
    expect(
      () => LegadoSourceBackup.fromJson({
        'sources': [site.toJson(), site.toJson()],
        'books': {},
      }),
      throwsFormatException,
    );
  });
}
