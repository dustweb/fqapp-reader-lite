import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_more_config_sheet.dart';

void main() {
  for (final (size, scale, preset) in [
    (const Size(390, 800), 1.0, ReaderThemePreset.light),
    (const Size(320, 560), 1.6, ReaderThemePreset.dark),
    (const Size(568, 320), 1.6, ReaderThemePreset.eink),
  ]) {
    testWidgets('更多设置在 $size / $scale / ${preset.name} 下可切模式并进入二级设置', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var settings = const ReaderMenuSettings();
      (bool?, bool?)? chosen;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showReaderMoreConfigSheet(
                  context: context,
                  preset: preset,
                  settings: settings,
                  onChanged: (next) => settings = next,
                  onToolSelected: (_) {},
                  onPageTurning: () {},
                  systemBarSettings: ReaderSystemBarSettings(
                    showStatus: true,
                    showNavigation: false,
                    headerReplacesStatus: false,
                    onChanged: ({status, navigation}) =>
                        chosen = (status, navigation),
                  ),
                  tapLayout: '单手模式',
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        final item = find.text(label);
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await tap('打开');
      expect(find.text('单手模式'), findsOneWidget);
      expect(find.byType(Switch), findsNothing);
      expect(find.text('屏幕方向'), findsNothing);
      if (scale == 1) {
        expect(find.text('AI').hitTestable(), findsOneWidget);
        expect(
          tester.getCenter(find.text('全部显示')).dy,
          tester.getCenter(find.text('沉浸阅读')).dy,
        );
      }
      await tap('沉浸阅读');
      expect(chosen, (false, false));
      await tap('屏幕与显示');
      await tap('屏幕常亮');
      final option = find.widgetWithText(CheckedPopupMenuItem<String>, '5 分钟');
      await tester.ensureVisible(option);
      await tester.pumpAndSettle();
      await tester.tap(option);
      await tester.pumpAndSettle();
      expect(settings.integer('keep_light'), 300);
      await tester.tap(find.byTooltip('关闭屏幕与显示'));
      await tester.pumpAndSettle();
      expect(find.text('快捷工具'), findsOneWidget);
    });
  }
}
