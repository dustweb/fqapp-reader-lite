import 'series_detail.dart';

/// Bounded to this process. Never infer a celebrity account from a nickname.
class DramaCastIndex {
  static final session = DramaCastIndex();
  final _series = <String, SeriesDetail>{};
  static bool identifiable(CastMember actor) =>
      RegExp(r'^[1-9][0-9]*$').hasMatch(actor.id);

  void record(String id, SeriesDetail detail) {
    if (id.isEmpty ||
        detail.title.isEmpty ||
        detail.cast.isEmpty ||
        (detail.seriesId.isNotEmpty && detail.seriesId != id)) {
      return;
    }
    _series.remove(id);
    _series[id] = detail;
    if (_series.length > 200) _series.remove(_series.keys.first);
  }

  List<({String id, SeriesDetail detail, CastMember member})> works(
    CastMember actor,
  ) {
    if (!identifiable(actor)) return const [];
    final results = <({String id, SeriesDetail detail, CastMember member})>[];
    for (final entry in _series.entries) {
      final member = entry.value.cast
          .where((m) => m.id == actor.id)
          .firstOrNull;
      if (member != null) {
        results.add((id: entry.key, detail: entry.value, member: member));
      }
    }
    return results.reversed.toList();
  }

  List<({CastMember actor, int count})> get ranking {
    final people = <String, CastMember>{};
    final counts = <String, int>{};
    for (final detail in _series.values) {
      final seen = <String>{};
      for (final person in detail.cast) {
        if (!identifiable(person) ||
            person.actor.isEmpty ||
            !seen.add(person.id)) {
          continue;
        }
        people[person.id] = person;
        counts.update(person.id, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    return [
      for (final person in people.values)
        (actor: person, count: counts[person.id]!),
    ]..sort(
      (a, b) => a.count != b.count
          ? b.count.compareTo(a.count)
          : a.actor.id.compareTo(b.actor.id),
    );
  }
}

/// Per actor page. Give unseen works priority over failed lookups.
class DramaCastCandidates {
  final _checked = <String>{};
  final _attempted = <String>{};

  Future<void> check(
    Set<String> results,
    Future<Map<String, SeriesDetail>> Function(Iterable<String>) load,
  ) async {
    final pending = results.difference(_checked);
    final batch = [
      ...pending.difference(_attempted),
      ..._attempted.intersection(pending),
    ].take(5).toList();
    if (batch.isEmpty) return;
    _attempted.removeAll(batch);
    _attempted.addAll(batch);
    final found = await load(batch);
    _checked.addAll(found.keys);
    _attempted.removeAll(found.keys);
  }
}
