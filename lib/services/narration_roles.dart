import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'narration_sentence.dart';
import 'narration_delivery.dart';

typedef DialogueLine = ({int start, int end, String suggested});

/// 使用朗读队列相同的 UTF-16 坐标。人名只是标注，不拼进朗读正文。
class NarrationRoles {
  NarrationRoles(this.bookId, this.chapterId, this.text, this.engine)
    : lines = _dialogues(text);

  final String bookId, chapterId, text;
  final String? engine;
  final List<DialogueLine> lines;
  bool enabled = false;
  final voices = <String, String>{};
  final deliveries = <String, RoleDelivery>{};
  bool balance = false;
  String roleFor(int? line) => line == null ? narrator : speaker(line);
  RoleDelivery? deliveryFor(String name) =>
      deliveries[name] ?? (name == narrator ? null : deliveries[fallback]);
  final manual = <int, String>{};
  final inferred = <int, String>{};
  static const nameLimit = 24;
  static const fallback = '对话';
  static const narrator = '旁白';

  static final _quote = RegExp(r'“[^”\n]+”|「[^」\n]+」|『[^』\n]+』|"[^"\n]+"');
  static final _speaker = RegExp(
    r'(?:^|[。？！\n，：；])\s*([\u4e00-\u9fff]{2,4}?)(?:轻声|低声|笑着|冷冷地|大声)?(?:说道|问道|答道|喊道|笑道|道|说|问|答)[：:，,]?\s*$',
  );

  static List<DialogueLine> _dialogues(String text) {
    final lines = <DialogueLine>[];
    for (final m in _quote.allMatches(text)) {
      final before = text.substring((m.start - 32).clamp(0, m.start), m.start);
      final name = _speaker.firstMatch(before)?.group(1) ?? fallback;
      var cursor = m.start;
      while (cursor < m.end) {
        final range = nextSentenceRange(
          text,
          cursor,
          maxLength: (m.end - cursor).clamp(2, 300),
        );
        if (range == null || range.start >= m.end) break;
        final end = range.end.clamp(range.start + 1, m.end);
        lines.add((start: range.start, end: end, suggested: name));
        cursor = end;
      }
    }
    return lines;
  }

  final aliases = <String, String>{};
  final profiles = <String, String>{};
  final remembered = <String>{};
  String get _profileKey => 'tts_profiles_v1_$bookId';
  String canonical(String name) => aliases[name] ?? name;
  String speaker(int i) =>
      canonical(manual[i] ?? inferred[i] ?? lines[i].suggested);

  void setIdentity(String name, String aliasText, String profile) {
    profile = profile.trim();
    if (profile.isNotEmpty && !_validProfile(profile)) {
      throw const FormatException('音色标签过长');
    }
    final list = aliasText
        .split(RegExp(r'[,，、\s]+'))
        .where((s) => s.isNotEmpty)
        .toSet();
    if (name.characters.length > nameLimit ||
        aliases.containsKey(name) ||
        list.any(
          (a) =>
              a == name ||
              a.characters.length > nameLimit ||
              a == fallback ||
              a == narrator ||
              aliases.containsValue(a) ||
              aliases[a] != null && aliases[a] != name,
        )) {
      throw const FormatException('别名重复或存在循环');
    }
    aliases.removeWhere((_, target) => target == name);
    for (final a in list) {
      aliases[a] = name;
      final style = deliveries.remove(a);
      if (style != null) deliveries.putIfAbsent(name, () => style);
      final old = voices.remove(a);
      if (old != null) voices.putIfAbsent(name, () => old);
      profiles.remove(a);
    }
    if (profile.isEmpty) {
      profiles.remove(name);
    } else {
      profiles[name] = profile;
    }
  }

  int autoAssign(Map<String, String> options) {
    var changed = 0;
    for (final name in cast.where((n) => n != fallback)) {
      if (voices.containsKey(name)) continue;
      final tag = profiles[name] ?? name;
      final gender = RegExp('女|姑娘|小姐|婆婆').hasMatch(tag)
          ? '女'
          : RegExp('男|公子|老爷|大叔').hasMatch(tag)
          ? '男'
          : '';
      final age = RegExp('童|孩').hasMatch(tag)
          ? '童'
          : RegExp('老|爷爷|婆婆').hasMatch(tag)
          ? '老'
          : RegExp('青|少').hasMatch(tag)
          ? '青'
          : '';
      if (gender.isEmpty && age.isEmpty) continue;
      int best = 0;
      String? choice;
      for (final v in options.entries) {
        final label = v.value.toLowerCase();
        final female = RegExp(r'女|female|woman').hasMatch(label);
        final male = !female && RegExp(r'男|male|man\b').hasMatch(label);
        if (gender == '男' && female || gender == '女' && male) continue;
        final matched =
            age.isNotEmpty &&
            (age == '童'
                    ? RegExp('童|孩|child')
                    : age == '老'
                    ? RegExp('老|elder|senior')
                    : RegExp('青|少|young'))
                .hasMatch(label);
        final score =
            (matched ? 4 : 0) +
            (gender == '男' && male || gender == '女' && female ? 3 : 0);
        if (score > best) {
          best = score;
          choice = v.key;
        }
      }
      if (choice != null) {
        voices[name] = choice;
        changed++;
      }
    }
    return changed;
  }

  Map<String, Object> get _identity => {
    'aliases': aliases,
    'deliveries': deliveries,
    'balance': balance,
    'profiles': profiles,
    'names': cast.where((n) => n != fallback).take(300).toList(),
  };
  String exportCast() =>
      jsonEncode({'version': 1, ..._identity, 'voices': voices});
  void importCast(String input, Set<String> available) {
    if (input.length > 64000) throw const FormatException();
    final data = jsonDecode(input);
    if (data is! Map || data['version'] != 1 || data['voices'] is! Map) {
      throw const FormatException();
    }
    final candidate = NarrationRoles(bookId, chapterId, '', engine);
    candidate._readIdentity(data);
    for (final e in (data['voices'] as Map).entries) {
      if (e.key is! String ||
          (e.key as String).trim().isEmpty ||
          (e.key as String).characters.length > nameLimit ||
          e.value is! String) {
        throw const FormatException();
      }
      if (available.contains(e.value)) candidate.voices[e.key] = e.value;
    }
    candidate._normalizeVoices();
    aliases
      ..clear()
      ..addAll(candidate.aliases);
    profiles
      ..clear()
      ..addAll(candidate.profiles);
    remembered
      ..clear()
      ..addAll(candidate.remembered);
    deliveries
      ..clear()
      ..addAll(candidate.deliveries);
    balance = candidate.balance;
    voices
      ..clear()
      ..addAll(candidate.voices);
  }

  // Aliases are shared by all engines. A direct assignment takes precedence
  // over an old assignment saved under an alias by another engine.
  void _normalizeVoices() {
    for (final entry in aliases.entries) {
      final voice = voices.remove(entry.key);
      if (voice != null) voices.putIfAbsent(entry.value, () => voice);
    }
  }

  static bool _validProfile(Object? value) =>
      value is String &&
      value.trim().isNotEmpty &&
      value.characters.length <= 24;

  void _readIdentity(dynamic data, {bool strict = true}) {
    bool valid(dynamic v) =>
        v is String &&
        v.trim().isNotEmpty &&
        v.characters.length <= nameLimit &&
        v != fallback &&
        v != narrator;
    if (data is! Map ||
        data['names'] is! List ||
        data['aliases'] is! Map ||
        data['profiles'] is! Map) {
      throw const FormatException();
    }
    balance = data['balance'] == true;
    final styles = data['deliveries'];
    if (styles is Map) {
      for (final entry in styles.entries.take(302)) {
        if ((valid(entry.key) ||
                entry.key == narrator ||
                entry.key == fallback) &&
            entry.value is Map) {
          deliveries[entry.key] = RoleDelivery.read(entry.value);
        }
      }
    }
    for (final name in data['names']) {
      if (!valid(name)) {
        if (strict) throw const FormatException();
        continue;
      }
      remembered.add(name);
    }
    for (final entry in (data['aliases'] as Map).entries) {
      if (!valid(entry.key) ||
          !valid(entry.value) ||
          data['aliases'].containsKey(entry.value)) {
        if (strict) throw const FormatException();
        continue;
      }
      aliases[entry.key] = entry.value;
    }
    for (final entry in (data['profiles'] as Map).entries) {
      if (!valid(entry.key) || !_validProfile(entry.value)) {
        if (strict) throw const FormatException();
        continue;
      }
      profiles[entry.key] = entry.value;
    }
  }

  Set<String> get cast => <String>{
    fallback,
    for (var i = 0; i < lines.length; i++) speaker(i),
    ...voices.keys,
    ...deliveries.keys,
    ...aliases.values,
    ...profiles.keys,
    for (final name in remembered) canonical(name),
  }..remove(narrator);

  List<int> relatedLines(int i) {
    final source = speaker(i);
    if (source == fallback || source == narrator) return [i];
    return [
      for (var j = 0; j < lines.length; j++)
        if (j == i || (!manual.containsKey(j) && speaker(j) == source)) j,
    ];
  }

  String? inheritedVoice(String name) => switch (name) {
    narrator => null,
    fallback => voices[narrator],
    _ => voices[fallback] ?? voices[narrator],
  };

  static String inheritLabel(String name) => switch (name) {
    narrator => '跟随朗读音色',
    fallback => '跟随旁白',
    _ => '跟随默认对话',
  };

  /// 找到当前或下一个对白，把旁白和台词切开，暂停后从句中恢复也能匹配。
  ({int end, String? voice, int? line}) segment(int start, int end) {
    if (!enabled) return (end: end, voice: null, line: null);
    var lo = 0, hi = lines.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (lines[mid].end <= start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == lines.length) {
      return (end: end, voice: voices[narrator], line: null);
    }
    final line = lines[lo];
    if (start < line.start) {
      return (
        end: end.clamp(start + 1, line.start),
        voice: voices[narrator],
        line: null,
      );
    }
    final name = speaker(lo);
    return (
      line: lo,
      end: end.clamp(start + 1, line.end),
      voice: voices[name] ?? inheritedVoice(name),
    );
  }

  String get _bookKey => 'tts_roles_v1_$bookId';
  String get _voiceKey => 'tts_cast_v1_${jsonEncode([bookId, engine])}';
  String _linesFor(String id, String body) =>
      'tts_lines_v1_${sha256.convert(utf8.encode(jsonEncode([bookId, id, body])))}';
  String get _lineKey => _linesFor(chapterId, text);

  Future<void> load({
    String? originalId,
    String? originalText,
    int originalOffset = 0,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(_bookKey) ?? false;
      final cast = jsonDecode(prefs.getString(_voiceKey) ?? '{}');
      if (cast is Map) voices.addAll(cast.cast<String, String>());
      final savedIdentity = prefs.getString(_profileKey);
      if (savedIdentity != null) {
        try {
          _readIdentity(jsonDecode(savedIdentity), strict: false);
          _normalizeVoices();
        } on FormatException {
          // A malformed profile must not disable per-line corrections.
          aliases.clear();
          profiles.clear();
          remembered.clear();
        }
      }
      var raw = prefs.getString(_lineKey);
      Map<int, int>? remap;
      // Before EPUB splitting, manual edits were keyed by the whole file.
      // Inherit only exact matching ranges until this chapter has its own edits.
      if (raw == null && originalId != null && originalText != null) {
        raw = prefs.getString(_linesFor(originalId, originalText));
        if (raw != null && originalText != text) {
          final local = {
            for (final (i, line) in lines.indexed)
              (originalOffset + line.start, originalOffset + line.end): i,
          };
          remap = {};
          for (final (i, line) in _dialogues(originalText).indexed) {
            final index = local[(line.start, line.end)];
            if (index != null) remap[i] = index;
          }
        }
      }
      final saved = jsonDecode(raw ?? '{}');
      if (saved is! Map) return;
      for (final key in ['manual', 'inferred']) {
        final map = saved[key];
        if (map is! Map) continue;
        for (final entry in map.entries) {
          final old = int.tryParse(entry.key.toString());
          final i = remap == null ? old : remap[old];
          if (i != null &&
              i >= 0 &&
              i < lines.length &&
              entry.value is String) {
            (key == 'manual' ? manual : inferred)[i] = entry.value as String;
          }
        }
      }
    } catch (_) {
      // 可选配置损坏不应阻止系统朗读。
      enabled = false;
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    final data = jsonEncode({
      'manual': manual.map((i, name) => MapEntry('$i', name)),
      'inferred': inferred.map((i, name) => MapEntry('$i', name)),
    });
    if (!await prefs.setString(_profileKey, jsonEncode(_identity)) ||
        !await prefs.setString(_voiceKey, jsonEncode(voices)) ||
        !await prefs.setString(_lineKey, data) ||
        !await prefs.setBool(_bookKey, enabled)) {
      throw StateError('角色配置保存失败');
    }
  }

  NarrationRoles draft() => NarrationRoles(bookId, chapterId, text, engine)
    ..enabled = enabled
    ..balance = balance
    ..deliveries.addAll(deliveries)
    ..voices.addAll(voices)
    ..remembered.addAll(remembered)
    ..profiles.addAll(profiles)
    ..aliases.addAll(aliases)
    ..manual.addAll(manual)
    ..inferred.addAll(inferred);

  Map<String, String> get speakerHints => {
    ...Map.fromEntries(aliases.entries.take(40)),
    for (final name in cast.where((n) => n != fallback).take(40))
      name: canonical(name),
  };

  Map<int, String> get contexts {
    final result = <int, String>{};
    for (var i = 0; i < lines.length && result.length < 60; i++) {
      if (manual.containsKey(i) || inferred.containsKey(i)) continue;
      final line = lines[i];
      final before = text
          .substring((line.start - 50).clamp(0, line.start), line.start)
          .runes
          .toList()
          .reversed
          .take(24)
          .toList()
          .reversed;
      final phrase = text.substring(line.start, line.end).runes.take(100);
      final after = text.substring(line.end).runes.take(16);
      result[i] = jsonEncode({
        '上文': String.fromCharCodes(before),
        '台词': String.fromCharCodes(phrase),
        '下文': String.fromCharCodes(after),
      });
    }
    return result;
  }
}
