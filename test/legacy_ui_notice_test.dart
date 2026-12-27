import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/legacy_ui_notice.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'only legacy archive users with local data get the one-time notice',
    () async {
      Future<bool> show(
        Map<String, Object> values, {
        bool data = true,
        AppThemeStyle style = AppThemeStyle.archive,
      }) async {
        SharedPreferences.setMockInitialValues(values);
        return LegacyUiNotice.shouldShow(
          preferences: SharedPreferences.getInstance,
          hasLocalData: data,
          style: style,
        );
      }

      expect(await show({}), isTrue);
      expect(await show({}, data: false), isFalse);
      expect(await show({}, style: AppThemeStyle.classic), isFalse);
      expect(await show({LegacyUiNotice.seenKey: true}), isFalse);
      expect(await show({AppThemeStyleStore.storageKey: 'classic'}), isFalse);
    },
  );

  test('a fresh install is marked skipped before it adds data', () async {
    SharedPreferences.setMockInitialValues({});
    final first = await LegacyUiNotice.shouldShow(
      preferences: SharedPreferences.getInstance,
      hasLocalData: false,
      style: AppThemeStyle.archive,
    );
    expect(first, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(LegacyUiNotice.seenKey), isTrue);
    final afterAddingData = await LegacyUiNotice.shouldShow(
      preferences: SharedPreferences.getInstance,
      hasLocalData: true,
      style: AppThemeStyle.archive,
    );
    expect(afterAddingData, isFalse);
  });

  test('an unavailable store neither shows nor marks the notice', () async {
    SharedPreferences.setMockInitialValues({});
    final shown = await LegacyUiNotice.shouldShow(
      preferences: SharedPreferences.getInstance,
      style: AppThemeStyle.archive,
    );
    expect(shown, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(LegacyUiNotice.seenKey), isNull);
  });

  test('markSeen persists the one-time flag', () async {
    SharedPreferences.setMockInitialValues({});
    await LegacyUiNotice.markSeen(preferences: SharedPreferences.getInstance);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(LegacyUiNotice.seenKey), isTrue);
  });

  group('notice eligibility from local records', () {
    final library = LibraryStore.instance;
    late Directory root;
    late Box<dynamic> shelf;
    late Box<dynamic> history;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      root = await Directory.systemTemp.createTemp('fqapp-notice-');
      Hive.init(root.path);
      await library.init();
      await ShelfStore.instance.init();
      shelf = Hive.box(ShelfStore.boxName);
      history = library.historyListenable.value;
    });

    tearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });

    Future<bool> show() =>
        LegacyUiNotice.shouldShow(style: AppThemeStyle.archive);

    test(
      'skips invalid entries and checks history without a snapshot',
      () async {
        await shelf.put('broken', {'kind': 'book'});
        await history.put('broken', 'bad data');
        await history.put('valid', {'kind': 'book', 'title': '旧书'});
        final builds = library.historySnapshotBuilds;
        expect(await show(), isTrue);
        expect(library.historySnapshotBuilds, builds);
        expect(library.historySnapshot().single['id'], 'valid');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool(LegacyUiNotice.seenKey), isNull);
      },
    );

    test('a readable legacy shelf entry alone qualifies', () async {
      await shelf.put('broken', 0);
      await shelf.put('legacy', {'title': '旧书'});
      expect(await show(), isTrue);
      expect(ShelfStore.instance.records().single.item.title, '旧书');
      await shelf.delete('legacy');
      expect(await show(), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(LegacyUiNotice.seenKey), isTrue);
    });

    test(
      'a corrupt-only library is skipped like an empty installation',
      () async {
        await shelf.put('broken', {'kind': 'book'});
        await history.put('broken', 'bad data');
        expect(await show(), isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool(LegacyUiNotice.seenKey), isTrue);
      },
    );
  });
}
