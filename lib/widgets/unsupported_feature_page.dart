import 'package:material_ui/material_ui.dart';

import 'home/home_feed_states.dart';

/// 当前平台没有对应原生实现的页面占位。
///
/// 用于「功能本身在这个平台没做」的情况，与「出错」区分开：这里不展示重试，
/// 也不假装加载中，明确告诉用户去用别的入口。
class UnsupportedFeaturePage extends StatelessWidget {
  const UnsupportedFeaturePage({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
  });

  final IconData icon;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) => HomeStateView(
    icon: icon,
    title: title,
    message: description,
    scrollable: true,
  );
}
