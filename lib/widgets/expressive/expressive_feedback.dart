import 'package:material_3_expressive/material_3_expressive.dart'
    show M3EDialog, M3ESnackbar;
import 'package:material_ui/material_ui.dart';
import 'expressive_motion.dart';

/// Simple notices only. Undo and retry actions stay on the scaffold queue.
void showAppNotice(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 4),
}) {
  if (expressiveControls(context)) {
    M3ESnackbar.show(context, message: message, duration: duration);
    return;
  }
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message), duration: duration));
}

class AppConfirmDialog extends StatelessWidget {
  const AppConfirmDialog({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
    this.scrollable = false,
  });
  final String title;
  final Widget? content;
  final List<Widget> actions;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    if (expressiveControls(context)) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: M3EDialog(
            title: title,
            content: content == null
                ? null
                : Material(type: MaterialType.transparency, child: content),
            actions: actions,
          ),
        ),
      );
    }
    return AlertDialog(
      title: Text(title),
      scrollable: scrollable,
      content: content,
      actions: actions,
    );
  }
}
