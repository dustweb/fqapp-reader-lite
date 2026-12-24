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

  @override
  bool updateShouldNotify(ShellDockSpacing oldWidget) => gap != oldWidget.gap;
}
