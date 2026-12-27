import 'package:material_ui/material_ui.dart';

import 'app_motion.dart';
import 'home/home_design.dart';
import 'expressive/expressive_refresh.dart';
import 'expressive/expressive_motion.dart';

/// 所有列表共用的下拉刷新。首屏、分页和按钮重试仍由页面负责。
class AppRefreshIndicator extends StatefulWidget {
  const AppRefreshIndicator({
    super.key,
    this.loading = false,
    this.edgeOffset = 0,
    required this.onRefresh,
    required this.child,
  });

  /// 页面自身正在加载时不再接受新的下拉手势。
  final bool loading;
  final double edgeOffset;
  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  State<AppRefreshIndicator> createState() => _AppRefreshIndicatorState();
}

class _AppRefreshIndicatorState extends State<AppRefreshIndicator> {
  Widget? _previous;
  final _content = GlobalKey();

  Future<void> _refresh() async {
    if (widget.loading || _previous != null) return;
    // 空态或错误页重试时也保留原视图，避免同时出现页内加载提示。
    setState(() => _previous = widget.child);
    try {
      await widget.onRefresh();
    } finally {
      if (mounted) setState(() => _previous = null);
    }
  }

  bool _accept(ScrollNotification event) =>
      event.depth == 0 &&
      (event is! ScrollStartNotification || !widget.loading);

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final child = KeyedSubtree(
      key: _content,
      child: widget.loading ? _previous ?? widget.child : widget.child,
    );
    final reduced = !AppMotion.enabled(context);
    // 系统动画偏好改变时保持滚动视图的父节点不变，避免丢失滚动位置。
    return Stack(
      children: [
        if (reduced)
          RefreshIndicator.noSpinner(
            notificationPredicate: _accept,
            onRefresh: _refresh,
            child: child,
          )
        else if (expressiveControls(context) && widget.edgeOffset == 0)
          ExpressiveRefreshIndicator(
            onRefresh: _refresh,
            color: palette.accentFill,
            backgroundColor: palette.surface,
            child: child,
          )
        else
          RefreshIndicator(
            color: palette.accentFill,
            backgroundColor: palette.surface,
            edgeOffset: widget.edgeOffset,
            notificationPredicate: _accept,
            onRefresh: _refresh,
            child: child,
          ),
        if (reduced && _previous != null)
          Positioned(
            top: widget.edgeOffset + 8,
            left: 0,
            right: 0,
            child: const IgnorePointer(child: StaticRefreshHint()),
          ),
      ],
    );
  }
}

class StaticRefreshHint extends StatelessWidget {
  const StaticRefreshHint({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Center(
      child: Semantics(
        liveRegion: true,
        child: ColoredBox(
          color: palette.surface,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text('正在刷新内容', style: TextStyle(color: palette.ink)),
          ),
        ),
      ),
    );
  }
}

/// 只在仍有可用内容的页面使用；首屏失败保留原有错误页和重试入口。
void showRefreshFailure(BuildContext context) {
  if (ModalRoute.isCurrentOf(context) == false) return;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('刷新失败，已保留原有内容')));
}
