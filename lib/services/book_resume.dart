import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import 'audio_history.dart';
import 'library_store.dart';
import 'reader_history.dart';

/// A view over the two histories, never a second write. Only the novel's
/// own catalogue can establish that a chapter exists in both modes.
class BookResume {
  final Map<String, dynamic>? reading;
  final Map<String, dynamic>? listening;
  final double? startFraction;
  final Duration? startPosition;

  const BookResume._(
    this.reading,
    this.listening, {
    this.startFraction,
    this.startPosition,
  });

  static Future<BookResume> load(
    ReaderStore store,
    String bookId,
    List<Chapter> chapters, {
    Set<String>? available,
  }) async {
    final reading = ReaderHistory(
      store,
    ).load(bookId).catchError((Object _) => null);
    // Source-scoped keys (e.g. shuqi:...) and local imports don't identify
    // a Fanqie listening session. Avoid looking up an unrelated player.
    if (bookId.isEmpty || bookId.contains(':')) {
      return BookResume._(await reading, null);
    }
    // Both loads wait for their own pending writes, including an audio save
    // that is still recording listening time as the player closes.
    final (book, audio) = await (
      reading,
      AudioHistory(store).load(bookId).catchError((Object _) => null),
    ).wait;
    final separate = BookResume._(book, audio);
    if (chapters.isEmpty) return separate;
    for (final entry in [book, audio]) {
      if (entry != null && historySource(entry) != ShelfIdentity.fanqie) {
        return separate;
      }
    }
    if (book != null && book['kind'] != 'book' && book['kind'] != 'audio') {
      return separate;
    }
    final readingTime = book?['kind'] == 'book' ? _time(book) : 0;
    final listeningTime = _time(audio);
    if (readingTime == listeningTime) return separate;
    final fromAudio = listeningTime > readingTime;
    final latest = fromAudio ? audio : book;
    final id = (latest?['chapterId'] ?? latest?['episodeId'])?.toString();
    if (latest == null || id == null || id.isEmpty) return separate;
    final index = chapters.indexWhere((c) => c.itemId == id);
    if (index < 0) return separate;

    if (fromAudio) {
      // An offline-only reader can still resume its own cached chapter.
      if (available != null && !available.contains(id)) return separate;
      final fraction = _ratio(
        latest['position'],
        latest['duration'] ?? latest['maxScroll'],
      );
      if (fraction == null) return separate;
      return BookResume._({
        'kind': 'book',
        'chapterId': id,
        'time': listeningTime,
        'chapterCount': chapters.length,
        'episode': index,
        'progress': (index + fraction) / chapters.length,
        'listeningFraction': fraction,
        'listeningParagraph': latest['listeningParagraph'],
        'listeningOffset': latest['listeningOffset'],
      }, audio);
    }

    final fraction = _readingFraction(latest);
    if (fraction == null) return separate;
    final ms = latest['readingStartMs'];
    final position = ms is int && ms >= 0 ? Duration(milliseconds: ms) : null;
    return BookResume._(
      book,
      {'kind': 'audio', 'chapterId': id},
      startFraction: position == null ? fraction : null,
      startPosition: position,
    );
  }

  static int _time(Map<String, dynamic>? entry) {
    final value = entry?['time'];
    return value is int && value > 0 ? value : 0;
  }

  static double? _ratio(dynamic offset, dynamic total) {
    if (offset is! num || !offset.isFinite || offset < 0) return null;
    if (offset == 0) return 0;
    if (total is! num || !total.isFinite || total <= 0) return null;
    return (offset / total).clamp(0.0, 1.0);
  }

  static double? _readingFraction(Map<String, dynamic> entry) {
    if (entry['sourceTextLength'] != null) {
      return _ratio(entry['textOffset'], entry['sourceTextLength']);
    }
    // Older snapshots use whole-book progress and the effective directory
    // order at the time of saving. Never use the current directory index here.
    final progress = entry['progress'];
    final count = entry['chapterCount'];
    final index = entry['episode'];
    if (progress is num &&
        progress.isFinite &&
        count is int &&
        index is int &&
        index >= 0 &&
        index < count) {
      final part = progress * count - index;
      if (part >= -1e-8 && part <= 1 + 1e-8) {
        return part.clamp(0.0, 1.0).toDouble();
      }
    }
    return _ratio(entry['position'], entry['maxScroll']);
  }
}
