import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/video_fit.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/player/playlet_more_panel_light.dart';

void main() {
  testWidgets(
    'light panel shows a danmaku-settings row after the danmaku switch',
    (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayletMorePanelLight(
              danmakuEnabled: true,
              onToggleDanmaku: () {},
              onOpenDanmakuSettings: () => opened++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('弹幕设置'), findsOneWidget);
      await tester.tap(find.text('弹幕设置'));
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'light panel hides the danmaku-settings row without its callback',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PlayletMorePanelLight(
              danmakuEnabled: true,
              onToggleDanmaku: _noop,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('弹幕设置'), findsNothing);
      expect(find.text('弹幕'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tapping the danmaku row flips the switch in place', (
    tester,
  ) async {
    var toggles = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayletMorePanelLight(
            danmakuEnabled: true,
            onToggleDanmaku: () => toggles++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('player-more-light-danmaku-row'));
    expect(
      tester.getSemantics(row).flagsCollection.isToggled == ui.Tristate.isTrue,
      isTrue,
    );
    // 开关行不关闭面板：点完不重开面板，开关必须立刻显示关闭。
    await tester.tap(find.text('弹幕'));
    await tester.pump();
    expect(toggles, 1);
    expect(
      tester.getSemantics(row).flagsCollection.isToggled == ui.Tristate.isTrue,
      isFalse,
    );
    await tester.tap(find.text('弹幕'));
    await tester.pump();
    expect(toggles, 2);
    expect(
      tester.getSemantics(row).flagsCollection.isToggled == ui.Tristate.isTrue,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('danmaku switch follows externally updated enabled', (
    tester,
  ) async {
    var toggles = 0;
    // 父级在面板打开期间翻转 danmakuEnabled 并原地重建：开关必须跟随，
    // 否则之后每次点击都会与父级持续反向。
    Widget buildPanel({required bool enabled}) => MaterialApp(
      home: Scaffold(
        body: PlayletMorePanelLight(
          danmakuEnabled: enabled,
          onToggleDanmaku: () => toggles++,
        ),
      ),
    );
    await tester.pumpWidget(buildPanel(enabled: true));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('player-more-light-danmaku-row'));
    expect(
      tester.getSemantics(row).flagsCollection.isToggled == ui.Tristate.isTrue,
      isTrue,
    );
    await tester.pumpWidget(buildPanel(enabled: false));
    await tester.pump();
    expect(
      tester.getSemantics(row).flagsCollection.isToggled == ui.Tristate.isTrue,
      isFalse,
    );
    // 同步后点击应从父级当前值翻转，而不是从旧 State 的旧值翻转。
    await tester.tap(find.text('弹幕'));
    await tester.pump();
    expect(toggles, 1);
    expect(
      tester.getSemantics(row).flagsCollection.isToggled == ui.Tristate.isTrue,
      isTrue,
    );
    await tester.pumpWidget(buildPanel(enabled: true));
    await tester.pump();
    expect(
      tester.getSemantics(row).flagsCollection.isToggled == ui.Tristate.isTrue,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'danmaku switch starts off and follows externally updated enabled',
    (tester) async {
      Widget buildPanel({required bool enabled}) => MaterialApp(
        home: Scaffold(
          body: PlayletMorePanelLight(
            danmakuEnabled: enabled,
            onToggleDanmaku: () {},
          ),
        ),
      );
      await tester.pumpWidget(buildPanel(enabled: false));
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('player-more-light-danmaku-row'));
      expect(
        tester.getSemantics(row).flagsCollection.isToggled ==
            ui.Tristate.isTrue,
        isFalse,
      );
      await tester.pumpWidget(buildPanel(enabled: true));
      await tester.pump();
      expect(
        tester.getSemantics(row).flagsCollection.isToggled ==
            ui.Tristate.isTrue,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('rate and quality are entry rows, never inline pills', (
    tester,
  ) async {
    // feed 卡片没有播放页那条底栏，面板里留「倍速」「清晰度」入口行；
    // 档位本身不再内联铺开（药丸行/展开列表都撤了），点开走档位弹层。
    var rates = 0;
    var qualities = 0;
    Future<void> openPanel() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    // 入口行点击会先收起面板再交给宿主（级联开档位弹层），
                    // 所以面板得真的挂在一条路由上。
                    builder: (_) => PlayletMorePanelLight(
                      rateLabel: '1.25x',
                      onOpenRate: () => rates++,
                      qualityLabel: '720P',
                      onOpenQuality: () => qualities++,
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    await openPanel();
    final panel = find.byKey(const ValueKey('player-more-light-panel'));
    expect(panel, findsOneWidget);
    expect(find.text('倍速'), findsOneWidget);
    expect(find.text('1.25x'), findsOneWidget);
    expect(find.text('清晰度'), findsOneWidget);
    expect(find.text('720P'), findsOneWidget);
    for (final label in ['0.75x', '1x', '1.5x', '2x', '3x']) {
      expect(find.text(label), findsNothing, reason: '$label 不该内联在面板里');
    }
    await tester.tap(find.text('倍速'));
    await tester.pumpAndSettle();
    expect(rates, 1);
    expect(panel, findsNothing);
    // 面板收起后重开，清晰度行走同一条路。
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清晰度'));
    await tester.pumpAndSettle();
    expect(qualities, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the entry rows disappear when the host has no use for them', (
    tester,
  ) async {
    // 播放页的「视频设置」不传这两个回调：底栏右下角已经显示当前档，
    // 点它直接开档位弹层，面板里不留第二个入口。
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PlayletMorePanelLight())),
    );
    await tester.pumpAndSettle();
    expect(find.text('倍速'), findsNothing);
    expect(find.text('清晰度'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('light panel only offers video fit when supported', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PlayletMorePanelLight())),
    );
    expect(find.text('画幅'), findsNothing);
    final fits = <VideoFit>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayletMorePanelLight(
            videoFit: VideoFit.contain,
            onVideoFitChanged: fits.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('完整显示'), findsOneWidget);
    await tester.tap(find.text('画幅'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('video-fit-auto')));
    await tester.pumpAndSettle();
    expect(fits, [VideoFit.adaptive]);
    expect(find.text('自动适配'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('video fit value and selection are readable in $brightness', (
      tester,
    ) async {
      final theme = AppTheme.createTheme(brightness);
      final sheet = brightness == Brightness.dark
          ? const Color(0xFF1C1C1C)
          : const Color(0xFFFAFAFA);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            backgroundColor: sheet,
            body: PlayletMorePanelLight(onVideoFitChanged: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Color renderedColor(Finder target) => tester
          .widget<RichText>(
            find.descendant(of: target, matching: find.byType(RichText)),
          )
          .text
          .style!
          .color!;

      void expectReadable(Finder text, Color background) {
        final ink = Color.alphaBlend(renderedColor(text), background);
        expect(
          ThemeColors.contrast(ink, background),
          greaterThanOrEqualTo(4.5),
          reason: '$text on $background',
        );
      }

      final row = find.byKey(const ValueKey('player-more-video-fit-row'));
      final card = tester.widget<DecoratedBox>(
        find.ancestor(of: row, matching: find.byType(DecoratedBox)).first,
      );
      final fill = (card.decoration as BoxDecoration).color!;
      expectReadable(find.text('自动适配'), Color.alphaBlend(fill, sheet));

      await tester.tap(row);
      await tester.pumpAndSettle();
      final selected = find.byKey(const ValueKey('video-fit-auto'));
      expect(tester.widget<ListTile>(selected).selected, isTrue);
      final dialog = tester.widget<Material>(
        find.ancestor(of: selected, matching: find.byType(Material)).first,
      );
      Finder inSelection(Finder finder) =>
          find.descendant(of: selected, matching: finder);
      expectReadable(inSelection(find.text('自动适配')), dialog.color!);
      expectReadable(inSelection(find.textContaining('保留完整高度')), dialog.color!);
      expect(
        renderedColor(inSelection(find.byIcon(Icons.check_rounded))),
        theme.colorScheme.primary,
      );
    });
  }
}

void _noop() {}
