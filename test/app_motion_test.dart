import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/renderer_capabilities.dart';
import 'package:fqapp/widgets/app_motion.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/home/home_skeleton.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:fqapp/widgets/unsupported_feature_page.dart';

const _control = ValueKey('control');

Widget _host(Widget child, {MediaQueryData media = const MediaQueryData()}) =>
    MaterialApp(
      theme: AppTheme.createTheme(Brightness.light),
      home: Scaffold(
        body: MediaQuery(
          data: media,
          child: Center(child: child),
        ),
      ),
    );

void main() {
  testWidgets('contact rebounds once and keeps the original hit target', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        JellyPress(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            child: const SizedBox(key: _control, width: 100, height: 48),
          ),
        ),
      ),
    );
    double scaleY() => tester
        .widget<Transform>(
          find.descendant(
            of: find.byType(JellyPress),
            matching: find.byType(Transform),
          ),
        )
        .transform
        .entry(1, 1);
    final rect = tester.getRect(find.byKey(_control));
    final finger = await tester.startGesture(
      rect.topLeft + const Offset(.5, .5),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 85));
    expect(scaleY(), lessThan(1));
    expect(tester.getSize(find.byKey(_control)), rect.size);
    await finger.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 155));
    expect(scaleY(), greaterThan(1));
    await tester.pumpAndSettle();
    expect(scaleY(), 1);
    expect(taps, 1);
    final drag = await tester.startGesture(rect.center);
    await tester.pump();
    await drag.moveBy(const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(scaleY(), 1);
    await drag.up();
    expect(taps, 1);
  });

  testWidgets('detached press ignores release, cancellation and movement', (
    tester,
  ) async {
    for (final event in ['up', 'cancel', 'move']) {
      await tester.pumpWidget(
        _host(
          const JellyPress(
            child: ColoredBox(
              key: _control,
              color: Colors.blue,
              child: SizedBox(width: 100, height: 48),
            ),
          ),
        ),
      );
      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(_control)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 95));
      await tester.pumpWidget(const SizedBox.shrink());
      if (event == 'move') await finger.moveBy(const Offset(0, 40));
      if (event == 'cancel') {
        await finger.cancel();
      } else {
        await finger.up();
      }
      await tester.pump();
      expect(tester.takeException(), isNull, reason: event);
    }
  });

  testWidgets('one border sweep, no replay on rebuild and no idle ticker', (
    tester,
  ) async {
    Widget control(bool active) => _host(
      FlowBorder(
        active: active,
        child: const SizedBox(key: _control, width: 160, height: 44),
      ),
    );
    await tester.pumpWidget(control(false));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(control(true));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pumpAndSettle();
    await tester.pumpWidget(control(true));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.getSize(find.byKey(_control)), const Size(160, 44));
  });

  testWidgets('static modes skip feedback, including a change mid-sweep', (
    tester,
  ) async {
    final mode = effectsMode.value;
    final ink = einkModeNotifier.value;
    addTearDown(() {
      effectsMode.value = mode;
      einkModeNotifier.value = ink;
    });
    for (final choice in ['reduce', 'accessible', 'contrast', 'lite', 'ink']) {
      effectsMode.value = EffectsMode.full;
      einkModeNotifier.value = false;
      Widget host([MediaQueryData media = const MediaQueryData()]) => _host(
        FlowBorder(
          active: true,
          child: JellyPress(
            child: Container(
              width: 150,
              height: 44,
              key: _control,
              color: Colors.blue,
            ),
          ),
        ),
        media: media,
      );
      await tester.pumpWidget(host());
      await tester.pump();
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      effectsMode.value = choice == 'lite'
          ? EffectsMode.light
          : EffectsMode.full;
      einkModeNotifier.value = choice == 'ink';
      await tester.pumpWidget(
        host(
          MediaQueryData(
            disableAnimations: choice == 'reduce',
            accessibleNavigation: choice == 'accessible',
            highContrast: choice == 'contrast',
          ),
        ),
      );
      await tester.tap(find.byKey(_control));
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0, reason: choice);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets(
    'loading and settings values wrap on a large-text narrow display',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _host(
          const SingleChildScrollView(
            child: Column(
              children: [
                SettingsRow(
                  icon: Icons.book,
                  title: '默认阅读器',
                  value: '根据书籍的类型自动选择阅读器',
                ),
                HomeSkeletonFrame(
                  showLoadingStatus: true,
                  loadingStatus: '正在整理上次阅读的章节和本地书架',
                  continueRow: SizedBox.shrink(),
                  sectionHeader: SizedBox.shrink(),
                  card: SizedBox(height: 50),
                ),
              ],
            ),
          ),
          media: const MediaQueryData(
            disableAnimations: true,
            textScaler: TextScaler.linear(2),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets('不支持视频的小屏可以滚动读完说明，不显示重试或加载动画', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 208));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const copy = '当前平台没有内置视频播放器。搜书、书架和阅读可以正常使用。';
    await tester.pumpWidget(
      _host(
        const UnsupportedFeaturePage(
          icon: Icons.movie_outlined,
          title: '短剧暂不支持',
          description: copy,
        ),
        media: const MediaQueryData(textScaler: TextScaler.linear(2)),
      ),
    );
    await tester.ensureVisible(find.text(copy));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text(copy)).dy, lessThanOrEqualTo(208));
    expect(find.text('重试'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('book covers and controls share the study palette', () {
    for (final brightness in Brightness.values) {
      final theme = AppTheme.createTheme(
        brightness,
        style: AppThemeStyle.study,
      );
      final palette = HomePalette(
        brightness == Brightness.dark,
        style: AppThemeStyle.study,
      );
      expect(palette.accentFill, theme.colorScheme.primary);
      expect(palette.accentText, theme.colorScheme.primary);
    }
  });
}
