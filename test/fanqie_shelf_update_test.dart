import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/fanqie_shelf_update_page.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/fanqie_library_capture_service.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';

MediaItem _item(String id, {String source = 'fanqie'}) => MediaItem(
  id: id,
  kind: 'book',
  source: source,
  title: '本地名称 $id',
  author: '',
  cover: '',
  badge: '',
  ep: '',
);

Map<String, dynamic> _book(int id, [String name = '']) => {
  'book_id': '$id',
  'book_type': 0,
  'book_name': name,
};

FanqieLibraryCaptureService _collector(
  Map<String, dynamic> Function(String resource, int offset) data, {
  FanqieBookMetadataLoader? details,
}) => FanqieLibraryCaptureService(
  resourceLoader:
      ({
        required cookie,
        required resource,
        deviceId,
        offset = 0,
        bookType = 0,
        bookIds = const [],
        folderId,
        count,
      }) async => {
        'device_id': '1234567890123456',
        'upstream_status': 200,
        'payload': {'code': 0, 'data': data(resource, offset)},
      },
  metadataLoader:
      details ?? (id) async => throw StateError('Unexpected detail $id'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const account = MethodChannel('fqapp/fanqie_account');
  const backup = MethodChannel('fqapp/library_backup');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final store = ShelfStore.instance;
  late Directory dir;
  late List<String> files;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('fqapp-shelf-diff-');
    Hive.init(dir.path);
    await store.init();
    await ShelfGroupStore.instance.init();
    files = [];
    messenger.setMockMethodCallHandler(
      account,
      (call) async => call.method == 'login' ? 'sessionid=synthetic' : null,
    );
    messenger.setMockMethodCallHandler(backup, (call) async {
      files.add(call.method);
      return null;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(account, null);
    messenger.setMockMethodCallHandler(backup, null);
    await Hive.close();
    await dir.delete(recursive: true);
    expect(files, isEmpty);
  });

  test(
    'quick comparison reads shelf pages and folder-only novels, never history or progress',
    () async {
      final calls = <String>[];
      final service = _collector(
        (resource, offset) {
          calls.add('$resource/$offset');
          return switch (resource) {
            'shelf_list' => {
              'items': [_book(offset + 1)],
              'total': 3,
              'has_more': offset == 0,
            },
            'shelf_info' => {
              'book_shelf_info': [
                _book(1),
                {..._book(4), 'is_delete': 1},
              ],
            },
            'folder_list' => {
              'folders': [
                {'folder_id': '8', 'folder_name': '远程'},
              ],
              'has_more': false,
            },
            'folder_detail' => {
              'items': [
                {'item_id': '3', 'book_name': '文件夹中的书'},
                {'item_id': '9', 'book_type': 1},
              ],
              'has_more': false,
            },
            _ => throw StateError(resource),
          };
        },
        details: (id) async {
          calls.add('details/$id');
          return {
            'code': 0,
            'data': {'book_id': id, 'book_name': '新增小说'},
          };
        },
      );
      final result = await service.additions(
        BackendRequest(),
        (_) {},
        contains: (id) => id == '1',
      );
      expect(calls, [
        'shelf_list/0',
        'shelf_list/1',
        'shelf_info/0',
        'folder_list/0',
        'folder_detail/0',
        'details/2',
      ]);
      expect(result!.total, 3);
      expect(result.missing.map((book) => book.title), ['新增小说', '文件夹中的书']);
      expect(store.records(), isEmpty);
      expect(ShelfGroupStore.instance.groups, isEmpty);
    },
  );

  test('unverified or truncated shelf fails closed', () async {
    for (final data in [
      {
        'book_list': [_book(1)],
        'total': 2,
      },
      {
        'book_list': [_book(1)],
        'has_more': true,
        'next_offset': 0,
      },
      <String, dynamic>{},
    ]) {
      final service = _collector(
        (r, _) => r == 'shelf_list' ? data : {'has_more': false},
      );
      await expectLater(
        service.additions(BackendRequest(), (_) {}, contains: (_) => false),
        throwsFormatException,
      );
    }
    expect(store.records(), isEmpty);
  });

  test(
    'cancellation during metadata discards even a successful late response',
    () async {
      final request = BackendRequest();
      final service = _collector(
        (r, _) => r == 'shelf_list'
            ? {
                'book_list': [_book(1)],
                'total': 1,
              }
            : {'has_more': false},
        details: (id) async {
          request.cancel();
          return {
            'code': 0,
            'data': {'book_id': id, 'book_name': '迟到'},
          };
        },
      );
      await expectLater(
        service.additions(request, (_) {}, contains: (_) => false),
        throwsA(isA<BackendRequestAborted>()),
      );
      expect(store.records(), isEmpty);
    },
  );

  test(
    'large source only enriches missing books, and no change makes no writes',
    () async {
      final rows = [for (var n = 1; n <= 10000; n++) _book(n)];
      final details = <String>[];
      final service = _collector(
        (r, _) => r == 'shelf_list'
            ? {'book_shelf_info_all': rows, 'total': rows.length}
            : {'has_more': false},
        details: (id) async {
          details.add(id);
          return {
            'code': 0,
            'data': {'book_id': id, 'book_name': '作品 $id'},
          };
        },
      );
      final result = await service.additions(
        BackendRequest(),
        (_) {},
        contains: (id) => int.parse(id) <= 9997,
      );
      expect(result!.missing.map((book) => book.id), ['9998', '9999', '10000']);
      expect(details, unorderedEquals(['9998', '9999', '10000']));
      final revision = store.listenable.value;
      final same = await service.additions(
        BackendRequest(),
        (_) {},
        contains: (_) => true,
      );
      expect(same!.missing, isEmpty);
      expect(details, hasLength(3));
      expect(store.listenable.value, revision);
    },
  );

  test(
    'recheck on save preserves local edits, pins, groups, history and other sources',
    () async {
      final old = _item('1');
      final other = _item('2', source: 'shuqi');
      await store.mergeFanqie([
        ShelfRecord(
          item: old,
          addedAt: DateTime(2020),
          note: '笔记',
          pinnedAt: 123,
        ),
      ]);
      await store.add(other);
      final groups = ShelfGroupStore.instance;
      final group = await groups.addGroup('收藏');
      await groups.assignMany([old], group);
      final history = await Hive.openBox<dynamic>('history');
      await history.put('kept', {'position': 73.5});
      final before = Hive.box<dynamic>(ShelfStore.boxName).toMap();
      final selection = [_item('1'), _item('2'), _item('2'), _item('3')];
      await store.add(_item('3'));
      final revision = store.listenable.value;
      expect(await store.addMissingFanqie(selection), 1);
      expect(await store.addMissingFanqie(selection), 0);
      expect(store.listenable.value, revision + 1);
      expect(store.records(), hasLength(4));
      for (final entry in before.entries) {
        expect(
          Hive.box<dynamic>(ShelfStore.boxName).get(entry.key),
          entry.value,
        );
      }
      expect(groups.groupOf(old), group);
      expect(history.get('kept'), {'position': 73.5});
    },
  );

  test('a missing title never causes an unbounded detail sweep', () async {
    final ids = <String>[];
    final service = _collector(
      (r, _) => r == 'shelf_list'
          ? {
              'book_list': [for (var i = 1; i <= 60; i++) _book(i)],
              'total': 60,
            }
          : {'has_more': false},
      details: (id) async {
        ids.add(id);
        return {
          'code': 0,
          'data': {'book_id': id, 'book_name': '小说 $id'},
        };
      },
    );
    final preview = await service.additions(
      BackendRequest(),
      (_) {},
      contains: (_) => false,
    );
    expect(ids.toSet(), hasLength(50));
    expect(preview!.missing, hasLength(60));
    expect(preview.missing.last.id, '60');
    expect(preview.missing.last.title, '未知作品');
    expect(store.records(), isEmpty);
  });

  testWidgets(
    'a cancelled login can retry without reading or adding behind the user',
    (tester) async {
      var logins = 0;
      var reads = 0;
      messenger.setMockMethodCallHandler(
        account,
        (_) async => ++logins == 1 ? null : 'sessionid=synthetic',
      );
      final service = _collector((r, _) {
        reads++;
        return r == 'shelf_list'
            ? {
                'book_list': [_book(1, '未选择的书')],
                'total': 1,
              }
            : {'has_more': false};
      });
      await tester.pumpWidget(
        MaterialApp(home: FanqieShelfUpdatePage(collector: service)),
      );
      await tester.pumpAndSettle();
      expect(reads, 0);
      await tester.tap(find.text('重新读取'));
      await tester.pumpAndSettle();
      expect(find.text('未选择的书'), findsOneWidget);
      await tester.tap(find.text('全选'));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(store.records(), isEmpty);
    },
  );

  testWidgets('only selected books are added after confirmation', (
    tester,
  ) async {
    final service = _collector(
      (r, _) => r == 'shelf_list'
          ? {
              'book_list': [_book(1, '归舟'), _book(2, '春山')],
              'total': 2,
            }
          : {'has_more': false},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => FanqieShelfUpdatePage(collector: service),
              ),
            ),
            child: const Text('更新'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('更新'));
    await tester.pumpAndSettle();
    expect(find.text('本机未收藏 2 本'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.text('全选'));
    await tester.pump();
    await tester.tap(find.text('春山'));
    await tester.pump();
    expect(store.records(), isEmpty);
    await tester.runAsync(() async {
      await tester.tap(find.text('添加所选（1）'));
      await Hive.box<dynamic>(ShelfStore.boxName).flush();
    });
    await tester.pumpAndSettle();
    expect(store.contains('book', '1'), isTrue);
    expect(store.contains('book', '2'), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
