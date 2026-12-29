import 'dart:async';
import 'dart:convert';

import '../models/media_item.dart';
import 'api_client.dart';
import 'native_player.dart';

class EpisodeVariant {
  final String name;
  final String url;
  final String keyHex;

  /// Raw decoded height. It is metadata, not the quality tier for portrait
  /// video (for example, a 720P portrait stream is usually 720x1280).
  final int height;

  /// Quality tier expressed as the decoded short edge. Zero means unknown.
  final int qualityHeight;
  final int bitrateBps;
  final int sizeBytes;
  final List<String> backupUrls;

  /// 旧播放接口可能只返回档名或画面高度。下载仍以明确的短边为准。
  int? get playbackQualityHeight {
    if (qualityHeight > 0) return qualityHeight;
    return legacyDramaQualityHeight(rawHeight: height, variantName: name) ??
        (height == 540 || height == 360 ? height : null);
  }

  String get qualityLabel => bitrateBps > 0
      ? '$name · ${(bitrateBps / 1000000).toStringAsFixed(2)} Mbps'
      : name;

  String downloadLabel(Duration duration) {
    final bytes = sizeBytes > 0
        ? sizeBytes
        : bitrateBps > 0 && duration > Duration.zero
        ? (bitrateBps / 8 * duration.inMilliseconds / 1000).round()
        : 0;
    if (bytes <= 0) return name;
    final size = bytes >= 1000000
        ? '${(bytes / 1000000).toStringAsFixed(1)} MB'
        : '${(bytes / 1000).ceil()} KB';
    return '$name · 本集${sizeBytes > 0 ? '' : '约'}$size';
  }

  EpisodeVariant _route(String alternate) => EpisodeVariant(
    name: name,
    url: alternate,
    keyHex: keyHex,
    height: height,
    qualityHeight: qualityHeight,
    bitrateBps: bitrateBps,
    sizeBytes: sizeBytes,
    backupUrls: backupUrls
        .where((item) => item != alternate)
        .toList(growable: false),
  );

  const EpisodeVariant({
    required this.name,
    required this.url,
    required this.keyHex,
    required this.height,
    this.qualityHeight = 0,
    this.bitrateBps = 0,
    this.sizeBytes = 0,
    this.backupUrls = const [],
  });
}

class EpisodeSource {
  final String url;
  final String keyHex;

  /// All playable renditions of this episode, best-quality first
  /// (official panel lists resolutions high→low). Empty when the upstream
  /// only offered one stream — the quality row is hidden then.
  final List<EpisodeVariant> variants;

  /// 服务端分集方向（官方 `VideoInfo.vertical`），随取流响应下发。
  /// `null` = 该响应没有这个字段（旧后端、离线缓存）；播放页把 null 与
  /// false 一样当作「不竖屏」，保留「全屏观看」。
  final bool? vertical;

  /// Backend request sequence used to correlate the Rust source trace.
  final String? sourceTraceId;

  /// 这一档的流编码,由 Rust 核心标注(issue #466)。`''` = 正常可解码;
  /// `bytevc2` = 只有自带转码器的客户端能播(核心只在请求带 `transcode=1`
  /// 时才可能回这个值)。判定与转码见 `bytevc2_transcode.dart`。
  final String codec;

  const EpisodeSource(
    this.url, [
    this.keyHex = '',
    this.variants = const [],
    this.vertical,
    this.sourceTraceId,
    this.codec = '',
  ]);

  EpisodeSource withVariant(EpisodeVariant variant) => EpisodeSource(
    variant.url,
    variant.keyHex,
    variants,
    vertical,
    sourceTraceId,
    codec,
  );

  // Only a native transport error can consume a same-rendition alternative.
  // Keep the existing retry budget. Never mix a URL with another tier's key.
  EpisodeSource? backupFor(Object failure) {
    if (failure is! NativePlaybackException ||
        failure.isVideoDecoderError ||
        !url.startsWith('https://')) {
      return null;
    }
    final status = failure.httpStatusCode;
    final transient = status != null && status >= 400
        ? status == 408 || status >= 500 && status < 600
        : failure.errorCode == 2001 || failure.errorCode == 2002;
    if (!transient) return null;
    final tier = variants
        .where((v) => v.url == url && v.keyHex == keyHex)
        .firstOrNull;
    if (tier == null) return null;
    for (final candidate in tier.backupUrls) {
      final uri = Uri.tryParse(candidate);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.port != 443 ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment ||
          variants.any((v) => Uri.tryParse(v.url) == uri)) {
        continue;
      }
      return EpisodeSource(
        candidate,
        keyHex,
        [
          for (final v in variants)
            identical(tier, v) ? tier._route(candidate) : v,
        ],
        vertical,
        sourceTraceId,
        codec,
      );
    }
    return null;
  }

  factory EpisodeSource.fromResponse(Map<String, dynamic> response) {
    final data = response['data'] is Map
        ? Map<String, dynamic>.from(response['data'] as Map)
        : response;
    var rawUrl = (data['video_url'] ?? data['main_url'] ?? '')
        .toString()
        .trim();
    if (rawUrl.isEmpty) rawUrl = _extractVideoUrl(response);
    if (rawUrl.isEmpty) throw ApiException('获取播放地址失败');
    final url = ApiClient.instance.absoluteUrl(rawUrl);
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw ApiException('获取播放地址失败');
    }
    final variants = <EpisodeVariant>[];
    final rawVariants = data['variants'];
    if (rawVariants is List) {
      for (final row in rawVariants) {
        if (row is! Map) continue;
        final name = '${row['name']}'.trim();
        final raw = '${row['url'] ?? ''}'.trim();
        final key = '${row['key_hex'] ?? ''}'.trim();
        if (name.isEmpty || raw.isEmpty) continue;
        final vUrl = ApiClient.instance.absoluteUrl(raw);
        final vUri = Uri.tryParse(vUrl);
        if (vUri == null ||
            (vUri.scheme != 'http' && vUri.scheme != 'https') ||
            vUri.host.isEmpty) {
          continue;
        }
        int metric(String key, int limit) {
          final n = int.tryParse('${row[key]}') ?? 0;
          return n > 0 && n <= limit ? n : 0;
        }

        final backups = row['backup_urls'];
        final parsedQuality = int.tryParse('${row['quality_height'] ?? ''}');
        variants.add(
          EpisodeVariant(
            name: name,
            url: vUrl,
            bitrateBps: metric('bitrate_bps', 1000000000),
            sizeBytes: metric('size_bytes', 1000000000000),
            backupUrls: backups is List
                ? backups
                      .whereType<String>()
                      .where((s) => s != vUrl)
                      .take(2)
                      .toSet()
                      .toList()
                : const [],
            keyHex: key,
            height: int.tryParse('${row['height'] ?? ''}') ?? 0,
            qualityHeight: parsedQuality != null && parsedQuality > 0
                ? parsedQuality
                : 0,
          ),
        );
      }
    }
    final traceId =
        '${response['source_trace_id'] ?? data['source_trace_id'] ?? ''}'
            .trim();
    return EpisodeSource(
      url,
      (data['key_hex'] ?? '').toString().trim(),
      variants,
      _verticalOf(data['vertical'] ?? response['vertical']),
      traceId.isEmpty ? null : traceId,
      '${data['codec'] ?? response['codec'] ?? ''}'.trim(),
    );
  }
}

final _qualityName = RegExp(r'(4K|2K|\d{3,4}P)', caseSensitive: false);

/// Best-effort recovery for records written before `qualityHeight` existed.
/// Portrait dimensions and encoded names are safe to map; ambiguous raw
/// heights remain unknown.
int? legacyDramaQualityHeight({
  required int rawHeight,
  required String variantName,
}) {
  final match = _qualityName.firstMatch(variantName.trim());
  if (match != null) {
    final token = match.group(1)!.toUpperCase();
    if (token == '2K') return 1440;
    if (token == '4K') return 2160;
    final parsed = int.tryParse(token.substring(0, token.length - 1));
    if (parsed != null && parsed > 0) return parsed;
  }
  return switch (rawHeight) {
    1920 => 1080,
    1280 => 720,
    960 => 540,
    854 => 480,
    640 => 360,
    1080 || 720 || 480 => rawHeight,
    _ => null,
  };
}

/// 按短边选上限内最高档。全部超出时取最低档，未知时由调用方决定。
EpisodeVariant? pickDramaVariant(
  List<EpisodeVariant> variants, {
  int? maxHeight,
  bool inferLegacy = false,
}) {
  EpisodeVariant? best;
  EpisodeVariant? lowest;
  var bestHeight = 0;
  var lowestHeight = 0;
  for (final variant in variants) {
    final height = inferLegacy
        ? variant.playbackQualityHeight
        : variant.qualityHeight;
    if (height == null || height <= 0) continue;
    if (lowest == null || height < lowestHeight) {
      lowest = variant;
      lowestHeight = height;
    }
    if ((maxHeight == null || height <= maxHeight) && height > bestHeight) {
      best = variant;
      bestHeight = height;
    }
  }
  return best ?? lowest;
}

/// The rendition to try after [failed] could not start: the next lower one
/// with a different stream, else the next higher one. Null when [failed] is
/// not listed or no other stream exists.
EpisodeVariant? fallbackVariant(List<EpisodeVariant> variants, String failed) {
  final index = variants.indexWhere((variant) => variant.name == failed);
  if (index < 0) return null;
  final url = variants[index].url;
  for (final variant in variants.skip(index + 1)) {
    if (variant.url != url) return variant;
  }
  for (final variant in variants.take(index).toList().reversed) {
    if (variant.url != url) return variant;
  }
  return null;
}

/// One startup attempt only. The player knows which URL it opened, including
/// remembered tiers. Never forward that signed URL to the core or another load.
class DecoderRetry {
  DecoderRetry(this.error, EpisodeSource? failed, [DecoderRetry? previous])
    : requestCompatibility = previous == null,
      _failed = {...?previous?._failed, if (failed != null) failed.url};

  final Object error;
  final bool requestCompatibility;
  final Set<String> _failed;

  EpisodeSource select(EpisodeSource source) {
    if (!_failed.contains(source.url)) return source;
    // An older core can ignore codec_fallback. A normal refresh on the
    // second retry can also contain both already attempted streams.
    for (final tier in source.variants) {
      if (!_failed.contains(tier.url)) return source.withVariant(tier);
    }
    // Preserve the actual failure instead of fabricating a codec verdict.
    throw error;
  }
}

/// Lenient `vertical` decoding for the backend response.
bool? _verticalOf(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final text = value.trim().toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0') return false;
  }
  return null;
}

enum EpisodeSourceOrigin {
  network,
  cacheHit,
  pending,
  prefetchHit,
  prefetchPending,
}

class EpisodeSourceRequest {
  final Future<EpisodeSource> future;
  final EpisodeSourceOrigin origin;

  const EpisodeSourceRequest(this.future, this.origin);
}

/// Page-local address metadata only. Never creates a player or downloads video.
/// Completed entries are bounded; outstanding demand requests remain joinable
/// until they finish, even if a quick swipe temporarily leaves their episode.
class EpisodeSourceCache {
  static const timeToLive = Duration(minutes: 2);
  final int capacity;

  /// [prefetch] is true only for speculative work started by [prefetch]; the
  /// loader forwards it so the fetch can carry an explicit local purpose.
  final Future<EpisodeSource> Function(
    Chapter chapter, {
    required bool prefetch,
  })
  _loader;
  final Future<EpisodeSource> Function(Chapter)? _codecFallbackLoader;
  final Duration Function() _now;
  final _ready = <String, _SourceEntry>{};
  final _pending = <String, _SourceEntry>{};
  Set<String>? _retained;
  Future<EpisodeSource?>? _prefetching;
  bool _disposed = false;

  EpisodeSourceCache({
    required this._loader,
    this.capacity = 2,
    this._codecFallbackLoader,
    Duration Function()? now,
  }) : assert(capacity > 0),
       _now = now ?? _monotonicClock();

  void retainOnly(Set<String> ids) {
    _retained = Set.of(ids);
    _ready.removeWhere((id, _) => !ids.contains(id));
  }

  EpisodeSourceRequest request(
    Chapter chapter, {
    bool refresh = false,
    bool codecFallback = false,
    DecoderRetry? decoderRetry,
  }) => _request(
    chapter,
    refresh: refresh || codecFallback || decoderRetry != null,
    decoderRetry: decoderRetry,
    prefetch: false,
    codecFallback:
        codecFallback || (decoderRetry?.requestCompatibility ?? false),
  );

  EpisodeSourceRequest _request(
    Chapter chapter, {
    bool refresh = false,
    bool codecFallback = false,
    DecoderRetry? decoderRetry,
    required bool prefetch,
  }) {
    if (_disposed) throw StateError('Episode source cache is disposed');
    final id = chapter.itemId;
    if (refresh) invalidate(id);
    _ready.removeWhere((_, entry) => !_fresh(entry));
    final ready = _ready.remove(id);
    if (ready != null) {
      _ready[id] = ready;
      return EpisodeSourceRequest(
        ready.future,
        ready.prefetched
            ? EpisodeSourceOrigin.prefetchHit
            : EpisodeSourceOrigin.cacheHit,
      );
    }
    final pending = _pending[id];
    if (pending != null && _fresh(pending)) {
      return EpisodeSourceRequest(
        pending.future,
        pending.prefetched
            ? EpisodeSourceOrigin.prefetchPending
            : EpisodeSourceOrigin.pending,
      );
    }
    final entry = _SourceEntry(_now(), prefetch);
    _pending[id] = entry;
    final swap = codecFallback ? _codecFallbackLoader : null;
    final load = Future.sync(
      () => swap != null ? swap(chapter) : _loader(chapter, prefetch: prefetch),
    );
    // Resolve duplicates before publishing the cache entry. A stale prefetch
    // still cannot overwrite the replacement because identity is checked below.
    final selected = decoderRetry == null
        ? load
        : load.then(decoderRetry.select);
    entry.future = selected.then(
      (source) {
        if (!_disposed && identical(_pending[id], entry)) {
          _pending.remove(id);
          if (_fresh(entry) && (_retained?.contains(id) ?? true)) {
            _ready[id] = entry;
            while (_ready.length > capacity) {
              _ready.remove(_ready.keys.first);
            }
          }
        }
        return source;
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_pending[id], entry)) _pending.remove(id);
        Error.throwWithStackTrace(error, stack);
      },
    );
    return EpisodeSourceRequest(entry.future, EpisodeSourceOrigin.network);
  }

  /// Only one speculative request may be in flight. A queued request checks
  /// the page's lifecycle/selection again before it is allowed to start.
  /// Speculative failures are silent and evicted so demand can retry normally.
  Future<EpisodeSource?> prefetch(
    Chapter chapter, {
    required bool Function() stillWanted,
  }) async {
    while (_prefetching != null) {
      await _prefetching;
      if (_disposed) return null;
    }
    if (_disposed || !stillWanted()) return null;
    final request = _request(chapter, prefetch: true);
    final pending = request.future.then<EpisodeSource?>(
      (source) => source,
      onError: (Object _) => null,
    );
    _prefetching = pending;
    final source = await pending;
    if (identical(_prefetching, pending)) _prefetching = null;
    return source;
  }

  bool _fresh(_SourceEntry entry) => _now() - entry.started < timeToLive;

  bool freshFor(String id, Duration remaining) {
    final entry = _ready[id];
    return entry != null && _now() - entry.started + remaining < timeToLive;
  }

  // 片尾续期不能取消前台已经发出的请求。
  void expireReady(String id) => _ready.remove(id);

  void invalidate(String id) {
    _ready.remove(id);
    // A late result from this request cannot replace a refreshed entry.
    _pending.remove(id);
  }

  void dispose() {
    _disposed = true;
    _ready.clear();
    _pending.clear();
    _retained = null;
  }
}

class _SourceEntry {
  final Duration started;
  final bool prefetched;
  late final Future<EpisodeSource> future;

  _SourceEntry(this.started, this.prefetched);
}

Duration Function() _monotonicClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}

// Compatibility with older backends without normalized stream metadata.
String _extractVideoUrl(Map<String, dynamic> payload) {
  String visit(dynamic value, [int depth = 0]) {
    if (depth > 7 || value == null) return '';
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.startsWith('http://') ||
          trimmed.startsWith('https://') ||
          trimmed.startsWith('/src/')) {
        return trimmed;
      }
      if (trimmed.startsWith('{')) {
        try {
          return visit(jsonDecode(trimmed), depth + 1);
        } catch (_) {
          return '';
        }
      }
      return '';
    }
    if (value is List) {
      for (final item in value.reversed) {
        final found = visit(item, depth + 1);
        if (found.isNotEmpty) return found;
      }
      return '';
    }
    if (value is Map) {
      for (final key in ['video_url', 'play_url', 'main_url', 'url']) {
        final found = visit(value[key], depth + 1);
        if (found.isNotEmpty) return found;
      }
      for (final key in [
        'data',
        'video_info',
        'video_list',
        'play_info_list',
        'video_model',
      ]) {
        final found = visit(value[key], depth + 1);
        if (found.isNotEmpty) return found;
      }
      for (final nested in value.values) {
        final found = visit(nested, depth + 1);
        if (found.isNotEmpty) return found;
      }
    }
    return '';
  }

  return visit(payload);
}
