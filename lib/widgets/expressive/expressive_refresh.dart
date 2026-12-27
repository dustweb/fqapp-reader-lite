import 'package:material_3_expressive/material_3_expressive.dart'
    show M3ERefreshIndicator;
import 'package:material_ui/material_ui.dart';
import 'expressive_motion.dart';

class ExpressiveRefreshIndicator extends StatefulWidget {
  const ExpressiveRefreshIndicator({
    super.key,
    required this.child,
    required this.onRefresh,
    this.color,
    this.backgroundColor,
  });
  final Widget child;
  final RefreshCallback onRefresh;
  final Color? color;
  final Color? backgroundColor;

  @override
  State<ExpressiveRefreshIndicator> createState() =>
      _ExpressiveRefreshIndicatorState();
}

class _ExpressiveRefreshIndicatorState
    extends State<ExpressiveRefreshIndicator> {
  // Reparent the existing scrollable when the indicator type changes.
  final _content = GlobalKey();
  @override
  Widget build(BuildContext context) {
    final child = KeyedSubtree(key: _content, child: widget.child);
    final ExpressiveRefreshIndicator(:color, :backgroundColor, :onRefresh) =
        widget;
    if (expressiveControls(context)) {
      return M3ERefreshIndicator(
        onRefresh: onRefresh,
        color: color,
        backgroundColor: backgroundColor,
        semanticsLabel: '下拉刷新',
        child: child,
      );
    }
    return RefreshIndicator(
      onRefresh: onRefresh,
      color: color,
      backgroundColor: backgroundColor,
      child: child,
    );
  }
}
