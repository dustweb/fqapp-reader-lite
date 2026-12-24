import 'dart:convert';

import 'package:hive_ce/hive.dart';

/// 时间点只对这本书、这一章、这个声音的音轨有效。
class AudioBookmark {
  const AudioBookmark({
    required this.bookId,
    required this.chapterId,
    required this.title,
    required this.toneId,
    required this.position,
    required this.createdAt,
    this.excerpt = '',
    this.note = '',
  });

  final String bookId, chapterId, title, toneId, excerpt, note;
  final Duration position;
  final int createdAt;

  String get key =>
      jsonEncode([bookId, chapterId, toneId, position.inMilliseconds]);

  Map<String, Object> toMap() => {
    'bookId': bookId,
    'chapterId': chapterId,
    'title': title,
    'toneId': toneId,
    'positionMs': position.inMilliseconds,
    'createdAt': createdAt,
    'excerpt': excerpt,
    'note': note,
  };

  static AudioBookmark fromMap(Map raw) => AudioBookmark(
    bookId: raw['bookId'] as String,
    chapterId: raw['chapterId'] as String,
    title: raw['title'] as String,
    toneId: raw['toneId'] as String,
    position: Duration(milliseconds: raw['positionMs'] as int),
    createdAt: raw['createdAt'] as int,
    excerpt: raw['excerpt'] as String,
    note: raw['note'] as String,
  );
}

/// 独立于可被覆盖的收听历史和以正文偏移定位的阅读书签。
class AudioBookmarkStore {
  static const boxName = 'audio_bookmarks_v1';
  static Future<Box<dynamic>> _box() => Hive.openBox<dynamic>(boxName);

  static Future<bool> add(AudioBookmark mark) async {
    final box = await _box();
    // 暂停时连续点击同一位置，不覆盖已经编辑过的备注。
    if (box.containsKey(mark.key)) return false;
    await box.put(mark.key, mark.toMap());
    return true;
  }

  static Future<List<AudioBookmark>> load(String bookId) async {
    final box = await _box();
    final marks = [
      for (final raw in box.values)
        if (raw is Map && raw['bookId'] == bookId) AudioBookmark.fromMap(raw),
    ];
    return marks..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  static Future<void> updateNote(AudioBookmark mark, String note) async {
    final box = await _box();
    if (!box.containsKey(mark.key)) return;
    await box.put(mark.key, {...mark.toMap(), 'note': note.trim()});
  }

  static Future<void> remove(AudioBookmark mark) async {
    final box = await _box();
    await box.delete(mark.key);
  }
}
