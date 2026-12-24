import 'reading_stats.dart' show readingDayKey;

/// 随听书历史一起保存和删除。只在收到章末、定时到期事件时追加。
void mergeListeningHistory(Map<String, dynamic> entry, Object? previous) {
  final old = previous is Map && previous['kind'] == 'audio'
      ? previous
      : const {};
  final event = entry.remove('outroEvent');
  final undo = entry.remove('undoOutroEvent');
  final previousEvent = old['lastOutro'];
  var completed = old['heardChapterIds'];
  var stops = old['sleepStops'];
  // Undo only this skip, even when later playback writes have intervened.
  // A chapter that was already complete before this listen stays complete.
  if (undo is int && previousEvent is Map && previousEvent['id'] == undo) {
    if (completed is List && previousEvent['added'] is String) {
      completed = completed
          .where((id) => id != previousEvent['added'])
          .toList();
    }
    if (stops is List &&
        stops.any((s) => s is Map && s['outroEvent'] == undo)) {
      stops = [
        ...stops.whereType<Map>().where((s) => s['outroEvent'] != undo),
        if (previousEvent['displaced'] is Map) previousEvent['displaced'],
      ].take(10).toList();
    }
  } else if (previousEvent is Map) {
    entry['lastOutro'] = previousEvent;
  }
  if (event is int) {
    entry['lastOutro'] = {
      'id': event,
      if (completed is! List || !completed.contains(entry['chapterId']))
        'added': entry['chapterId'],
      if (entry['sleepStop'] is String && stops is List && stops.length >= 10)
        'displaced': stops[9],
    };
  }
  final started = entry.remove('sleepStartTime');
  if (started is int) {
    entry['lastSleepStart'] = {
      for (final k in ['chapterId', 'chapterTitle', 'toneId', 'position'])
        k: entry[k],
      'time': started,
    };
  } else if (old['lastSleepStart'] is Map) {
    entry['lastSleepStart'] = old['lastSleepStart'];
  }
  final prior = old['listeningPoints'];
  final points = prior is List ? prior.whereType<Map>().toList() : <Map>[];
  final before = entry.remove('seekFrom'), after = entry['position'];
  final changed =
      old['chapterId'] != entry['chapterId'] ||
      old['toneId'] != entry['toneId'];
  final paused = entry.remove('pausedHere') == true;
  if (paused ||
      changed ||
      (before is num && after is num && (before - after).abs() >= 20)) {
    final source = paused
        ? entry
        : changed
        ? old
        : {...entry, 'position': before};
    final pos = source['position'];
    if (pos is num &&
        pos.isFinite &&
        pos > 0 &&
        source['chapterId'] is String &&
        source['toneId'] is String) {
      points.removeWhere(
        (p) =>
            p['chapterId'] == source['chapterId'] &&
            p['toneId'] == source['toneId'] &&
            p['position'] is num &&
            (p['position'] - pos).abs() < 5,
      );
      points.insert(0, {
        for (final k in [
          'chapterId',
          'chapterTitle',
          'toneId',
          'position',
          'time',
        ])
          k: source[k],
        'label': paused
            ? '暂停'
            : changed
            ? '离开章节'
            : '跳转前',
      });
    }
  }
  if (points.isNotEmpty) entry['listeningPoints'] = points.take(10).toList();
  final chapter = entry['chapterId'];
  if (entry['completed'] == true && chapter is String && chapter.isNotEmpty) {
    entry['heardChapterIds'] = <String>{
      if (completed is List) ...completed.whereType<String>(),
      chapter,
    }.toList();
  } else if (completed is List) {
    entry['heardChapterIds'] = completed;
  }
  final timer = entry.remove('sleepStop');
  final stopTime = entry.remove('sleepStopTime');
  if (timer is String) {
    entry['sleepStops'] = <Map>[
      {
        if (event is int) 'outroEvent': event,
        // Position history can keep an older time when its position is unchanged.
        'time': stopTime is int ? stopTime : entry['time'],
        'label': timer,
        'chapter': entry['chapterTitle'],
        'position': entry['position'],
      },
      if (stops is List) ...stops.whereType<Map>().take(9),
    ];
  } else if (stops is List) {
    entry['sleepStops'] = stops;
  }
}

typedef ListeningStop = ({
  DateTime at,
  String title,
  String chapter,
  String label,
  int seconds,
});

class ListeningStats {
  ListeningStats({
    required List<Map<String, dynamic>> history,
    required Map<String, Map<String, double>> times,
    required Map<String, String> kinds,
    required DateTime today,
  }) {
    for (final book in history.where((e) => e['kind'] == 'audio')) {
      final title = book['title']?.toString() ?? '未命名听书';
      final ids = book['heardChapterIds'];
      final count = ids is List ? ids.whereType<String>().toSet().length : 0;
      completed += count;
      if (recent.length < 10) {
        recent.add((
          title: title,
          chapter: book['chapterTitle']?.toString() ?? '',
          count: count,
        ));
      }
      final records = book['sleepStops'];
      if (records is! List) continue;
      for (final record in records.whereType<Map>()) {
        final time = record['time'];
        if (time is! int || time <= 0 || time >= 8640000000000000) continue;
        final position = record['position'];
        stops.add((
          at: DateTime.fromMillisecondsSinceEpoch(time),
          title: title,
          chapter: record['chapter']?.toString() ?? '',
          label: record['label']?.toString() ?? '',
          seconds: position is num && position.isFinite
              ? position.clamp(0, 864000).floor()
              : 0,
        ));
      }
    }
    stops.sort((a, b) => b.at.compareTo(a.at));
    for (final entry in times.entries) {
      if (kinds[entry.key] != 'audio' &&
          !(kinds[entry.key] == null && entry.key.startsWith('audio:'))) {
        continue;
      }
      for (final day in entry.value.entries) {
        if (day.value.isFinite && day.value > 0) {
          seconds[day.key] = (seconds[day.key] ?? 0) + day.value;
        }
      }
    }
    for (var i = 6; i >= 0; i--) {
      final date = DateTime(today.year, today.month, today.day - i);
      week.add((
        date: date,
        seconds: (seconds[readingDayKey(date)] ?? 0).floor(),
      ));
    }
  }
  final seconds = <String, double>{};
  final week = <({DateTime date, int seconds})>[];
  final recent = <({String title, String chapter, int count})>[];
  final stops = <ListeningStop>[];
  int completed = 0;
  int get total => seconds.values.fold<double>(0, (a, b) => a + b).floor();
}
