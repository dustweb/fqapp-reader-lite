import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DramaRelease {
  const DramaRelease(
    this.id,
    this.title,
    this.date, {
    this.remind = false,
    this.kind = 'video',
    this.cover = '',
  });
  final String id;
  final String title;
  final DateTime date;
  final bool remind;
  final String kind;
  final String cover;
  DramaRelease withReminder(bool value) =>
      DramaRelease(id, title, date, remind: value, kind: kind, cover: cover);

  Map<String, dynamic> toJson() => {
    'series_id': id,
    'kind': kind,
    if (cover.isNotEmpty) 'cover': cover,
    'title': title,
    'publish_at': date.toUtc().toIso8601String(),
    'remind': remind,
  };

  static const _maxLength = 512000;

  static DateTime? _date(Object? value) {
    if (value == null) return null;
    final numeric = int.tryParse('$value');
    final millis = numeric != null && numeric > 0 && numeric < 10000000000
        ? numeric * 1000
        : numeric;
    final date = millis == null
        ? DateTime.tryParse('$value')?.toLocal()
        : millis >= 946684800000 && millis < 4102444800000
        ? DateTime.fromMillisecondsSinceEpoch(millis)
        : null;
    return date == null || date.year < 2000 || date.year >= 2100 ? null : date;
  }

  static List<DramaRelease> parse(
    String source, {
    bool restore = false,
    Map<String, DramaRelease> existing = const {},
  }) {
    if (source.length > _maxLength) throw const FormatException();
    final parsed = jsonDecode(source);
    final data = parsed is Map ? parsed['data'] ?? parsed : parsed;
    final rows = data is Map ? data['items'] ?? data['subscribe_items'] : data;
    if (rows is! List || rows.length > 500) throw const FormatException();
    final entries = <String, DramaRelease>{};
    for (final row in rows.whereType<Map>()) {
      final rawId = row['series_id'] ?? row['item_id'];
      if (rawId is! String && rawId is! int) continue;
      final id = '$rawId';
      final title = row['title'] ?? row['name'];
      if (!RegExp(r'^[1-9][0-9]{0,19}$').hasMatch(id) ||
          title is! String ||
          title.trim().isEmpty ||
          title.length > 120) {
        continue;
      }
      final date =
          _date(row['publish_at']) ??
          _date(row['schedule_publish_time']) ??
          _date(row['expected_publish_time']);
      if (date == null) continue;
      final type = int.tryParse("${row['content_type']}");
      final kind = switch (row['kind']) {
        'manju' => 'manju',
        'video' => 'video',
        _ => switch (type) {
          1004 || 1007 => 'manju',
          1 || 1002 => 'video',
          _ => entries[id]?.kind ?? existing[id]?.kind ?? 'video',
        },
      };
      entries[id] = DramaRelease(
        id,
        title.trim(),
        date,
        kind: kind,
        // Use artwork supplied by the series page. Imported schedules cannot
        // initiate image requests to arbitrary hosts.
        cover: restore && row['cover'] is String
            ? row['cover'] as String
            : existing[id]?.cover ?? '',
        remind: restore && row['remind'] == true,
      );
    }
    if (entries.isEmpty && (!restore || rows.isNotEmpty)) {
      throw const FormatException();
    }
    return entries.values.toList()..sort((a, b) => a.date.compareTo(b.date));
  }
}

/// Only explicitly imported schedules are persisted. A release date is not
/// evidence of playability. Reminders are acknowledged in the foreground.
class DramaCalendar extends ChangeNotifier {
  static final instance = DramaCalendar();
  static const _key = 'drama_release_calendar_v1';
  List<DramaRelease> _entries = const [];
  List<DramaRelease> get entries => List.unmodifiable(_entries);
  Future<void>? _loaded;
  Future<void> load() => _loaded ??= _read();
  Future<void> _read() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_key);
      if (saved != null) _entries = DramaRelease.parse(saved, restore: true);
      notifyListeners();
    } catch (_) {
      _loaded = null;
    }
  }

  Future<void> _queue = Future.value();
  Future<void> _change(List<DramaRelease> Function() update) {
    final result = _queue.then((_) async {
      await load();
      final next = update();
      final prefs = await SharedPreferences.getInstance();
      // Long signed poster URLs must not make a saved schedule unreadable.
      var encoded = jsonEncode(next);
      if (encoded.length > DramaRelease._maxLength) {
        encoded = jsonEncode([
          for (final e in next) e.toJson()..remove('cover'),
        ]);
        if (encoded.length > DramaRelease._maxLength) {
          throw const FormatException();
        }
      }
      if (!await prefs.setString(_key, encoded)) {
        throw StateError('保存失败');
      }
      _entries = next;
      notifyListeners();
    });
    _queue = result.catchError((Object _) {});
    return result;
  }

  Future<void> reserve(DramaRelease release) => _change(() {
    if (!release.date.isAfter(DateTime.now()) ||
        release.title.length > 120 ||
        !RegExp(r'^[1-9][0-9]{0,19}$').hasMatch(release.id)) {
      throw const FormatException();
    }
    final rows = {for (final entry in _entries) entry.id: entry};
    rows[release.id] = release.withReminder(true);
    if (rows.length > 500) throw const FormatException();
    return rows.values.toList()..sort((a, b) => a.date.compareTo(b.date));
  });
  Future<void> merge(String source) => _change(() {
    final rows = {for (final entry in _entries) entry.id: entry};
    for (final entry in DramaRelease.parse(source, existing: rows)) {
      rows[entry.id] = entry.withReminder(rows[entry.id]?.remind ?? false);
    }
    if (rows.length > 500) throw const FormatException();
    return rows.values.toList()..sort((a, b) => a.date.compareTo(b.date));
  });
  Future<void> toggle(String id) => _change(
    () => [
      for (final e in _entries) e.id == id ? e.withReminder(!e.remind) : e,
    ],
  );
  Future<void> remove(String id) => _change(
    () => [
      for (final e in _entries)
        if (e.id != id) e,
    ],
  );

  List<DramaRelease> due(DateTime now) => [
    for (final e in _entries)
      if (e.remind && !e.date.isAfter(now)) e,
  ];
  Future<void> acknowledge(List<DramaRelease> shown) => _change(
    () => [
      for (final e in _entries) shown.contains(e) ? e.withReminder(false) : e,
    ],
  );
}
