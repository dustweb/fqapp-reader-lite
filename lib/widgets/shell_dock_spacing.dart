import 'package:material_ui/material_ui.dart';

import '../services/theme_package.dart';

/// Only descendants that budget for the dock rebuild when the gap changes.
class ShellDockSpacing extends InheritedWidget {
  const ShellDockSpacing({super.key, required this.gap, required super.child});
  final double? gap;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellDockSpacing>()?.gap ??
      Theme.of(context).extension<ThemePresentation>()?.dock.bottomInset ??
      0;

  /// Scaffold(extendBody: true) includes the measured dock, its custom gap
  /// and the safe area in body padding. Without a dock only the safe area
  /// remains. Never add the configured gap to this value a second time.
  static double scrollPaddingOf(BuildContext context, {double spacing = 24}) =>
      MediaQuery.paddingOf(context).bottom + spacing;

  @override
  bool updateShouldNotify(ShellDockSpacing oldWidget) => gap != oldWidget.gap;
}
