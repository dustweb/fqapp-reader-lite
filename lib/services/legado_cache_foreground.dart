import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_log.dart';
import 'chapter_download.dart';

/// The foreground notification follows the queue, even when no cache sheet is
/// mounted. A restored, paused queue stays silent until the user resumes it.
class LegadoCacheForeground {
  LegadoCacheForeground._();

  static final instance = LegadoCacheForeground._();
  static const _channel = MethodChannel('fqapp/legado_cache');
  final notice = ValueNotifier<String?>(null);

  bool _installed = false;
  bool _enabled = false;
  bool _denied = false;
  int _generation = 0;
  List<ChapterDownload> _active = const [];
  Timer? _refresh;
  int _running = 0;
  bool _lost = false;
  bool _handlingAction = false;

  void install() {
    if (_installed || defaultTargetPlatform != TargetPlatform.android) return;
    _installed = true;
    _channel.setMethodCallHandler(_onCall);
    WholeBookDownload.changes.addListener(_changed);
    _changed();
  }

  Future<void> requestNotifications() async {
    if (!_installed) return;
    try {
      _denied =
          await _channel.invokeMethod<bool>('requestNotifications') != true;
    } on PlatformException catch (error) {
      AppLog.w('cache', '无法请求书源缓存通知权限', error: error);
      _denied = true;
    } on MissingPluginException {
      _denied = true;
    }
    _updateNotice();
  }

  void _updateNotice() {
    notice.value = _lost
        ? '后台服务不可用，请保持应用在前台完成缓存'
        : _denied
        ? '通知已关闭，可在下载管理中操作缓存任务'
        : null;
  }

  void _changed() {
    if (_handlingAction) return;
    final tasks = WholeBookDownload.tasks
        .where(
          (task) =>
              task.book.id.startsWith('legado:') &&
              (task.value.running || task.value.paused),
        )
        .toList();
    final running = tasks.where((t) => t.value.running).length;
    if (!_enabled && running == 0) return;
    if (!listEquals(_active, tasks) || _running != running) {
      _refresh?.cancel();
      _refresh = null;
      _generation++;
      _active = tasks;
      _running = running;
      _enabled = tasks.isNotEmpty;
      _lost = false;
      _updateNotice();
      unawaited(_send());
    } else if (!_lost && _refresh == null) {
      _refresh = Timer(const Duration(milliseconds: 350), () {
        _refresh = null;
        unawaited(_send());
      });
    }
  }

  Future<void> _send() async {
    final generation = _generation;
    try {
      if (!_enabled) {
        await _channel.invokeMethod<void>('stop');
        return;
      }
      await _channel.invokeMethod<void>('update', {
        'session': generation.toString(),
        'title': _active.length == 1 ? _active.single.book.title : '',
        'running': _running,
        'paused': _active.length - _running,
        'completed': _active.fold<int>(0, (n, t) => n + t.value.completed),
        'total': _active.fold<int>(0, (n, t) => n + t.value.total),
      });
    } on PlatformException catch (error) {
      if (generation == _generation && _enabled) {
        _lost = true;
        _updateNotice();
      }
      AppLog.w('cache', '书源后台缓存服务未就绪', error: error);
    } on MissingPluginException {
      if (generation == _generation && _enabled) {
        _lost = true;
        _updateNotice();
      }
    }
  }

  Future<void> _onCall(MethodCall call) async {
    if (call.method != 'action' || call.arguments is! Map) return;
    final args = call.arguments as Map;
    if (!_enabled || args['session'] != _generation.toString()) return;
    // Each operation synchronously notifies the queue. Keep the original
    // instances so a replacement job cannot be cancelled by an old button.
    final targets = _active;
    final action = args['action'];
    _handlingAction = true;
    try {
      if (action == 'timeout') {
        _enabled = false;
        _refresh?.cancel();
        _refresh = null;
        _active = const [];
        _running = 0;
        _generation++;
      }
      for (final task in targets) {
        final id = task.book.id;
        if (!identical(WholeBookDownload.taskForBook(id), task)) continue;
        switch (action) {
          case 'timeout':
          case 'pause':
            WholeBookDownload.pause(id);
          case 'resume':
            unawaited(WholeBookDownload.resume(id));
          case 'cancel':
            unawaited(WholeBookDownload.cancel(id));
        }
      }
    } finally {
      _handlingAction = false;
      _changed();
    }
  }
}
