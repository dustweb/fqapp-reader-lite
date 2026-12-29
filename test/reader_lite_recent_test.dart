import 'dart:io';

import 'package:flutter/foundation.dart' as foundation;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/library_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LibraryStore.instance;
  late Directory directory;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'drama_feature_enabled': true});
    directory = await Directory.systemTemp.createTemp('reader-lite-recent-');
    Hive.init(directory.path);
    await store.init();
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> showMine(
    WidgetTester tester,
    AppThemeStyle style,
    List<String> kinds,
  ) async {
    DramaFeaturePreferences.instance.load(
      await SharedPreferences.getInstance(),
    );
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.runAsync(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final (index, kind) in kinds.indexed) {
        await store.addHistory({
          'id': 'old-$kind',
          'kind': kind,
          'title': 'history-$kind',
          'time': now - index * 60000,
        });
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light, style: style),
        home: const MinePage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder filter(String kind) =>
      find.byKey(ValueKey('mine-recent-$kind-filter'));
  void checkFilters(String label) {
    for (final entry in {'all': label, 'book': '小说', 'audio': '听书'}.entries) {
      expect(
        find.descendant(
          of: filter(entry.key),
          matching: find.text(entry.value),
        ),
        findsOneWidget,
      );
    }
    for (final kind in ['manga', 'video', 'manju']) {
      expect(filter(kind), findsNothing);
      expect(find.text('history-$kind'), findsNothing);
    }
  }

  final android = TargetPlatformVariant.only(foundation.TargetPlatform.android);
  for (final style in AppThemeStyle.values) {
    testWidgets(
      'Android Lite recent filters and full history in ${style.name}',
      (tester) async {
        await showMine(tester, style, [
          'manga',
          'video',
          'manju',
          'book',
          'audio',
        ]);
        checkFilters('最近');
        final recent = find.byKey(const Key('mine-recent'));
        Finder inPreview(String kind) =>
            find.descendant(of: recent, matching: find.text('history-$kind'));
        expect(inPreview('book'), findsOneWidget);
        expect(inPreview('audio'), findsOneWidget);
        await tester.ensureVisible(filter('book'));
        await tester.pumpAndSettle();
        await tester.tap(filter('book'));
        await tester.pumpAndSettle();
        expect(inPreview('book'), findsOneWidget);
        expect(inPreview('audio'), findsNothing);
        await tester.tap(find.byKey(const Key('mine-recent-all')));
        await tester.pumpAndSettle();
        checkFilters('全部');
        expect(find.text('history-book'), findsOneWidget);
        expect(find.text('history-audio'), findsNothing);
        await tester.tap(filter('audio'));
        await tester.pumpAndSettle();
        expect(find.text('history-audio'), findsOneWidget);
        expect(find.text('history-book'), findsNothing);
        await tester.tap(filter('all'));
        await tester.pumpAndSettle();
        checkFilters('全部');
        expect(find.text('history-book'), findsOneWidget);
        expect(find.text('history-audio'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        checkFilters('最近');
        expect(inPreview('book'), findsOneWidget);
        expect(inPreview('audio'), findsNothing);
        expect(store.historySnapshot(), hasLength(5));
        expect(tester.takeException(), isNull);
      },
      variant: android,
    );
  }

  testWidgets('Hidden history alone leaves no empty filter bar or data loss', (
    tester,
  ) async {
    await showMine(tester, AppThemeStyle.classic, ['manga', 'video', 'manju']);
    expect(find.byKey(const Key('mine-recent')), findsNothing);
    expect(store.historySnapshot(), hasLength(3));
  }, variant: android);
}
