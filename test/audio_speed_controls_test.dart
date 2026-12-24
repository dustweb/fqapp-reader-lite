import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/widgets/audio/audio_speed_controls.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _mount(
  WidgetTester tester, {
  double rate = 1.25,
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.createTheme(brightness, style: AppThemeStyle.classic),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => AudioSpeedControls(
            rate: rate,
            minRate: 0.5,
            maxRate: 3,
            onChanged: (value) => setState(() => rate = value),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('only the active preset exposes selection on its tap target', (
    tester,
  ) async {
    await _mount(tester);
    void checkSelection(String label, Tristate selected) {
      final node = tester
          .getSemantics(find.widgetWithText(TextButton, label))
          .getSemanticsData();
      expect(node.label, isNotEmpty);
      expect(node.hasAction(SemanticsAction.tap), isTrue);
      expect(node.flagsCollection.isSelected, selected);
    }

    checkSelection('1.25×', Tristate.isTrue);
    checkSelection('原速', Tristate.isFalse);
    await tester.tap(find.text('原速'));
    await tester.pumpAndSettle();
    checkSelection('1.25×', Tristate.isFalse);
    checkSelection('原速', Tristate.isTrue);
  });

  testWidgets(
    'slider announces the live rate and retains its discrete actions',
    (tester) async {
      await _mount(tester, rate: 1.23);
      final slider = find.semantics.byAction(SemanticsAction.increase);
      expect(slider.evaluate().single.value, '1.23 倍');
      await tester.tap(find.byTooltip('加快 0.05 倍'));
      await tester.pumpAndSettle();
      expect(slider.evaluate().single.value, '1.28 倍');
      final next = slider.evaluate().single.increasedValue;
      tester.semantics.increase(slider);
      await tester.pumpAndSettle();
      expect(slider.evaluate().single.value, next);
      expect(next, '1.35 倍');
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('selected preset has readable text in $brightness', (
      tester,
    ) async {
      await _mount(tester, brightness: brightness);
      final preset = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '1.25×'),
      );
      final ink = preset.style!.foregroundColor!
          .resolve({})!
          .computeLuminance();
      final fill = preset.style!.backgroundColor!
          .resolve({})!
          .computeLuminance();
      expect((ink + 0.05) / (fill + 0.05), greaterThanOrEqualTo(4.5));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
    });
  }
}
