import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../models/media_item.dart';
import 'connectivity_status.dart';
import 'drama_cache_preferences.dart';
import 'episode_source_cache.dart';
import 'platform_channel.dart';
import 'quality_memory.dart';

typedef PreloadTarget = ({String series, Chapter episode, int startMs});
typedef PreloadResolver =
    Future<PreloadTarget?> Function(int offset, bool Function() stillWanted);

/// 一个播放页或一条推荐流只持有一个窗口。切换时保留窗口内可接管的媒体，
/// 旧任务即使晚返回也不能发起新的加载。地址仍走前台共用的去重缓存。
class DramaPreloader {
  DramaPreloader(this._sources) {
    _prefs.preload.addListener(_reconcile);
    _prefs.preloadWifiOnly.addListener(_reconcile);
    QualityMemory.preference.addListener(_qualityChanged);
    network.addListener(_reconcile);
    unawaited(_initialize());
  }

  /// 复用应用启动时注册的网络监听，避免每个播放会话重开平台事件流。
  static final network = ValueNotifier<List<ConnectivityResult>?>(null);
  static const _channel = AppMethodChannel('fqapp/native_player');
  static int _nextOwner = 0;
  final int owner = ++_nextOwner;
  final EpisodeSourceCache _sources;
  final _prefs = DramaCachePreferences.instance;
  List<ConnectivityResult>? _initialNetwork;
  bool _loaded = false;
  bool _disposed = false;
  bool _hasMedia = false;
  int _epoch = 0;
  Timer? _delay;
  PreloadResolver? _resolve;
  bool _started = false;
  bool _finished = false;
  bool _refreshed = false;
  int _interruptions = 0;

  ConnectivityView? get connectivity {
    final connections = network.value ?? _initialNetwork;
    return connections == null ? null : foldConnectivity(connections);
  }

  Future<void> _initialize() async {
    await _prefs.load();
    _loaded = true;
    _reconcile();
    // 冷启动时可能尚未收到首次网络事件。探测只做补充，不能阻塞
    // 后续网络事件，也不为已退出的页面保留超时计时器。
    if (network.value == null && !_disposed) {
      try {
        _initialNetwork = await Connectivity().checkConnectivity();
        _reconcile();
      } catch (_) {
        // 探测失败时沿用当前状态，等待后续网络事件。
      }
    }
  }

  void start(PreloadResolver resolve) {
    if (_disposed || _resolve != null) return;
    _resolve = resolve;
    _reconcile();
  }

  void _qualityChanged() {
    _cancel();
    _refreshed = false;
    _reconcile();
  }

  void _reconcile() {
    if (_disposed) return;
    final view = connectivity;
    if (!_loaded ||
        !_prefs.preload.value ||
        view == null ||
        !view.online ||
        (_prefs.preloadWifiOnly.value && view.metered)) {
      _cancel();
      return;
    }
    final resolve = _resolve;
    if (resolve == null || _started) return;
    _started = true;
    final epoch = _epoch;
    final delay = Duration(milliseconds: 750 << _interruptions);
    _delay = Timer(delay, () => _run(epoch, resolve));
  }

  /// 用播放页已有的进度心跳补一次即将失效的下一集，不轮询整个窗口。
  void refreshNext(String id, Duration remaining) {
    final resolve = _resolve;
    if (resolve == null ||
        !_finished ||
        _refreshed ||
        remaining <= Duration.zero ||
        remaining > const Duration(seconds: 30) ||
        _sources.freshFor(id, remaining * 2 + const Duration(seconds: 5))) {
      return;
    }
    _refreshed = true;
    _finished = false;
    unawaited(_run(_epoch, resolve, refresh: true));
  }

  Future<void> _run(
    int epoch,
    PreloadResolver resolve, {
    bool refresh = false,
  }) async {
    bool wanted() => !_disposed && epoch == _epoch;
    for (var offset = 1; offset <= (refresh ? 1 : 3) && wanted(); offset++) {
      try {
        final target = await resolve(offset, wanted);
        if (target == null || !wanted()) continue;
        if (refresh) _sources.expireReady(target.episode.itemId);
        final source = await _sources.prefetch(
          target.episode,
          stillWanted: wanted,
        );
        if (!wanted() ||
            source == null ||
            offset == 3 ||
            source.codec == 'bytevc2') {
          continue;
        }
        final variant = QualityMemory.select(target.series, source);
        final media = variant == null ? source : source.withVariant(variant);
        if (!media.url.startsWith('https://') &&
            !media.url.startsWith('http://')) {
          continue;
        }
        _hasMedia = true;
        await _channel.invokeMethod<void>('preloadDrama', {
          'owner': owner,
          'offset': offset,
          'itemId': target.episode.itemId,
          'series': target.series,
          'cdnUrl': media.url,
          'keyHex': media.keyHex,
          'startPositionMs': target.startMs,
        });
      } catch (_) {
        // 某一档不可用时仍可预取后续地址，前台按原有流程重试。
      }
    }
    if (wanted()) _finished = true;
  }

  /// 弱网卡顿只中止在途请求。已完成的片头不抢带宽，恢复时可继续复用。
  void buffering() {
    if (_resolve == null) return;
    _resolve = null;
    if (_finished) return;
    if (_delay?.isActive == false && _interruptions < 4) _interruptions++;
    _cancel(readyOnly: true);
  }

  /// 暂停当前调度。换页途中的暂停事件不能释放新一集即将接管的媒体。
  void suspend({bool preserveMedia = false}) {
    if (_resolve != null) stop(preserveMedia: preserveMedia);
  }

  void stop({bool preserveMedia = false, Iterable<String> keep = const []}) {
    _resolve = null;
    _interruptions = 0;
    _refreshed = false;
    _cancel(preserveMedia: preserveMedia, keep: keep);
  }

  void _cancel({
    bool preserveMedia = false,
    bool readyOnly = false,
    Iterable<String> keep = const [],
  }) {
    ++_epoch;
    _started = false;
    _finished = false;
    _delay?.cancel();
    _delay = null;
    if (!_hasMedia || preserveMedia) return;
    _hasMedia = readyOnly || keep.isNotEmpty;
    unawaited(
      _channel
          .invokeMethod<void>('retainDramaPreloads', {
            'owner': owner,
            'keep': keep.toList(),
            if (readyOnly) 'readyOnly': true,
          })
          .catchError((Object _) {}),
    );
  }

  void dispose() {
    _disposed = true;
    stop();
    network.removeListener(_reconcile);
    _prefs.preload.removeListener(_reconcile);
    _prefs.preloadWifiOnly.removeListener(_reconcile);
    QualityMemory.preference.removeListener(_qualityChanged);
  }
}
