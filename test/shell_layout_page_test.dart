import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:fqapp/pages/shell_layout_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/classic_shelf_header_preferences.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/shell_layout.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/widgets/home/home_rank_shelf.dart';
import 'support/app_ui_host.dart';

void main() {
  final store = ShellLayoutStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.value = const ShellLayout();
    ClassicShelfHeaderPreferences.instance.resetForTest();
  });
  tearDown(() {
    einkModeNotifier.value = false;
    DramaFeaturePreferences.instance.enabled.value = true;
    store.value = const ShellLayout();
  });

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester t, {
    AppThemeStyle style = AppThemeStyle.classic,
    Size size = const Size(390, 844),
  }) async {
    await t.binding.setSurfaceSize(size);
    addTearDown(() => t.binding.setSurfaceSize(null));
    final host = AppThemeStyleStore(missingStyle: style);
    addTearDown(host.dispose);
    await t.pumpWidget(
      AppUiHost(
        store: host,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const ShellLayoutPage(),
                ),
              ),
              child: const Text('打开布局'),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await tap(t, find.text('打开布局'));
  }

  Finder key(String id) => find.byKey(ValueKey(id));
  testWidgets('慢帧降级后明确说明立体书架使用平面轮播', (t) async {
    HomeRankShelf.degraded = true;
    addTearDown(() => HomeRankShelf.degraded = false);
    store.value = store.value.copyWith(rankStyle: HomeRankStyle.shelf);
    await open(t);
    await t.ensureVisible(key('layout-rank-style'));
    await t.pumpAndSettle();
    expect(find.textContaining('书架动画卡顿'), findsOneWidget);
  });

  testWidgets('排行榜样式应用后持久化，未知旧值跟随主题', (t) async {
    expect(
      ShellLayout.decode('{"rankStyle":"old"}').rankStyle,
      HomeRankStyle.theme,
    );
    await open(t);
    await tap(t, key('layout-rank-style'));
    await tap(t, find.text('普通封面').last);
    expect(store.value.rankStyle, HomeRankStyle.theme);
    await tap(t, key('layout-apply'));
    expect(store.value.rankStyle, HomeRankStyle.covers);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(
      ShellLayout.decode(prefs.get(ShellLayoutStore.key)).rankStyle,
      HomeRankStyle.covers,
    );
  });

  for (final rejectHeader in [true, false]) {
    testWidgets(
      'discard and restart after rejected ${rejectHeader ? "header" : "rollback"}',
      (t) async {
        final backend = _RejectHeaderWrite(rejectHeader);
        SharedPreferencesStorePlatform.instance = backend;
        await open(t);
        await tap(t, key('layout-visibility-home'));
        await tap(t, find.text('两行极简'));
        await tap(t, find.text('胶囊直达').last);
        await tap(t, key('layout-apply'));
        expect(find.textContaining('未能保存布局'), findsOneWidget);
        expect(store.value.hidden, isEmpty);
        expect(
          ClassicShelfHeaderPreferences.instance.value,
          ClassicShelfHeaderStyle.minimal,
        );
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await tap(t, find.text('打开布局'));
        expect(
          ClassicShelfHeaderPreferences.instance.value,
          ClassicShelfHeaderStyle.minimal,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        expect(prefs.get(ShellLayoutStore.key), isNull);
        final cold = ClassicShelfHeaderPreferences();
        await cold.load();
        expect(cold.value, ClassicShelfHeaderStyle.minimal);
        backend.allowWrites = true;
        await cold.saveLayout(const ShellLayout(hidden: {ShellTab.home}));
        await prefs.reload();
        await cold.load();
        expect(cold.value, ClassicShelfHeaderStyle.minimal);
        expect(store.value.hidden, {ShellTab.home});
      },
    );
  }

  testWidgets(
    'failed save rolls back the shelf style and retry commits the draft',
    (t) async {
      SharedPreferencesStorePlatform.instance = _RejectFirstLayout();
      await open(t);
      await tap(t, key('layout-visibility-home'));
      await tap(t, find.text('两行极简'));
      await tap(t, find.text('胶囊直达').last);
      await tap(t, key('layout-apply'));
      expect(store.value.hidden, isEmpty);
      expect(
        (await SharedPreferences.getInstance()).get(ShellLayoutStore.key),
        isNull,
      );
      expect(
        ClassicShelfHeaderPreferences.instance.value,
        ClassicShelfHeaderStyle.minimal,
      );
      expect(find.textContaining('未能保存布局'), findsOneWidget);
      await tap(t, key('layout-apply'));
      expect(store.value.hidden, {ShellTab.home});
      expect(
        ClassicShelfHeaderPreferences.instance.value,
        ClassicShelfHeaderStyle.pills,
      );
      expect(find.text('打开布局'), findsOneWidget);
    },
  );
  testWidgets(
    'preview stays local until applied and discard leaves live navigation alone',
    (t) async {
      await open(t);
      await tap(t, key('layout-visibility-home'));
      expect(
        find.descendant(of: find.byType(ShellDock), matching: find.text('首页')),
        findsNothing,
      );
      expect(store.value.hidden, isEmpty);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(
        (await SharedPreferences.getInstance()).containsKey(
          ShellLayoutStore.key,
        ),
        isFalse,
      );
      await tap(t, find.text('打开布局'));
      await tap(t, key('layout-move-home'));
      await tap(t, find.text('下移'));
      await tap(t, key('layout-visibility-home'));
      await tap(t, key('layout-apply'));
      expect(find.text('打开布局'), findsOneWidget);
      expect(store.value.order.first, ShellTab.shelf);
      expect(store.value.hidden, {ShellTab.home});
      final fresh = ShellLayoutStore()
        ..load(await SharedPreferences.getInstance());
      expect(fresh.value.visibleIds(false), [2, 3]);
      expect(fresh.value.order[1], ShellTab.drama);
    },
  );
  testWidgets(
    'reordering with drag and group reset do not change other groups',
    (t) async {
      await open(t);
      final handle = find.byIcon(Icons.drag_handle_rounded).first;
      await t.drag(handle, const Offset(0, 130));
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(key('layout-row-home')).dy,
        greaterThan(t.getTopLeft(key('layout-row-shelf')).dy),
      );
      await tap(t, find.text('悬浮底栏'));
      await tap(t, find.text('恢复默认').first);
      await tap(t, key('layout-apply'));
      expect(store.value.order, ShellTab.values);
      expect(store.value.floating, false);
    },
  );
  testWidgets(
    'saving header, search position and home module updates shared preferences',
    (t) async {
      await open(t);
      await tap(t, find.text('两行极简'));
      await tap(t, find.text('胶囊直达').last);
      await tap(t, find.text('书城搜索放在左侧'));
      await tap(t, find.text('显示继续阅读'));
      await tap(t, key('layout-apply'));
      expect(
        ClassicShelfHeaderPreferences.instance.value,
        ClassicShelfHeaderStyle.pills,
      );
      expect(store.value.searchLeft, isTrue);
      expect(store.value.continueReading, isFalse);
    },
  );
  testWidgets('disabled drama stays disabled even after a group reset', (
    t,
  ) async {
    DramaFeaturePreferences.instance.enabled.value = false;
    await open(t);
    expect(key('layout-visibility-drama'), findsNothing);
    await tap(t, find.text('恢复默认').first);
    expect(
      find.descendant(of: find.byType(ShellDock), matching: find.text('短剧')),
      findsNothing,
    );
    expect(key('layout-row-drama'), findsNothing);
    expect(find.textContaining('短剧'), findsNothing);
  });
  for (final style in AppThemeStyle.values) {
    testWidgets('narrow screen, large fonts and accessible actions in $style', (
      t,
    ) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await open(t, style: style, size: const Size(320, 640));
      expect(t.takeException(), isNull);
      expect(key('layout-row-drama'), findsNothing);
      await tap(t, key('layout-visibility-home'));
      await tap(t, key('layout-apply'));
      expect(store.value.hidden, {ShellTab.home});
    });
  }
}

class _RejectFirstLayout extends InMemorySharedPreferencesStore {
  _RejectFirstLayout() : super.withData({});
  bool failed = false;
  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (!failed && key.endsWith(ShellLayoutStore.key)) {
      failed = true;
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

class _RejectHeaderWrite extends InMemorySharedPreferencesStore {
  _RejectHeaderWrite(this.rejectInitial) : super.withData({});
  final bool rejectInitial;
  bool allowWrites = false;
  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (!allowWrites &&
        (key.endsWith(ShellLayoutStore.key) ||
            key.endsWith(ClassicShelfHeaderPreferences.preferenceKey) &&
                (rejectInitial || value == 'minimal'))) {
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}
