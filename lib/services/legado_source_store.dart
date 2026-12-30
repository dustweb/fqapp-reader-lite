import 'dart:convert';
import 'dart:io' show HttpDate, HttpException;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/legado_book_source.dart';

class LegadoImportOptions {
  const LegadoImportOptions({
    this.keepName = true,
    this.keepGroup = true,
    this.keepEnabled = true,
    this.group = '',
    this.appendGroup = false,
  });

  final bool keepName;
  final bool keepGroup;
  final bool keepEnabled;
  final String group;
  final bool appendGroup;
}

class LegadoImportRow {
  const LegadoImportRow(this.incoming, this.local);

  final LegadoBookSource incoming;
  final LegadoBookSource? local;
  bool get selectedByDefault =>
      local == null || incoming.lastUpdateTime > local!.lastUpdateTime;

  LegadoBookSource resolve(LegadoImportOptions options) {
    final previous = local;
    var source = incoming;
    if (previous != null) {
      source = incoming.copyWith(
        variantName: previous.variantName,
        importedName:
            options.keepName &&
                incoming.bookSourceName != previous.bookSourceName
            ? incoming.bookSourceName
            : null,
        bookSourceName: options.keepName ? previous.bookSourceName : null,
        enabled: options.keepEnabled ? previous.enabled : null,
        enabledExplore: options.keepEnabled ? previous.enabledExplore : null,
        bookSourceGroup: options.keepGroup ? previous.bookSourceGroup : null,
        customOrder: previous.customOrder,
      );
    }
    final groups = LegadoBookSource.splitGroups(options.group);
    if (groups.isEmpty) return source;
    return source.copyWith(
      bookSourceGroup: {
        if (options.appendGroup) ...source.groups,
        ...groups,
      }.join(','),
    );
  }
}

/// Persistent store for Legado JSON book sources plus per-source isolated
/// cookies, login headers, and custom variables.
///
/// Completely isolated from the host app's Fanqie account login state,
/// bookshelf, reading history, and chapter cache.
class LegadoSourceStore extends ChangeNotifier {
  LegadoSourceStore._();

  static final LegadoSourceStore instance = LegadoSourceStore._();

  static const _sourcesPrefsKey = 'fq_legado_book_sources_v1';
  static const _activeSourcePrefsKey = 'fq_legado_active_source_url_v1';
  static const _cookiesPrefsPrefix = 'fq_legado_cookies_v1_';
  static const _loginHeaderPrefsPrefix = 'fq_legado_login_header_v1_';
  static const _variablePrefsPrefix = 'fq_legado_variable_v1_';

  final List<LegadoBookSource> _sources = [];
  Map<String, LegadoBookSource>? _bookIndex;
  static final _bookIdPattern = RegExp(r'^legado:([0-9a-f]{12}):[0-9a-f]{16}$');
  final Map<String, LegadoSourceCheckResult> _checkResults = {};
  final Map<String, _SourceCookies> _cookieCache = {};
  final Map<String, int> _sessionVersions = {};
  final Map<String, String> _loginHeaderCache = {};
  final Map<String, String> _variableCache = {};

  String? _activeSourceUrl;
  bool _initialized = false;
  Future<void>? _initFuture;

  @visibleForTesting
  Future<SharedPreferences> Function()? preferencesProviderForTest;

  Future<SharedPreferences> _getPrefs() =>
      (preferencesProviderForTest ?? SharedPreferences.getInstance)();

  List<LegadoBookSource> get sources => List.unmodifiable(_sources);

  List<LegadoBookSource> get enabledSources =>
      _sources.where((s) => s.enabled).toList(growable: false);

  String? get activeSourceUrl => _activeSourceUrl;

  LegadoBookSource? get activeSource {
    final url = _activeSourceUrl;
    if (url == null || url.isEmpty) return null;
    for (final s in _sources) {
      if (s.sourceId == url && s.enabled) return s;
    }
    return null;
  }

  /// All distinct group names across imported sources, sorted alphabetically.
  List<String> get allGroups {
    final set = <String>{};
    for (final s in _sources) {
      set.addAll(s.groups);
    }
    final list = set.toList()..sort();
    return list;
  }

  LegadoSourceCheckResult? checkResultOf(String sourceUrl) =>
      _checkResults[sourceUrl];

  LegadoBookSource? findByUrl(String sourceUrl) {
    for (final s in _sources) {
      if (s.sourceId == sourceUrl) return s;
    }
    return null;
  }

  /// Resolve a shelf ID in the reader's hot path. Each source key is hashed
  /// once per snapshot, including disabled sources with cached chapters.
  LegadoBookSource? findForBook(String bookId) {
    if (!bookId.startsWith('legado:')) return null;
    final hash = _bookIdPattern.firstMatch(bookId)?[1];
    if (hash == null) return null;
    final index = _bookIndex ??= {
      for (final source in _sources) source.sourceKey.substring(7, 19): source,
    };
    return index[hash];
  }

  /// URLs are opaque identifiers, including any #fragment. A legacy sibling
  /// can be refreshed by name, but no new sibling is created on a rename.
  List<LegadoImportRow> prepareImport(Iterable<LegadoBookSource> incoming) {
    final primary = <String, LegadoBookSource>{};
    final variants = <(String, String), LegadoBookSource>{};
    for (final s in _sources) {
      if (s.variantName == null) {
        primary[s.bookSourceUrl] = s;
      } else {
        variants[(s.bookSourceUrl, s.bookSourceName)] = s;
        variants[(s.bookSourceUrl, s.importedName ?? s.variantName!)] = s;
      }
    }
    final rows = {for (final s in incoming) s.bookSourceUrl: s};
    return [
      for (final row in rows.values)
        LegadoImportRow(
          row,
          variants[(row.bookSourceUrl, row.bookSourceName)] ??
              primary[row.bookSourceUrl],
        ),
    ];
  }

  /// Check the preview snapshot again inside the write queue. A confirmation
  /// must not silently overwrite a later edit or switch to another legacy ID.
  Future<({int added, int updated})> importSelected(
    List<LegadoImportRow> selected,
    LegadoImportOptions options,
  ) => _write(() async {
    final current = prepareImport(selected.map((row) => row.incoming));
    if (current.length != selected.length) {
      throw const FormatException('书源地址重复');
    }
    final next = {for (final s in _sources) s.sourceId: s};
    var updated = 0;
    for (final (index, row) in current.indexed) {
      if (!identical(row.local, selected[index].local)) {
        throw StateError('本地书源已变化，请重新预览');
      }
      final resolved = row.resolve(options);
      if (next[resolved.sourceId] != row.local) {
        throw const FormatException('书源标识冲突');
      }
      if (row.local != null) updated++;
      next[resolved.sourceId] = resolved;
    }
    if (current.isNotEmpty) {
      await _commit(
        next.values.toList(),
        invalidate: [
          for (final row in current)
            row.local?.sourceId ?? row.incoming.bookSourceUrl,
        ],
      );
    }
    return (added: current.length - updated, updated: updated);
  });

  // Explicit compatibility path for callers managing old named variants.
  List<LegadoBookSource> _matchLegacyVariants(
    Iterable<LegadoBookSource> incoming,
  ) {
    final byName = <(String, String), LegadoBookSource>{};
    final occupied = <String>{};
    for (final source in _sources) {
      final url = source.bookSourceUrl;
      occupied.add(source.sourceId);
      byName[(url, source.bookSourceName)] = source;
      byName[(url, source.importedName ?? source.bookSourceName)] = source;
    }
    final planned = <String, LegadoBookSource>{};
    for (final row in incoming) {
      final url = row.bookSourceUrl;
      final key = (url, row.bookSourceName);
      final previous = byName[key];
      final source = previous != null
          ? row.copyWith(
              variantName: previous.variantName,
              importedName: previous.importedName,
              bookSourceName: previous.bookSourceName,
            )
          : occupied.contains(url)
          ? row.copyWith(variantName: row.bookSourceName)
          : row;
      byName[key] = source;
      occupied.add(source.sourceId);
      planned[source.sourceId] = source;
    }
    return planned.values.toList(growable: false);
  }

  LegadoBookSource? findByKey(String sourceKey) {
    for (final s in _sources) {
      if (s.sourceKey == sourceKey) return s;
    }
    return null;
  }

  Future<void> init() {
    if (_initialized) return Future<void>.value();
    return _initFuture ??= _init().whenComplete(() => _initFuture = null);
  }

  Future<void> _init() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_sourcesPrefsKey);
    final active = prefs.getString(_activeSourcePrefsKey);
    if (raw != null) {
      try {
        final saved = jsonDecode(raw);
        final parsed = parseBackup(saved is List ? saved : [saved]);
        _sources
          ..clear()
          ..addAll(parsed);
      } on FormatException {
        // An unreadable table must not be exported as an empty backup or
        // overwritten by the next edit. Leave init retryable and omit raw JSON.
        throw const FormatException('本地书源数据损坏，已保留原记录');
      }
    }
    _activeSourceUrl = active;
    _bookIndex = null;
    _initialized = true;
    notifyListeners();
  }

  // Serialize edits with check results so a late response cannot undo an
  // import. A failed write reaches its caller without blocking future edits.
  Future<void>? _writes;

  Future<T> _write<T>(Future<T> Function() change) {
    final previous = _writes;
    Future<T> run() async {
      if (previous != null) await previous;
      await init();
      return change();
    }

    final result = run();
    final pending = result.then<void>((_) {}, onError: (Object _) {});
    _writes = pending;
    pending.whenComplete(() {
      if (identical(_writes, pending)) _writes = null;
    });
    return result;
  }

  static Map<String, dynamic> _localRecord(LegadoBookSource s) => {
    ...s.toJson(),
    '_fqVariantName': s.variantName,
    '_fqImportedName': s.importedName,
  };

  /// Local backup only. Cookies, login headers and runtime variables are
  /// separate preference keys and never travel with source definitions.
  List<Map<String, dynamic>> exportBackup() {
    if (!_initialized) throw StateError('书源尚未成功加载，无法备份');
    return [for (final source in _sources) _localRecord(source)];
  }

  List<LegadoBookSource> parseBackup(List<dynamic> rows) {
    final parsed = <String, LegadoBookSource>{};
    for (final (index, row) in rows.indexed) {
      if (row is! Map<String, dynamic> ||
          row['bookSourceName'] is! String ||
          row['bookSourceUrl'] is! String) {
        throw FormatException('第 ${index + 1} 条书源格式无效');
      }
      final variant = row['_fqVariantName'];
      final imported = row['_fqImportedName'];
      final LegadoBookSource source;
      try {
        source = LegadoBookSource.fromJson(row);
      } on FormatException catch (error) {
        throw FormatException('第 ${index + 1} 条书源${error.message}');
      }
      if (variant != null && (variant is! String || variant.trim().isEmpty) ||
          imported != null &&
              (imported is! String || imported.trim().isEmpty)) {
        throw FormatException('第 ${index + 1} 条书源标识无效');
      }
      final restored = source.copyWith(
        variantName: variant as String?,
        importedName: imported as String?,
      );
      if (parsed.containsKey(restored.sourceId)) {
        throw FormatException('第 ${index + 1} 条书源标识重复');
      }
      parsed[restored.sourceId] = restored;
    }
    return parsed.values.toList(growable: false);
  }

  List<LegadoBookSource> validateRestore(List<dynamic> rows) {
    final restored = parseBackup(rows);
    final installed = {for (final s in _sources) s.sourceId: s};
    for (final source in restored) {
      final old = installed[source.sourceId];
      if (old != null && old.bookSourceUrl != source.bookSourceUrl) {
        throw const FormatException('书源标识冲突');
      }
    }
    return restored;
  }

  Future<({int added, int updated})> restoreBackup(
    List<dynamic> rows, {
    bool replace = false,
  }) => _write(() async {
    // Recheck inside the write queue in case a source changed after preflight.
    final restored = validateRestore(rows);
    final installed = {for (final s in _sources) s.sourceId: s};
    final next = <String, LegadoBookSource>{if (!replace) ...installed};
    var updated = 0;
    for (final source in restored) {
      if (installed.containsKey(source.sourceId)) updated++;
      next[source.sourceId] = source;
    }
    final removed = installed.values
        .where((s) => !next.containsKey(s.sourceId))
        .toList();
    if (restored.isNotEmpty || removed.isNotEmpty) {
      await _commit(
        next.values.toList(),
        invalidate: [
          for (final source in [...restored, ...removed]) source.sourceId,
        ],
      );
      for (final source in removed) {
        await clearSourceSession(source.sourceKey);
      }
    }
    return (added: restored.length - updated, updated: updated);
  });

  Future<void> _commit(
    List<LegadoBookSource> next, {
    Iterable<String> invalidate = const [],
    Map<String, LegadoSourceCheckResult> checks = const {},
  }) async {
    final prefs = await _getPrefs();
    final encoded = jsonEncode(next.map(_localRecord).toList(growable: false));
    if (!await prefs.setString(_sourcesPrefsKey, encoded)) {
      throw StateError('书源保存失败');
    }
    _sources
      ..clear()
      ..addAll(next);
    _bookIndex = null;
    for (final url in invalidate) {
      _checkResults.remove(url);
    }
    _checkResults.addAll(checks);
    if (_activeSourceUrl != null && activeSource == null) {
      _activeSourceUrl = null;
      try {
        await prefs.remove(_activeSourcePrefsKey);
      } finally {
        notifyListeners();
      }
    } else {
      notifyListeners();
    }
  }

  /// Low-level edits address an existing ID. External imports resolve names
  /// again within the write queue in case a previous import has just finished.
  Future<({int added, int updated})> upsertAll(
    List<LegadoBookSource> incoming, {
    bool matchByName = false,
  }) => _write(() async {
    final byUrl = {for (final s in _sources) s.sourceId: s};
    final rows = matchByName ? _matchLegacyVariants(incoming) : incoming;
    final updates = {for (final s in rows) s.sourceId: s};
    var updated = 0;
    for (final entry in updates.entries) {
      final previous = byUrl[entry.key];
      if (previous != null) updated++;
      byUrl[entry.key] = previous == null
          ? entry.value
          : entry.value.copyWith(
              enabled: previous.enabled,
              enabledExplore: previous.enabledExplore,
              customOrder: previous.customOrder,
              bookSourceGroup: previous.bookSourceGroup,
            );
    }
    if (updates.isNotEmpty) {
      await _commit(byUrl.values.toList(), invalidate: updates.keys);
    }
    return (added: updates.length - updated, updated: updated);
  });

  Future<void> _edit(
    Iterable<String> urls,
    LegadoBookSource Function(LegadoBookSource) change,
  ) {
    final selected = urls.toSet();
    return _write(() async {
      if (!_sources.any((s) => selected.contains(s.sourceId))) return;
      await _commit([
        for (final s in _sources) selected.contains(s.sourceId) ? change(s) : s,
      ]);
    });
  }

  Future<void> setEnabled(String sourceUrl, bool enabled) =>
      setAllEnabled([sourceUrl], enabled);

  Future<void> setExploreEnabled(String id, bool enabled) =>
      _edit([id], (s) => s.copyWith(enabledExplore: enabled));

  /// A changed URL creates a separate source. Never re-key an installed
  /// source underneath existing shelf records or overwrite a sibling.
  Future<void> saveEdited(
    LegadoBookSource value, {
    LegadoBookSource? original,
  }) => _write(() async {
    final sameUrl =
        original != null && value.bookSourceUrl == original.bookSourceUrl;
    if (original != null &&
        !identical(findByUrl(original.sourceId), original)) {
      throw StateError('书源已变化，请重新打开编辑器');
    }
    if (value.bookSourceUrl.trim().isEmpty ||
        value.bookSourceName.trim().isEmpty) {
      throw const FormatException('名称和地址不能为空');
    }
    for (final other in _sources) {
      if (other == original && sameUrl) continue;
      if (other.sourceId == value.bookSourceUrl &&
          other.bookSourceUrl != value.bookSourceUrl) {
        throw const FormatException('书源标识冲突');
      }
      if (other.bookSourceUrl != value.bookSourceUrl) continue;
      if (!sameUrl) throw const FormatException('书源地址已存在，请使用其他地址或增加 #后缀');
      if (other.bookSourceName == value.bookSourceName ||
          other.importedName == value.bookSourceName) {
        throw const FormatException('同一地址已存在这个名称的书源');
      }
    }
    final clean = LegadoBookSource.tryFromJson(value.toJson())!;
    final saved = !sameUrl
        ? clean
        : clean.copyWith(
            variantName: original.variantName,
            importedName:
                original.importedName ??
                (clean.bookSourceName != original.bookSourceName
                    ? original.bookSourceName
                    : null),
          );
    await _commit(
      [
        for (final s in _sources) sameUrl && s == original ? saved : s,
        if (!sameUrl) saved,
      ],
      invalidate: [saved.sourceId],
    );
  });

  Future<void> setAllEnabled(Iterable<String> urls, bool enabled) =>
      _edit(urls, (s) => s.copyWith(enabled: enabled));

  Future<void> setGroup(String sourceUrl, String group) =>
      setGroups([sourceUrl], group);

  Future<void> setGroups(Iterable<String> urls, String group) =>
      _edit(urls, (s) => s.copyWith(bookSourceGroup: group.trim()));

  Future<void> setDetails(
    String url, {
    required String name,
    required String group,
    required String comment,
  }) {
    if (name.trim().isEmpty) throw const FormatException('书源名称不能为空');
    return _edit([url], (s) {
      final label = name.trim();
      if (_sources.any(
        (other) =>
            other.sourceId != s.sourceId &&
            other.bookSourceUrl == s.bookSourceUrl &&
            (other.bookSourceName == label || other.importedName == label),
      )) {
        throw const FormatException('同一地址已存在这个名称的书源');
      }
      return s.copyWith(
        bookSourceName: label,
        importedName: label == s.bookSourceName
            ? null
            : s.importedName ?? s.bookSourceName,
        bookSourceGroup: group.trim(),
        bookSourceComment: comment.trim(),
      );
    });
  }

  Future<void> remove(String sourceUrl) async {
    await removeAll([sourceUrl]);
  }

  Future<int> removeAll(Iterable<String> sourceUrls) {
    final selected = sourceUrls.toSet();
    return _write(() async {
      final targets = _sources
          .where((s) => selected.contains(s.sourceId))
          .toList();
      if (targets.isEmpty) return 0;
      await _commit([
        for (final s in _sources)
          if (!selected.contains(s.sourceId)) s,
      ], invalidate: selected);
      for (final s in targets) {
        await clearSourceSession(s.sourceKey);
      }
      return targets.length;
    });
  }

  Future<void> setActiveSource(String? sourceUrl) => _write(() async {
    final norm = (sourceUrl == null || sourceUrl.trim().isEmpty)
        ? null
        : sourceUrl.trim();
    if (norm != null && findByUrl(norm)?.enabled != true) {
      throw StateError('该 Legado 书源未安装或未启用');
    }
    if (_activeSourceUrl == norm) return;
    final prefs = await _getPrefs();
    final saved = norm == null
        ? await prefs.remove(_activeSourcePrefsKey)
        : await prefs.setString(_activeSourcePrefsKey, norm);
    if (!saved) throw StateError('当前书源保存失败');
    _activeSourceUrl = norm;
    notifyListeners();
  });

  Future<bool> recordCheckResult(
    LegadoSourceCheckResult result, {
    required LegadoBookSource checked,
  }) async => (await recordCheckResults({checked: result})).isNotEmpty;

  /// Persist a batch once. Replaced or removed sources must not inherit a
  /// previous rule's result, even when they have the same URL.
  Future<List<LegadoSourceCheckResult>> recordCheckResults(
    Map<LegadoBookSource, LegadoSourceCheckResult> results,
  ) => _write(() async {
    final applied = <String, LegadoSourceCheckResult>{};
    final next = _sources.map((source) {
      final result = results[source];
      if (result == null ||
          result.sourceUrl != source.sourceId ||
          result.issue == LegadoCheckIssue.cancelled) {
        return source;
      }
      applied[result.sourceUrl] = result;
      if (result.canRetry && !result.failed) {
        return source.copyWith(respondTime: result.elapsedMs);
      }
      final groups = source.groups;
      final changed =
          result.failedGroups.any((g) => !groups.contains(g)) ||
          groups.any(
            (g) =>
                result.checkedGroups.contains(g) &&
                !result.failedGroups.contains(g),
          );
      return source.copyWith(
        respondTime: result.failed ? 180000 : result.elapsedMs,
        bookSourceGroup: changed
            ? {
                ...groups.where((g) => !result.checkedGroups.contains(g)),
                ...result.failedGroups,
              }.join(',')
            : null,
      );
    }).toList();
    if (applied.isNotEmpty) await _commit(next, checks: applied);
    return applied.values.toList();
  });

  /// A batch banner passes its own results. Re-check identity in case the
  /// source was replaced or re-tested after that banner was displayed.
  Future<int> disableFailedSources({Iterable<LegadoSourceCheckResult>? scope}) {
    final selected = scope?.toSet();
    return _write(() async {
      var count = 0;
      final next = _sources.map((source) {
        final result = _checkResults[source.sourceId];
        if (!source.enabled ||
            result == null ||
            !result.failed ||
            (selected != null && !selected.contains(result))) {
          return source;
        }
        count++;
        return source.copyWith(
          enabled: false,
          bookSourceGroup: {...source.groups, '失效'}.join(','),
        );
      }).toList();
      if (count > 0) await _commit(next);
      return count;
    });
  }

  // ── Per-source isolated cookie jar, login headers, and variables ───────────

  /// Requests that started before a clear must not restore the old session.
  int sessionVersion(String sourceKey) => _sessionVersions[sourceKey] ?? 0;

  Future<_SourceCookies> _loadCookies(String sourceKey) async {
    final cached = _cookieCache[sourceKey];
    if (cached != null) return cached;
    final version = sessionVersion(sourceKey);
    try {
      final prefs = await _getPrefs();
      if (sessionVersion(sourceKey) != version) return _SourceCookies();
      return _cookieCache.putIfAbsent(sourceKey, () {
        final raw = prefs.getString('$_cookiesPrefsPrefix$sourceKey');
        return _SourceCookies(raw);
      });
    } catch (_) {
      // Leave the cache uninitialized so a later read can recover.
      return _SourceCookies();
    }
  }

  Future<String> getCookieHeader(String sourceKey, {String? key}) async =>
      (await _loadCookies(sourceKey)).header(key);

  /// Synchronous snapshot of loaded cookies for JS `cookie.getCookie(...)`.
  String getCookieHeaderSync(String sourceKey, {String? key}) =>
      _cookieCache[sourceKey]?.header(key) ?? '';

  Future<void> _saveCookies(String sourceKey, _SourceCookies cookies) async {
    final prefs = await _getPrefs();
    if (_cookieCache[sourceKey] != cookies) return;
    await prefs.setString(
      '$_cookiesPrefsPrefix$sourceKey',
      jsonEncode(cookies),
    );
  }

  /// Each Set-Cookie has independent lifetime attributes. In contrast,
  /// WebView and script Cookie headers contain a list of name/value pairs.
  Future<void> applySetCookies(String sourceKey, List<String> fields) async {
    final cookies = await _loadCookies(sourceKey);
    for (final field in fields) {
      cookies.applySetCookie(field);
    }
    await _saveCookies(sourceKey, cookies);
  }

  Future<void> mergeCookiesFromHeader(
    String sourceKey,
    String cookieHeader,
  ) async {
    final cookies = await _loadCookies(sourceKey);
    cookies.merge(cookieHeader);
    await _saveCookies(sourceKey, cookies);
  }

  void setCookieSync(String sourceKey, String cookieHeader) {
    final cookies = _cookieCache.putIfAbsent(sourceKey, _SourceCookies.new);
    cookies.merge(cookieHeader);
    _saveCookies(sourceKey, cookies);
  }

  Future<void> removeCookies(String sourceKey) =>
      _clearSession(sourceKey, cookiesOnly: true);

  Future<void> _clearSession(
    String sourceKey, {
    required bool cookiesOnly,
  }) async {
    _sessionVersions[sourceKey] = sessionVersion(sourceKey) + 1;
    final cleared = _cookieCache[sourceKey] = _SourceCookies();
    if (!cookiesOnly) {
      _loginHeaderCache[sourceKey] = '';
      _variableCache[sourceKey] = '';
    }
    final prefs = await _getPrefs();
    // A script can synchronously clear and then set new values. Do not
    // remove a newer write if preferences initialization was still pending.
    await Future.wait([
      if (_cookieCache[sourceKey] == cleared && cleared.header(null).isEmpty)
        prefs.remove('$_cookiesPrefsPrefix$sourceKey'),
      if (!cookiesOnly && _loginHeaderCache[sourceKey] == '')
        prefs.remove('$_loginHeaderPrefsPrefix$sourceKey'),
      if (!cookiesOnly && _variableCache[sourceKey] == '')
        prefs.remove('$_variablePrefsPrefix$sourceKey'),
    ]);
  }

  Future<String> getLoginHeader(String sourceKey) async {
    final cached = _loginHeaderCache[sourceKey];
    if (cached != null) return cached;
    try {
      final prefs = await _getPrefs();
      final val = prefs.getString('$_loginHeaderPrefsPrefix$sourceKey') ?? '';
      return _loginHeaderCache.putIfAbsent(sourceKey, () => val);
    } catch (_) {
      return '';
    }
  }

  String getLoginHeaderSync(String sourceKey) =>
      _loginHeaderCache[sourceKey] ?? '';

  Future<void> putLoginHeader(String sourceKey, String headerJson) async {
    _loginHeaderCache[sourceKey] = headerJson;
    final prefs = await _getPrefs();
    if (_loginHeaderCache[sourceKey] != headerJson) return;
    await prefs.setString('$_loginHeaderPrefsPrefix$sourceKey', headerJson);
  }

  Future<String> getSourceVariable(String sourceKey) async {
    final cached = _variableCache[sourceKey];
    if (cached != null) return cached;
    try {
      final prefs = await _getPrefs();
      final val = prefs.getString('$_variablePrefsPrefix$sourceKey') ?? '';
      return _variableCache.putIfAbsent(sourceKey, () => val);
    } catch (_) {
      return '';
    }
  }

  String getSourceVariableSync(String sourceKey) =>
      _variableCache[sourceKey] ?? '';

  Future<void> setSourceVariable(String sourceKey, String value) async {
    _variableCache[sourceKey] = value;
    final prefs = await _getPrefs();
    if (_variableCache[sourceKey] != value) return;
    await prefs.setString('$_variablePrefsPrefix$sourceKey', value);
  }

  /// Hydrate per-source cookies, login headers, and variables into memory
  /// before executing JS rules synchronously. Optional state failures degrade
  /// cleanly per field so one unreadable key never aborts JS evaluation.
  Future<void> hydrateSourceSession(
    String sourceKey, {
    bool loadCookies = true,
  }) async {
    if (loadCookies) {
      try {
        await _loadCookies(sourceKey);
      } catch (_) {}
    }
    try {
      await getLoginHeader(sourceKey);
    } catch (_) {}
    try {
      await getSourceVariable(sourceKey);
    } catch (_) {}
  }

  /// Clear all isolated cookies, login headers, and custom variables for a
  /// single Legado book source. Never touches any other source or host login.
  Future<void> clearSourceSession(String sourceKey) =>
      _clearSession(sourceKey, cookiesOnly: false);

  @visibleForTesting
  void resetForTest() {
    _writes = null;
    _sources.clear();
    _bookIndex = null;
    _checkResults.clear();
    _cookieCache.clear();
    _sessionVersions.clear();
    _loginHeaderCache.clear();
    _variableCache.clear();
    _activeSourceUrl = null;
    _initialized = false;
    _initFuture = null;
    preferencesProviderForTest = null;
  }
}

/// A flat, per-source cookie jar. Existing string values remain readable.
/// Expiring values carry an absolute deadline in the same preference write.
class _SourceCookies {
  final _values = <String, String>{};
  final _expires = <String, int>{};

  _SourceCookies([String? raw]) {
    if (raw == null || raw.isEmpty) return;
    final dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    decoded.forEach((name, value) {
      if (value is String) {
        _values[name] = value;
      } else if (value case {
        'value': final String text,
        'expires': final int end,
      }) {
        _values[name] = text;
        _expires[name] = end;
      }
    });
  }

  void _prune() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _expires.removeWhere((name, end) {
      if (end > now) return false;
      _values.remove(name);
      return true;
    });
  }

  Map<String, Object> toJson() {
    _prune();
    return {
      for (final entry in _values.entries)
        entry.key: _expires.containsKey(entry.key)
            ? {'value': entry.value, 'expires': _expires[entry.key]}
            : entry.value,
    };
  }

  String header(String? key) {
    _prune();
    if (key != null && key.isNotEmpty) return _values[key] ?? '';
    return _values.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  void merge(String header) {
    for (final part in header.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final name = part.substring(0, eq).trim();
      if (name.isEmpty ||
          const {
            'path',
            'domain',
            'expires',
            'max-age',
            'samesite',
            'secure',
            'httponly',
          }.contains(name.toLowerCase())) {
        continue;
      }
      final value = part.substring(eq + 1).trim();
      // A WebView snapshot can echo a stored value without its attributes.
      if (_values[name] != value) _expires.remove(name);
      _values[name] = value;
    }
  }

  void applySetCookie(String field) {
    final parts = field.split(';');
    final eq = parts.first.indexOf('=');
    if (eq <= 0) return;
    final name = parts.first.substring(0, eq).trim();
    if (name.isEmpty) return;
    int? age;
    int? expires;
    for (final attr in parts.skip(1)) {
      final sep = attr.indexOf('=');
      if (sep <= 0) continue;
      final value = attr.substring(sep + 1).trim();
      switch (attr.substring(0, sep).trim().toLowerCase()) {
        case 'max-age':
          age = int.tryParse(value);
        case 'expires':
          try {
            expires = HttpDate.parse(value).millisecondsSinceEpoch;
          } on HttpException {
            // An invalid date does not invalidate the cookie itself.
          }
      }
    }
    if (age != null) {
      expires =
          DateTime.now().millisecondsSinceEpoch +
          age.clamp(0, 253402300799) * 1000;
    }
    _values[name] = parts.first.substring(eq + 1).trim();
    if (expires == null) {
      _expires.remove(name);
    } else {
      _expires[name] = expires;
    }
  }
}
