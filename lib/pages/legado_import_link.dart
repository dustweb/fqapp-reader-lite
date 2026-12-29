import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/legado_source_io.dart';
import 'legado_source_manager_page.dart';

/// Listen for both launch URLs and links delivered to a running application.
/// An external app can only offer a URL. No HTTP or script runs before consent.
class LegadoImportLinks with WidgetsBindingObserver {
  LegadoImportLinks(this.navigator, this.ready);

  final GlobalKey<NavigatorState> navigator;
  final Future<void> ready;
  bool _disposed = false;
  bool _showing = false;
  String? _pending;

  static bool handles(String value) =>
      RegExp(r'^(?:legado|yuedu)://', caseSensitive: false).hasMatch(value);

  static Uri? targetOf(String value) {
    if (!handles(value)) return null;
    try {
      final target = Uri.tryParse(LegadoSourceIo.unwrap(value));
      if (target == null ||
          (target.scheme != 'https' && target.scheme != 'http') ||
          target.host.isEmpty ||
          target.userInfo.isNotEmpty) {
        return null;
      }
      return target;
    } on FormatException {
      return null;
    } on ArgumentError {
      // Uri.decodeComponent also reports malformed percent escapes this way.
      return null;
    }
  }

  void attach() {
    WidgetsBinding.instance.addObserver(this);
    final launch = WidgetsBinding.instance.platformDispatcher.defaultRouteName;
    if (handles(launch)) _open(launch);
  }

  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async {
    final value = routeInformation.uri.toString();
    if (!handles(value)) return false;
    _open(value);
    return true;
  }

  void _open(String value) {
    if (_disposed) return;
    _pending = value;
    if (!_showing) unawaited(_drain());
  }

  Future<void> _drain() async {
    _showing = true;
    try {
      await ready;
      while (!_disposed && _pending != null) {
        await WidgetsBinding.instance.endOfFrame;
        final nav = navigator.currentState;
        final context = nav?.overlay?.context;
        if (_disposed || nav == null || context == null || !context.mounted) {
          return;
        }
        final value = _pending!;
        _pending = null;
        final target = targetOf(value);
        if (target == null) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('无法识别书源链接，请检查导入地址')));
          continue;
        }
        final confirm = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('从外部链接导入书源'),
            content: SingleChildScrollView(
              child: Text('将从 ${target.origin} 加载书源预览。请确认来源可信，预览后再选择要保存的书源。'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('查看预览'),
              ),
            ],
          ),
        );
        if (!_disposed && confirm == true && nav.mounted) {
          await nav.push<void>(
            MaterialPageRoute(
              builder: (_) => LegadoSourceManagerPage(initialImport: value),
            ),
          );
        }
      }
    } finally {
      _showing = false;
    }
  }
}
