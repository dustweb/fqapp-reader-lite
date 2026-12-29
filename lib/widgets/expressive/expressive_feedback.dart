import 'package:material_3_expressive/material_3_expressive.dart'
    show M3EDialog, M3EDialogInset, M3ESnackbar;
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
      final dialog = M3EDialog(
        title: title,
        content: content == null
            ? null
            : Material(type: MaterialType.transparency, child: content),
        actions: actions,
      );
      return M3EDialogInset(
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 360 ? 16 : 24,
        ),
        resizeToAvoidBottomInset: true,
        child: LayoutBuilder(
          builder: (context, bounds) {
            // Pinned title and actions alone can exceed a landscape viewport.
            // Let the entire dialog scroll when there is no room for its body.
            final compact =
                bounds.maxHeight <
                140 + 6 * MediaQuery.textScalerOf(context).scale(20);
            if (!compact) return dialog;
            return SingleChildScrollView(primary: false, child: dialog);
          },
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
