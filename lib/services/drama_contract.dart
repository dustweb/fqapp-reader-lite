import '../models/series_detail.dart';

/// No request paths, dynamic map keys, body text or media URLs in diagnostics.
enum DramaEndpoint { video, detail, comments, danmaku, hotComments }

enum ApiFailure {
  malformed,
  limited,
  denied,
  missing,
  server,
  upstream,
  other;

  static ApiFailure classify(int? status, int? upstream) {
    final code = status ?? upstream;
    if (code == 429) return limited;
    if (code == 401 || code == 403) return denied;
    if (code == 404 || code == 410) return missing;
    if (status != null && status >= 500 && status < 600) return server;
    return upstream == null ? other : ApiFailure.upstream;
  }
}

/// Passive checks only. Preserve the model's tolerant handling of optional
/// fields and older payloads, even when a response no longer matches.
String? dramaDrift(
  DramaEndpoint endpoint,
  Map<String, dynamic> payload, {
  String requestedSeriesId = '',
}) {
  final code = payload['code'];
  if (code != null && code != 0 && code != 200) return null;
  final raw = payload['data'];
  String? check(Object? value, String path, bool valid) {
    if (valid) return null;
    final type = switch (value) {
      null => 'missing',
      List() => 'list',
      Map() => 'map',
      String() => 'string',
      num() => 'number',
      _ => 'other',
    };
    return '${endpoint.name} $path=$type';
  }

  if (endpoint == DramaEndpoint.video) {
    final row = raw is Map ? raw : payload;
    final url = row['video_url'] ?? row['main_url'];
    final variants = row['variants'];
    return check(url, 'video_url', url is String && url.trim().isNotEmpty) ??
        check(variants, 'variants', variants == null || variants is List);
  }
  if (raw is! Map) return check(raw, 'data', false);
  if (endpoint == DramaEndpoint.detail) {
    if (raw.isEmpty) return null;
    final video =
        seriesVideoData(raw, requestedSeriesId) ??
        (raw.containsKey('series_title') ? raw : raw['video_data']);
    if (video is! Map) return check(video, 'video_data', false);
    final cast = video['celebrities'];
    return check(
          video['series_title'],
          'series_title',
          video['series_title'] is String,
        ) ??
        check(cast, 'celebrities', cast == null || cast is List);
  }
  final list = raw['data_list'];
  final info = raw['common_list_info'];
  return check(list, 'data_list', list is List || raw.isEmpty) ??
      check(info, 'common_list_info', info == null || info is Map);
}
