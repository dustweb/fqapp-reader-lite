import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/pages/rss_subscriptions_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/rss_subscription_store.dart';

void main() {
  late Directory directory;
  late RssSubscriptionStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('rss-page-test-');
    Hive.init(directory.path);
    store = RssSubscriptionStore();
    await store.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('空订阅在窄屏大字可添加，键盘弹出后可检查地址并取消', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.dark),
        home: RssSubscriptionsPage(store: store),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有订阅源'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('rss-refresh-all')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('添加订阅'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    addTearDown(tester.view.resetViewInsets);
    final url = find.byKey(const ValueKey('rss-feed-url-input'));
    await tester.enterText(url, 'invalid');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('rss-save-subscription')));
    await tester.pumpAndSettle();
    expect(find.text('添加 RSS 订阅'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('还没有订阅源'), findsOneWidget);
    expect(store.subscriptions(), isEmpty);
  });
}
