import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_3_expressive/material_3_expressive.dart'
    show M3EChip, M3EButton, M3ECheckbox, M3EToolbar;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/fanqie_shelf_update_page.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/classic_shelf_header_preferences.dart';
import 'package:fqapp/services/classic_shelf_layout.dart';
import 'package:fqapp/widgets/shelf/shelf_design.dart' show BookshelfLayout;
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ClassicShelfHeaderPreferences', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    tearDown(() {
      ClassicShelfHeaderPreferences.instance.resetForTest();
      SharedPreferences.resetStatic();
    });

    test('defaults to A and parses only known stored values', () async {
      for (final (stored, expected) in [
        (null, ClassicShelfHeaderStyle.minimal),
        ('minimal', ClassicShelfHeaderStyle.minimal),
        ('channel', ClassicShelfHeaderStyle.channel),
        ('pills', ClassicShelfHeaderStyle.pills),
        ('bogus', ClassicShelfHeaderStyle.minimal),
      ]) {
        final values = <String, Object>{};
        if (stored != null) {
          values[ClassicShelfHeaderPreferences.preferenceKey] = stored;
        }
        setSingleChapterPrefs(values);
        final store = ClassicShelfHeaderPreferences();
        await store.load();
        expect(store.value, expected);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.get(ClassicShelfHeaderPreferences.preferenceKey), stored);
      }
    });

    test('a tap during delayed load wins over stored value', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      setSingleChapterPrefs({
        ClassicShelfHeaderPreferences.preferenceKey: 'channel',
      });
      var gated = false;
      final store = ClassicShelfHeaderPreferences(
        preferences: () async {
          if (!gated) {
            gated = true;
            started.complete();
            await release.future;
          }
          final prefs = await SharedPreferences.getInstance();
          return prefs;
        },
      );

      final loading = store.load();
      await started.future;
      final saving = store.setStyle(ClassicShelfHeaderStyle.pills);
      expect(store.value, ClassicShelfHeaderStyle.pills);
      release.complete();
      await loading;
      await saving;
      expect(store.value, ClassicShelfHeaderStyle.pills);
      expect(
        (await SharedPreferences.getInstance()).getString(
          ClassicShelfHeaderPreferences.preferenceKey,
        ),
        'pills',
      );
    });

    test(
      'writes serialize and a failed write rolls back without poisoning',
      () async {
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesStorePlatform.instance = _FailFirstWrite();
        final store = ClassicShelfHeaderPreferences();

        await expectLater(
          store.setStyle(ClassicShelfHeaderStyle.channel),
          throwsA(isA<StateError>()),
        );
        await store.whenIdle();
        expect(store.value, ClassicShelfHeaderStyle.minimal);

        await store.setStyle(ClassicShelfHeaderStyle.pills);
        expect(store.value, ClassicShelfHeaderStyle.pills);
        expect(
          (await SharedPreferences.getInstance()).getString(
            ClassicShelfHeaderPreferences.preferenceKey,
          ),
          'pills',
        );
      },
    );
  });

  group('classic shelf header styles', () {
    late Directory directory;

    setUp(() async {
      setSingleChapterPrefs({'shelfLayout': 'shelfGrid'});
      ShelfViewStore.instance.resetForTest();
      ClassicShelfLayout.instance.resetForTest();
      ClassicShelfHeaderPreferences.instance.resetForTest();
      directory = await Directory.systemTemp.createTemp('fqapp-shelf-header-');
      Hive.init(directory.path);
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      await ShelfGroupStore.instance.init();
    });

    tearDown(() async {
      await ClassicShelfLayout.instance.whenIdle();
      await ShelfViewStore.instance.whenIdle();
      await ShelfGroupStore.instance.whenIdle();
      await Hive.close();
      await directory.delete(recursive: true);
      ClassicShelfLayout.instance.resetForTest();
      ShelfViewStore.instance.resetForTest();
      ClassicShelfHeaderPreferences.instance.resetForTest();
    });

    for (final style in [
      AppThemeStyle.classic,
      AppThemeStyle.expressive,
      AppThemeStyle.archive,
    ]) {
      testWidgets(
        'Fanqie shortcut follows filter and collapses on resize ($style)',
        (t) async {
          debugDefaultTargetPlatformOverride = style == AppThemeStyle.archive
              ? TargetPlatform.macOS
              : TargetPlatform.windows;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          const account = MethodChannel('fqapp/fanqie_account');
          final messenger = t.binding.defaultBinaryMessenger;
          var logins = 0;
          messenger.setMockMethodCallHandler(account, (call) async {
            if (call.method == 'login') logins++;
            return null;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(account, null));
          await _pumpLibrary(t, size: const Size(960, 800), style: style);
          final sync = find.byKey(const Key('shelf-sync-fanqie'));
          final filter = find.byKey(
            Key(
              style == AppThemeStyle.archive
                  ? 'shelf-filter'
                  : 'classic-shelf-filter-toggle',
            ),
          );
          expect(find.text('同步番茄书架'), findsOneWidget);
          expect(
            t.getTopLeft(sync).dx,
            greaterThanOrEqualTo(t.getTopRight(filter).dx),
          );
          await t.binding.setSurfaceSize(const Size(400, 800));
          await t.pumpAndSettle();
          expect(find.text('同步番茄书架'), findsNothing);
          expect(sync.hitTestable(), findsOneWidget);
          expect(t.getTopRight(sync).dx, lessThanOrEqualTo(400));
          expect(logins, 0);
          await t.tap(sync);
          await t.pumpAndSettle();
          expect(find.byType(FanqieShelfUpdatePage), findsOneWidget);
          expect(logins, 1);
        },
      );
    }

    testWidgets('Fanqie shortcut leaves room for large archive text', (
      t,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await _pumpLibrary(
        t,
        style: AppThemeStyle.archive,
        size: const Size(490, 880),
        textScaler: const TextScaler.linear(1.4),
      );
      expect(
        find.byKey(const Key('shelf-sync-fanqie')).hitTestable(),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'Fanqie shortcut stays reachable in all compact desktop headers',
      (t) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await _pumpLibrary(t, size: const Size(340, 800));
        final sync = find.byKey(const Key('shelf-sync-fanqie'));
        for (final style in ClassicShelfHeaderStyle.values) {
          await ClassicShelfHeaderPreferences.instance.setStyle(style);
          await t.pumpAndSettle();
          expect(sync.hitTestable(), findsOneWidget);
          expect(find.text('同步番茄书架'), findsNothing);
          expect(
            t.getTopRight(sync).dx,
            lessThanOrEqualTo(340),
            reason: style.name,
          );
        }
        await t.tap(find.text('浏览历史'));
        await t.pumpAndSettle();
        expect(sync.hitTestable(), findsNothing);
      },
    );

    for (final platform in [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.linux,
    ]) {
      testWidgets('Fanqie shortcut stays hidden on wide $platform', (t) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await _pumpLibrary(t, size: const Size(960, 800));
        expect(find.byKey(const Key('shelf-sync-fanqie')), findsNothing);
      });
    }

    testWidgets(
      'Expressive shelf slides to reveal actions without removing the book',
      (t) async {
        await t.runAsync(
          () => ClassicShelfLayout.instance.setLayout(BookshelfLayout.list),
        );
        await _pumpLibrary(
          t,
          size: const Size(360, 800),
          style: AppThemeStyle.expressive,
        );
        final row = find.byKey(const ValueKey('shelf-list-book:1'));
        await t.drag(row, const Offset(-210, 0));
        await t.pumpAndSettle();
        expect(find.text('置顶').hitTestable(), findsOneWidget);
        expect(find.text('分类').hitTestable(), findsOneWidget);
        expect(find.text('移出').hitTestable(), findsOneWidget);
        await t.dragFrom(
          t.getTopRight(row) + const Offset(-24, 42),
          const Offset(210, 0),
        );
        await t.pumpAndSettle();
        expect(row, findsOneWidget);
        expect(find.text('移出').hitTestable(), findsNothing);
      },
    );

    testWidgets(
      'Expressive history row reveals actions to the left and pages back to the right',
      (t) async {
        await t.runAsync(() async {
          await ClassicShelfLayout.instance.setLayout(BookshelfLayout.list);
          await LibraryStore.instance.addHistory({
            'id': 'recent',
            'title': '最近阅读',
            'kind': 'book',
          });
        });
        await _pumpLibrary(
          t,
          size: const Size(360, 800),
          style: AppThemeStyle.expressive,
        );
        await t.tap(find.text('浏览历史'));
        await t.pumpAndSettle();
        final row = find.byKey(const ValueKey('shelf-list-book:recent'));
        await t.drag(row, const Offset(-120, 0));
        await t.pumpAndSettle();
        expect(find.text('删除').hitTestable(), findsOneWidget);
        await t.drag(row, const Offset(120, 0));
        await t.pumpAndSettle();
        expect(find.text('删除').hitTestable(), findsNothing);
        expect(row.hitTestable(), findsOneWidget);
        await t.drag(row, const Offset(260, 0));
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('shelf-list-book:1')).hitTestable(),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Expressive shelf opens the quick menu and reuses the import dialog',
      (t) async {
        await _pumpLibrary(
          t,
          size: const Size(360, 800),
          style: AppThemeStyle.expressive,
        );
        final fab = find.byKey(const Key('shelf-quick-menu'));
        expect(t.getBottomRight(fab).dy, lessThanOrEqualTo(736));
        await t.tap(fab);
        await t.pumpAndSettle();
        expect(find.text('分类与分组').hitTestable(), findsOneWidget);
        expect(find.text('书城搜索').hitTestable(), findsOneWidget);
        await t.tap(find.text('导入图书').hitTestable());
        await t.pumpAndSettle();
        expect(find.text('导入本地书籍'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await t.longPress(find.byKey(const ValueKey('shelf-grid-book:1')));
        await t.pumpAndSettle();
        expect(fab, findsNothing);
      },
    );

    testWidgets('reduced motion retains shelf quick actions', (t) async {
      await _pumpLibrary(
        t,
        style: AppThemeStyle.expressive,
        reduce: true,
        size: const Size(320, 800),
        textScaler: const TextScaler.linear(2),
      );
      await t.tap(find.byKey(const Key('shelf-quick-menu')));
      await t.pumpAndSettle();
      expect(find.text('分类与分组').hitTestable(), findsOneWidget);
      expect(find.text('书城搜索').hitTestable(), findsOneWidget);
      await t.tap(find.text('导入图书').hitTestable());
      await t.pumpAndSettle();
      expect(find.text('导入本地书籍'), findsOneWidget);
    });

    testWidgets('Expressive shelf keeps batch selection on the card', (
      t,
    ) async {
      await _pumpLibrary(
        t,
        size: const Size(360, 800),
        style: AppThemeStyle.expressive,
      );
      final first = find.byKey(const ValueKey('shelf-grid-book:1'));
      await t.longPress(first);
      await t.pumpAndSettle();
      expect(find.byType(M3EToolbar), findsOneWidget);
      expect(t.widget<M3ECheckbox>(find.byType(M3ECheckbox)).value, isTrue);
      expect(
        find.byKey(const Key('shelf-move-category-action')),
        findsOneWidget,
      );
      await t.tapAt(t.getCenter(find.byType(M3ECheckbox)));
      await t.pumpAndSettle();
      expect(t.widget<M3ECheckbox>(find.byType(M3ECheckbox)).value, isFalse);
    });
    testWidgets('expressive filters apply and reset on a narrow shelf', (
      t,
    ) async {
      await _pumpLibrary(
        t,
        size: const Size(360, 800),
        style: AppThemeStyle.expressive,
      );
      await t.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
      await t.pumpAndSettle();
      final book = find.byKey(const Key('library-shelf-kind-book'));
      expect(t.widget<M3EChip>(book).selected, isFalse);
      await t.tap(book);
      await t.pumpAndSettle();
      expect(t.widget<M3EChip>(book).selected, isTrue);
      Future<void> settleWrite() async {
        await t.pumpAndSettle();
        await completeReaderIo(t, ShelfViewStore.instance.whenIdle);
        await t.pumpAndSettle();
      }

      try {
        await t.tap(find.text('未读').first);
        await settleWrite();
        final prefs = await t.runAsync(SharedPreferences.getInstance);
        expect(
          prefs!.getString(ShelfViewStore.filterKey),
          ShelfReadingFilter.unread.storageValue,
        );
        expect(ShelfViewStore.instance.state.filter, ShelfReadingFilter.unread);
        final completed = find.byKey(const Key('classic-creation-completed'));
        await t.ensureVisible(completed);
        await t.tap(completed);
        await settleWrite();
        expect(t.widget<M3EChip>(completed).selected, isTrue);
        expect(
          ShelfViewStore.instance.state.creation,
          ShelfCreationFilter.completed,
        );
        final reset = find.byKey(const Key('classic-shelf-filter-reset'));
        expect(t.widget(reset), isA<M3EButton>());
        await t.ensureVisible(reset);
        expect(reset.hitTestable(), findsOneWidget);
        await t.tap(reset);
        await settleWrite();
        expect(
          prefs.getString(ShelfViewStore.filterKey),
          ShelfReadingFilter.all.storageValue,
        );
        expect(ShelfViewStore.instance.state.filter, ShelfReadingFilter.all);
        expect(ShelfViewStore.instance.state.creation, ShelfCreationFilter.all);
        expect(t.widget<M3EChip>(book).selected, isFalse);
        expect(reset, findsNothing);
      } finally {
        // Drain queued writes before the test binding disposes its fake clock.
        await t.pumpWidget(const SizedBox.shrink());
        await completeReaderIo(t, ShelfViewStore.instance.whenIdle);
        await t.runAsync(() async => ShelfViewStore.instance.resetForTest());
      }
    });

    testWidgets('short expressive shelf keeps its last filter reachable', (
      t,
    ) async {
      await _pumpLibrary(
        t,
        size: const Size(320, 568),
        style: AppThemeStyle.expressive,
      );
      await t.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
      await t.pumpAndSettle();
      final source = find.descendant(
        of: find.byKey(const Key('classic-shelf-filter-panel')),
        matching: find.byTooltip('书籍来源'),
      );
      await t.ensureVisible(source);
      await t.pumpAndSettle();
      expect(source.hitTestable(), findsOneWidget);
      await t.tap(source);
      await t.pumpAndSettle();
      final last = find.text('在线收藏');
      expect(last.hitTestable(), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });

    testWidgets('moving search does not duplicate the store action', (t) async {
      await _pumpLibrary(t);
      final search = find.byKey(const Key('library-search-button'));
      final tabs = find.byKey(const Key('library-tabs'));
      expect(t.getCenter(search).dx, greaterThan(t.getCenter(tabs).dx));
      ShellLayoutStore.instance.value = const ShellLayout(searchLeft: true);
      addTearDown(() => ShellLayoutStore.instance.value = const ShellLayout());
      await t.pumpAndSettle();
      expect(search, findsOneWidget);
      expect(t.getCenter(search).dx, lessThan(t.getCenter(tabs).dx));
    });
    testWidgets('A is default and all three layouts share the same controls', (
      tester,
    ) async {
      await _pumpLibrary(tester);
      expect(find.byKey(const Key('shelf-group-chip')), findsOneWidget);
      expect(
        find.byKey(const Key('classic-shelf-filter-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shelf-in-search-toggle')), findsOneWidget);
      expect(find.byKey(const Key('shelf-layout-picker')), findsOneWidget);
      expect(find.byKey(const Key('library-shelf-kind-all')), findsNothing);

      await ClassicShelfHeaderPreferences.instance.setStyle(
        ClassicShelfHeaderStyle.channel,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library-shelf-kind-all')), findsOneWidget);
      expect(
        find.byKey(const Key('classic-shelf-filter-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shelf-group-chip')), findsOneWidget);
      expect(find.byKey(const Key('shelf-layout-picker')), findsOneWidget);

      await ClassicShelfHeaderPreferences.instance.setStyle(
        ClassicShelfHeaderStyle.pills,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library-shelf-kind-all')), findsOneWidget);
      expect(find.byKey(const Key('shelf-group-icon')), findsOneWidget);
      expect(
        find.byKey(const Key('classic-shelf-filter-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shelf-layout-picker')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'style A hides today reading time in row and filter panel, B and C keep it',
      (tester) async {
        await tester.runAsync(
          () => LibraryStore.instance.accumulateReadTime('book-1', 'book', 600),
        );
        await _pumpLibrary(tester);

        // A: no today text inline, even with reading minutes available.
        expect(find.textContaining('今日'), findsNothing);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-filter-panel')),
          findsOneWidget,
        );
        expect(find.textContaining('今日'), findsNothing);

        // Active filters used to move A's today text into the filter card.
        await tester.runAsync(
          () => ShelfViewStore.instance.setFilter(ShelfReadingFilter.unread),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-active-filters')),
          findsOneWidget,
        );
        expect(find.textContaining('今日'), findsNothing);
        await tester.runAsync(
          () => ShelfViewStore.instance.setFilter(ShelfReadingFilter.all),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();

        // B keeps its short inline label and the filter-card text.
        await ClassicShelfHeaderPreferences.instance.setStyle(
          ClassicShelfHeaderStyle.channel,
        );
        await tester.pumpAndSettle();
        expect(find.text('今日 10 分'), findsOneWidget);
        expect(find.text('今日已读10分钟'), findsNothing);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(find.text('今日已读10分钟'), findsOneWidget);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();

        // C keeps the filter-card text and still has no inline label.
        await ClassicShelfHeaderPreferences.instance.setStyle(
          ClassicShelfHeaderStyle.pills,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('今日'), findsNothing);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(find.text('今日已读10分钟'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'filter panel selects kind and clears it without duplicate rows',
      (tester) async {
        await _pumpLibrary(tester);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-filter-panel')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('library-shelf-kind-book')));
        await tester.pumpAndSettle();
        expect(ShelfViewStore.instance.state.filter, ShelfReadingFilter.all);
        expect(
          find.byKey(const Key('classic-shelf-active-filters')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('classic-shelf-filter-reset')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-active-filters')),
          findsNothing,
        );
      },
    );

    testWidgets('精简筛选保留书架空间，两个菜单选择后与作品和阅读状态一起重置', (tester) async {
      // The tap helper drains writes on the widget clock before it expires.
      addTearDown(ShelfViewStore.instance.resetForTest);
      await _pumpLibrary(tester, size: const Size(390, 760));
      final panel = find.byKey(const Key('classic-shelf-filter-panel'));
      final toggle = find.byKey(const Key('classic-shelf-filter-toggle'));
      final view = ShelfViewStore.instance;
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
        // The preference queue starts in setUp outside the fake clock.
        await completeReaderIo(tester, view.whenIdle);
      }

      await tap(toggle);
      expect(tester.getSize(panel).height, lessThan(220));
      final all = find.descendant(of: panel, matching: find.text('全部'));
      expect(all, findsNWidgets(3));
      expect(
        tester.getCenter(all.at(1)).dx,
        closeTo(tester.getCenter(all.first).dx, .5),
      );
      expect(
        tester.getCenter(all.last).dx,
        closeTo(tester.getCenter(all.first).dx, .5),
      );
      expect(find.text('最近加入'), findsNothing);
      await tap(find.byTooltip('排序方式'));
      await tap(find.text('最近加入'));
      expect(view.state.sort, ShelfSort.recentAdded);
      await tap(find.byTooltip('书籍来源'));
      await tap(find.text('在线收藏'));
      expect(view.state.source, ShelfSourceFilter.online);
      await tap(find.byKey(const Key('classic-reading-unread')));
      await tap(find.byKey(const Key('classic-creation-completed')));
      expect(view.state.creation, ShelfCreationFilter.completed);
      expect(view.state.filter, ShelfReadingFilter.unread);
      expect(find.text('筛选 · 4'), findsOneWidget);
      expect(
        find.byKey(const Key('classic-shelf-clear-filters')),
        findsNothing,
      );
      expect(find.byKey(const Key('shelf-clear-filters')), findsNothing);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(find.text('未读 · 已完结 · 在线收藏 · 最近加入'), findsOneWidget);
      expect(find.text('清除筛选'), findsOneWidget);
      expect(view.state.creation, ShelfCreationFilter.completed);
      await tap(find.byKey(const Key('classic-shelf-filter-summary')));
      expect(panel, findsOneWidget);
      await tap(find.byKey(const Key('classic-shelf-filter-reset')));
      expect(view.state.creation, ShelfCreationFilter.all);
      expect(view.state.filter, ShelfReadingFilter.all);
      expect(view.state.source, ShelfSourceFilter.all);
      expect(view.state.sort, ShelfSort.recentRead);
      expect(find.text('测试书籍'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('长按进入编辑时收起筛选，返回后保留条件和摘要', (tester) async {
      addTearDown(ShelfViewStore.instance.resetForTest);
      await _pumpLibrary(tester);
      final panel = find.byKey(const Key('classic-shelf-filter-panel'));
      await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('classic-reading-unread')));
      await tester.pumpAndSettle();
      await completeReaderIo(tester, ShelfViewStore.instance.whenIdle);
      expect(panel, findsOneWidget);
      await tester.longPress(find.byKey(const Key('shelf-grid-book:1')));
      await tester.pumpAndSettle();
      expect(find.text('已选择 1 本'), findsOneWidget);
      expect(panel, findsNothing);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shelf-edit-done')), findsNothing);
      expect(panel, findsNothing);
      expect(find.text('未读'), findsOneWidget);
      expect(ShelfViewStore.instance.state.filter, ShelfReadingFilter.unread);
      expect(tester.takeException(), isNull);
    });

    testWidgets('筛选与搜索切换保留查询，离开书架不会把面板带到其他频道', (tester) async {
      addTearDown(ShelfViewStore.instance.resetForTest);
      await _pumpLibrary(tester, size: const Size(360, 700));
      final panel = find.byKey(const Key('classic-shelf-filter-panel'));
      final toggle = find.byKey(const Key('classic-shelf-filter-toggle'));
      final input = find.byKey(const Key('shelf-search-input'));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shelf-in-search-toggle')));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      await tester.enterText(input, '测试');
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, '测试');
      expect(tester.widget<TextField>(input).focusNode!.hasFocus, isFalse);
      await tester.tap(input);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      await tester.tap(find.byKey(const Key('classic-creation-completed')));
      await tester.pumpAndSettle();
      await completeReaderIo(tester, ShelfViewStore.instance.whenIdle);
      expect(find.text('没有符合筛选的书籍'), findsOneWidget);
      await tester.tap(find.text('浏览历史'));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      await tester.tap(find.text('书架'));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(find.text('已完结 · 「测试」'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'settings switches style immediately and persists across remount',
      (tester) async {
        tester.view.physicalSize = const Size(400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final store = AppThemeStyleStore()..value = AppThemeStyle.classic;
        addTearDown(store.dispose);
        await tester.pumpWidget(
          AppUiHost(store: store, home: const SettingsPage()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
        await tester.pumpAndSettle();
        final row = find.byKey(const ValueKey('settings-shelf-header-style'));
        expect(row, findsOneWidget);
        expect(find.text('两行极简'), findsOneWidget);

        await tester.tap(row);
        await tester.pumpAndSettle();
        await tester.tap(find.text('方案 B · 轻频道三行'));
        await tester.pumpAndSettle();
        expect(
          ClassicShelfHeaderPreferences.instance.value,
          ClassicShelfHeaderStyle.channel,
        );
        expect(
          (await SharedPreferences.getInstance()).getString(
            ClassicShelfHeaderPreferences.preferenceKey,
          ),
          'channel',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        ClassicShelfHeaderPreferences.instance.resetForTest();
        await tester.pumpWidget(
          AppUiHost(
            store: store,
            home: const SettingsPage(),
            themeAnimationDuration: Duration.zero,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-entry-外观与显示')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
        await tester.pumpAndSettle();
        expect(find.text('轻频道三行'), findsOneWidget);
      },
    );

    testWidgets('archive settings hides the classic-only selector', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = AppThemeStyleStore()..value = AppThemeStyle.archive;
      addTearDown(store.dispose);
      await tester.pumpWidget(
        AppUiHost(store: store, home: const SettingsPage()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-shelf-header-style')),
        findsNothing,
      );
    });

    testWidgets(
      'settings reports a failed write and keeps later switches usable',
      (tester) async {
        SharedPreferencesStorePlatform.instance = _FailFirstWrite();
        tester.view.physicalSize = const Size(400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final store = AppThemeStyleStore()..value = AppThemeStyle.classic;
        addTearDown(store.dispose);
        await tester.pumpWidget(
          AppUiHost(store: store, home: const SettingsPage()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-shelf-header-style')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('方案 B · 轻频道三行'));
        await tester.pumpAndSettle();
        expect(find.text('未能保存书架顶部样式，已恢复原设置'), findsOneWidget);
        expect(
          ClassicShelfHeaderPreferences.instance.value,
          ClassicShelfHeaderStyle.minimal,
        );

        await tester.tap(
          find.byKey(const ValueKey('settings-shelf-header-style')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('方案 C · 胶囊直达'));
        await tester.pumpAndSettle();
        expect(
          ClassicShelfHeaderPreferences.instance.value,
          ClassicShelfHeaderStyle.pills,
        );
      },
    );

    testWidgets('360dp four tabs stay untruncated in all styles', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _pumpLibrary(tester, size: const Size(360, 800));
      for (final style in ClassicShelfHeaderStyle.values) {
        await ClassicShelfHeaderPreferences.instance.setStyle(style);
        await tester.pumpAndSettle();
        final tabs = tester.getRect(find.byKey(const Key('library-tabs')));
        final actions = tester.getRect(
          find.byKey(const Key('library-more-button')),
        );
        expect(tabs.right, lessThanOrEqualTo(actions.left + 0.5));
        for (final label in ['书架', '浏览历史', '收藏', '已缓存']) {
          expect(find.text(label), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    });
  });
}

Future<void> _pumpLibrary(
  WidgetTester tester, {
  Size size = const Size(400, 900),
  AppThemeStyle style = AppThemeStyle.classic,
  TextScaler? textScaler,
  bool reduce = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.runAsync(
    () => ShelfStore.instance.add(
      MediaItem(
        id: '1',
        title: '测试书籍',
        cover: '',
        author: '作者',
        badge: '',
        ep: '',
        kind: 'book',
      ),
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.createTheme(Brightness.light, style: style),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: size,
          textScaler: textScaler,
          disableAnimations: reduce || style != AppThemeStyle.expressive,
        ),
        child: child!,
      ),
      home: LibraryPage(cacheStore: MemoryChapterCache()),
    ),
  );
  await tester.pumpAndSettle();
}

class _FailFirstWrite extends InMemorySharedPreferencesStore {
  _FailFirstWrite() : super.withData({});
  int writes = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes++;
    if (writes == 1) return false;
    return super.setValue(valueType, key, value);
  }
}
