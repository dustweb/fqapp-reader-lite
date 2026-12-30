import 'dart:async';
import 'dart:collection';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/backend_transport.dart';
import '../services/legado_book_service.dart';
import '../services/legado_http_client.dart';
import '../services/legado_source_store.dart';
import '../services/plugin_manager.dart';
import '../services/user_facing_error.dart';
import '../pages/search_shuqi.dart';

enum AggregatedNovelSourceKind {
  officialPlugin,
  shuqi,
  legado,
  thirdPartyPlugin,
}

enum AggregatedNovelExactMatchField {
  title('书名精确匹配'),
  author('作者精确匹配');

  const AggregatedNovelExactMatchField(this.label);

  final String label;
}

typedef AggregatedPluginCatalogLoader =
    Future<List<InstalledPlugin>> Function();
typedef AggregatedLegadoCatalogLoader =
    Future<List<LegadoBookSource>> Function();
typedef AggregatedPluginSearchLoader =
    Future<List<PluginDiscoverItem>> Function(
      InstalledPlugin plugin,
      String query,
    );
typedef AggregatedLegadoSearchLoader =
    Future<List<LegadoBookItem>> Function(
      LegadoBookSource source,
      String query,
    );
typedef AggregatedCancellableShuqiSearchLoader =
    Future<Map<String, dynamic>> Function(String query, BackendRequest request);

class AggregatedNovelSearchEntry {
  const AggregatedNovelSearchEntry._({
    required this.kind,
    required this.sourceId,
    required this.sourceLabel,
    required this.title,
    required this.author,
    required this.category,
    required this.intro,
    required this.latestChapter,
    required this.coverUrl,
    this.plugin,
    this.pluginBook,
    this.mediaItem,
    this.legadoSource,
    this.legadoBook,
  });

  factory AggregatedNovelSearchEntry.fromLegado({
    required LegadoBookSource source,
    required LegadoBookItem book,
  }) => AggregatedNovelSearchEntry._legado(source, source.sourceKey, book);

  factory AggregatedNovelSearchEntry._legado(
    LegadoBookSource source,
    String sourceKey,
    LegadoBookItem book,
  ) => AggregatedNovelSearchEntry._(
    kind: AggregatedNovelSourceKind.legado,
    sourceId: sourceKey,
    sourceLabel: source.bookSourceName,
    title: book.name,
    author: book.author,
    category: book.kind,
    intro: book.intro,
    latestChapter: book.lastChapter,
    coverUrl: book.coverUrl,
    legadoSource: source,
    legadoBook: book,
  );

  final AggregatedNovelSourceKind kind;
  final String sourceId;
  final String sourceLabel;
  final String title;
  final String author;
  final String category;
  final String intro;
  final String latestChapter;
  final String coverUrl;
  final InstalledPlugin? plugin;
  final PluginDiscoverItem? pluginBook;
  final MediaItem? mediaItem;
  final LegadoBookSource? legadoSource;
  final LegadoBookItem? legadoBook;

  /// Provider-local ID retained when results are shown in a cross-source
  /// candidate group. Legado's URL is its upstream book identity.
  String get candidateId {
    if (pluginBook case final book?) return book.bookId;
    if (legadoBook case final book?) return book.bookUrl;
    if (mediaItem case final item?) return item.id;
    return identityKey;
  }

  /// IDs are only unique inside their provider. Keep the provider in this key
  /// so an official, Shuqi, Legado and third-party book may share an upstream
  /// ID without one result hiding another.
  String get identityKey {
    if (plugin != null && pluginBook != null) {
      return 'plugin:${plugin!.id}:${pluginBook!.bookId.trim()}';
    }
    if (legadoSource != null && legadoBook != null) {
      return 'legado:$sourceId:${legadoBook!.bookUrl.trim()}';
    }
    final item = mediaItem;
    if (item != null) return 'shuqi:${item.kind}:${item.id.trim()}';
    return '$sourceId:$title:$author';
  }

  AggregatedNovelExactMatchField? exactMatchField(String query) {
    final normalizedQuery = _exactText(query);
    if (normalizedQuery.isEmpty) return null;
    if (_exactText(title) == normalizedQuery) {
      return AggregatedNovelExactMatchField.title;
    }
    if (_exactText(author) == normalizedQuery) {
      return AggregatedNovelExactMatchField.author;
    }
    return null;
  }

  /// Title matches rank ahead of author matches when both are exact.
  int exactMatchRank(String query) => switch (exactMatchField(query)) {
    AggregatedNovelExactMatchField.title => 0,
    AggregatedNovelExactMatchField.author => 1,
    null => 2,
  };

  bool isExactTitleMatch(String query) =>
      exactMatchField(query) == AggregatedNovelExactMatchField.title;
}

enum NovelSearchProvider { plugin, legado, shuqi }

/// A null ID means that the provider's catalogue itself failed to load.
/// Display labels are not unique, even within a single provider.
typedef NovelSearchTarget = ({NovelSearchProvider provider, String? id});

class AggregatedNovelSearchFailure {
  const AggregatedNovelSearchFailure({
    required this.sourceLabel,
    required this.message,
    this.target,
  });

  final String sourceLabel;
  final String message;
  final NovelSearchTarget? target;

  @override
  String toString() => '$sourceLabel：$message';
}

/// One completed provider. Delivering only its new rows keeps large source
/// collections from copying all previously returned books on every completion.
typedef NovelSearchProgress =
    void Function(
      int completed,
      int total,
      List<AggregatedNovelSearchEntry> added,
      int failures,
    );

final _fullWidth = RegExp(r'[！-～]');
final _titleDecorations = RegExp(r'[\s《》【】()\[\]「」『』“”‘’·:]');
final _authorLabel = RegExp(r'^(?:作者\s*:?|著\s*:)');
final _spaces = RegExp(r'\s+');

String _normalizeWidth(String text) => text
    .replaceAllMapped(
      _fullWidth,
      (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
    )
    .trim()
    .toLowerCase();

String novelTitleKey(String value) =>
    _normalizeWidth(value).replaceAll(_titleDecorations, '');

String novelAuthorKey(String value) => _normalizeWidth(
  value,
).replaceFirst(_authorLabel, '').replaceAll(_spaces, '');

class AggregatedNovelSearchResponse {
  const AggregatedNovelSearchResponse({
    required this.entries,
    required this.failures,
  });

  final List<AggregatedNovelSearchEntry> entries;
  final List<AggregatedNovelSearchFailure> failures;
}

/// Results with the same normalized title and non-empty author are presented
/// together. Every [candidate] stays source-scoped and keeps its own provider
/// ID, so edition choices remain visible and independently openable.
class AggregatedNovelSearchCandidateGroup {
  const AggregatedNovelSearchCandidateGroup({
    required this.title,
    required this.author,
    required this.candidates,
  }) : _key = null;

  AggregatedNovelSearchCandidateGroup._(
    this._key,
    AggregatedNovelSearchEntry first,
    List<AggregatedNovelSearchEntry> entries,
  ) : title = first.title,
      author = first.author,
      candidates = UnmodifiableListView(entries);

  final String title;
  final String author;
  final List<AggregatedNovelSearchEntry> candidates;

  final String? _key;
  String get key => _key ?? _groupKey(candidates.first);

  /// Fill display gaps without changing the chosen edition's provider,
  /// catalogue URL or reader identity.
  String get intro => candidates
      .map((e) => e.intro)
      .firstWhere((s) => s.trim().isNotEmpty, orElse: () => '');

  String get coverUrl => candidates
      .map((e) => e.coverUrl)
      .firstWhere((s) => s.trim().isNotEmpty, orElse: () => '');
}

String _groupKey(AggregatedNovelSearchEntry entry) {
  final title = novelTitleKey(entry.title);
  final author = novelAuthorKey(entry.author);
  // Unknown authors are not evidence of a match, even for identical titles.
  return title.isEmpty || author.isEmpty
      ? 'identity:${entry.identityKey}'
      : 'title:${title.length}:$title|author:${author.length}:$author';
}

/// Incrementally group a stream of distinct entries. Only the current query
/// owns this index. Clear it when the visible source or exact filter changes.
class NovelSearchGroups {
  final _groups =
      <
        String,
        (AggregatedNovelSearchCandidateGroup, List<AggregatedNovelSearchEntry>)
      >{};
  Iterable<AggregatedNovelSearchCandidateGroup> get values =>
      _groups.values.map((item) => item.$1);

  void clear() => _groups.clear();

  String add(AggregatedNovelSearchEntry entry) {
    final key = _groupKey(entry);
    final group = _groups.putIfAbsent(key, () {
      final entries = <AggregatedNovelSearchEntry>[];
      return (
        AggregatedNovelSearchCandidateGroup._(key, entry, entries),
        entries,
      );
    });
    group.$2.add(entry);
    return key;
  }
}

List<AggregatedNovelSearchCandidateGroup> groupNovelSearchCandidates(
  Iterable<AggregatedNovelSearchEntry> entries,
) {
  final groups = NovelSearchGroups();
  final seen = <String>{};
  for (final entry in entries) {
    if (seen.add(entry.identityKey)) groups.add(entry);
  }
  return List.unmodifiable(groups.values);
}

/// Cancels queued calls, Shuqi, and the active built-in Legado HTTP requests.
/// Custom loaders and plugins keep their slots until they actually finish.
class AggregatedNovelSearchCancellation {
  /// The one Shuqi transport request owned by this aggregate query.
  final BackendRequest shuqiRequest = BackendRequest();
  final _legadoRequests = <LegadoHttpCancellation>{};
  final Completer<void> _cancelledSignal = Completer<void>();
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  Future<void> get whenCancelled => _cancelledSignal.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelledSignal.complete();
    shuqiRequest.cancel();
    for (final request in _legadoRequests) {
      request.cancel();
    }
    _legadoRequests.clear();
  }
}

class AggregatedNovelSearchService {
  AggregatedNovelSearchService({
    AggregatedPluginCatalogLoader? pluginCatalogLoader,
    AggregatedLegadoCatalogLoader? legadoCatalogLoader,
    ShuqiSearchLoader? shuqiSearchLoader,
    AggregatedCancellableShuqiSearchLoader? cancellableShuqiSearchLoader,
    AggregatedPluginSearchLoader? pluginSearchLoader,
    this._legadoSearchLoader,
    this.maxConcurrentSources = 6,
    Duration? sourceTimeout,
  }) : sourceTimeout = sourceTimeout ?? const Duration(seconds: 15),
       _legadoTimeout = sourceTimeout ?? LegadoHttpClient.callTimeout,
       _pluginCatalogLoader = pluginCatalogLoader ?? _loadPlugins,
       _legadoCatalogLoader = legadoCatalogLoader ?? _loadLegadoSources,
       _shuqiSearchLoader = shuqiSearchLoader ?? ApiClient.instance.shuqiSearch,
       _cancellableShuqiSearchLoader =
           cancellableShuqiSearchLoader ??
           (shuqiSearchLoader == null ? _defaultCancellableShuqiSearch : null),
       _pluginSearchLoader =
           pluginSearchLoader ?? PluginManager.instance.search {
    if (maxConcurrentSources < 1) {
      throw ArgumentError.value(
        maxConcurrentSources,
        'maxConcurrentSources',
        'must be at least 1',
      );
    }
  }

  final AggregatedPluginCatalogLoader _pluginCatalogLoader;
  final AggregatedLegadoCatalogLoader _legadoCatalogLoader;
  final ShuqiSearchLoader _shuqiSearchLoader;
  final AggregatedCancellableShuqiSearchLoader? _cancellableShuqiSearchLoader;
  final AggregatedPluginSearchLoader _pluginSearchLoader;
  final AggregatedLegadoSearchLoader? _legadoSearchLoader;
  final int maxConcurrentSources;
  final Duration sourceTimeout;
  final Duration _legadoTimeout;

  static final _SourcePermitPool _defaultSourcePermitPool = _SourcePermitPool(
    6,
  );
  late final _SourcePermitPool _sourcePermitPool = maxConcurrentSources == 6
      ? _defaultSourcePermitPool
      : _SourcePermitPool(maxConcurrentSources);

  /// Number of provider futures still running, including calls whose caller
  /// already timed out or cancelled. Exposed for deterministic regression tests.
  int get activeProviderRequests => _sourcePermitPool.activeRequests;

  /// Number of provider calls waiting for actual service-wide capacity.
  int get queuedProviderRequests => _sourcePermitPool.queuedRequests;

  static Future<List<InstalledPlugin>> _loadPlugins() async {
    await PluginManager.instance.init();
    return PluginManager.instance.plugins;
  }

  static Future<List<LegadoBookSource>> _loadLegadoSources() async {
    await LegadoSourceStore.instance.init();
    return LegadoSourceStore.instance.enabledSources;
  }

  static Future<Map<String, dynamic>> _defaultCancellableShuqiSearch(
    String query,
    BackendRequest request,
  ) => ApiClient.instance.shuqiSearch(query, request: request);

  Future<AggregatedNovelSearchResponse> search(
    String rawQuery, {
    AggregatedNovelSearchCancellation? cancellation,
    NovelSearchProgress? onProgress,
    bool legadoOnly = false,
    int? parallelism,
    bool Function(LegadoBookSource source)? includeLegado,
    List<AggregatedNovelSearchFailure>? onlyFailures,
  }) async {
    final query = rawQuery.trim();
    if (query.isEmpty || cancellation?.isCancelled == true) {
      return const AggregatedNovelSearchResponse(entries: [], failures: []);
    }

    final failures = <AggregatedNovelSearchFailure>[];
    final targets = onlyFailures?.map((e) => e.target).nonNulls.toSet();
    bool selected(NovelSearchProvider provider, String id) =>
        targets == null ||
        targets.contains((provider: provider, id: null)) ||
        targets.contains((provider: provider, id: id));
    Future<List<T>> load<T>(
      NovelSearchProvider provider,
      Future<List<T>> Function() loader,
      String label,
    ) async {
      if (targets != null && !targets.any((e) => e.provider == provider)) {
        return const [];
      }
      try {
        return await loader();
      } catch (error) {
        // A temporary catalogue error during retry must never widen the next
        // retry to include sources that succeeded in the original query.
        final message = novelSourceError(error);
        if (onlyFailures != null) {
          for (final old in onlyFailures.where(
            (e) => e.target?.provider == provider,
          )) {
            failures.add(
              AggregatedNovelSearchFailure(
                sourceLabel: old.sourceLabel,
                message: message,
                target: old.target,
              ),
            );
          }
        } else {
          failures.add(
            AggregatedNovelSearchFailure(
              sourceLabel: label,
              message: message,
              target: (provider: provider, id: null),
            ),
          );
        }
        return const [];
      }
    }

    final shuqiRequest = cancellation?.shuqiRequest ?? BackendRequest();
    final catalogsFuture = Future.wait([
      legadoOnly
          ? Future.value(const <InstalledPlugin>[])
          : load(NovelSearchProvider.plugin, _pluginCatalogLoader, '内容源插件'),
      load(NovelSearchProvider.legado, _legadoCatalogLoader, 'Legado 书源'),
    ]);
    final catalogs = cancellation == null
        ? await catalogsFuture
        : await Future.any<List<Object?>?>([
            catalogsFuture.then((value) => value),
            cancellation.whenCancelled.then((_) => null),
          ]);
    if (catalogs == null || cancellation?.isCancelled == true) {
      return AggregatedNovelSearchResponse(
        entries: const [],
        failures: List.unmodifiable(failures),
      );
    }

    final plugins = catalogs[0] as List<InstalledPlugin>;
    final legadoSources = catalogs[1] as List<LegadoBookSource>;
    final tasks = <_SourceTask>[];

    final searchablePlugins = plugins
        .where(
          (source) =>
              source.enabled &&
              !source.isRevoked &&
              source.supportsSearch &&
              selected(NovelSearchProvider.plugin, source.id),
        )
        .toList(growable: false);
    void addPluginTask(
      InstalledPlugin plugin,
      AggregatedNovelSourceKind kind,
      String sourceLabel,
    ) {
      tasks.add(
        _SourceTask(
          (provider: NovelSearchProvider.plugin, id: plugin.id),
          sourceLabel,
          () async {
            final books = await _pluginSearchLoader(plugin, query);
            return [
              for (final book in books)
                if (book.bookId.trim().isNotEmpty)
                  AggregatedNovelSearchEntry._(
                    kind: kind,
                    sourceId: plugin.id,
                    sourceLabel: sourceLabel,
                    title: book.title,
                    author: book.author,
                    category: book.category,
                    intro: book.intro,
                    latestChapter: book.latestChapter,
                    coverUrl: book.coverUrl,
                    plugin: plugin,
                    pluginBook: book,
                  ),
            ];
          },
        ),
      );
    }

    for (final plugin in searchablePlugins.where(
      (source) => source.isOfficial,
    )) {
      addPluginTask(
        plugin,
        AggregatedNovelSourceKind.officialPlugin,
        '${plugin.name} · 官方',
      );
    }

    if (!legadoOnly && selected(NovelSearchProvider.shuqi, 'shuqi')) {
      tasks.add(
        _SourceTask(
          (provider: NovelSearchProvider.shuqi, id: 'shuqi'),
          '书旗',
          () async {
            final items = _cancellableShuqiSearchLoader == null
                ? await loadShuqiSearch(_shuqiSearchLoader, query)
                : await loadCancellableShuqiSearch(
                    _cancellableShuqiSearchLoader,
                    query,
                    shuqiRequest,
                  );
            return [
              for (final item in items)
                AggregatedNovelSearchEntry._(
                  kind: AggregatedNovelSourceKind.shuqi,
                  sourceId: item.source,
                  sourceLabel: '书旗',
                  title: item.title,
                  author: item.author,
                  category: item.categories.join(' · '),
                  intro: item.intro,
                  latestChapter: item.ep,
                  coverUrl: item.cover,
                  mediaItem: item,
                ),
            ];
          },
        ),
      );
    }
    for (final source in legadoSources.where(
      (source) =>
          source.enabled &&
          source.bookSourceType == 0 &&
          source.supportsSearch &&
          selected(NovelSearchProvider.legado, source.sourceId) &&
          (includeLegado == null || includeLegado(source)),
    )) {
      tasks.add(
        _SourceTask(
          (provider: NovelSearchProvider.legado, id: source.sourceId),
          source.bookSourceName,
          () async {
            final search =
                _legadoSearchLoader ?? LegadoBookService.instance.search;
            final books = mergeLegadoSearchBooks(await search(source, query));
            late final sourceKey = source.sourceKey;
            return [
              for (final book in books)
                if (book.bookUrl.trim().isNotEmpty &&
                    book.name.trim().isNotEmpty)
                  AggregatedNovelSearchEntry._legado(source, sourceKey, book),
            ];
          },
        ),
      );
    }

    for (final plugin in searchablePlugins.where(
      (source) => !source.isOfficial,
    )) {
      addPluginTask(
        plugin,
        AggregatedNovelSourceKind.thirdPartyPlugin,
        plugin.name,
      );
    }

    final outcomes = List<_SourceOutcome?>.filled(tasks.length, null);
    var completed = 0;
    var failed = failures.length;
    final sent = <String>{};
    onProgress?.call(0, tasks.length, const [], failed);
    void publish(int index, _SourceOutcome outcome) {
      outcomes[index] = outcome;
      if (onProgress == null || cancellation?.isCancelled == true) return;
      if (outcome.failure != null) failed++;
      onProgress(++completed, tasks.length, [
        for (final entry in outcome.entries)
          if (sent.add(entry.identityKey)) entry,
      ], failed);
    }

    var nextTask = 0;
    Future<void> worker() async {
      while (cancellation?.isCancelled != true) {
        final index = nextTask++;
        if (index >= tasks.length) return;
        final task = tasks[index];
        final budget = task.target.provider == NovelSearchProvider.legado
            ? _legadoTimeout
            : sourceTimeout;
        final taskWatch = Stopwatch()..start();
        _SourcePermit? permit;
        try {
          permit = await _sourcePermitPool.acquire(
            cancellation: cancellation,
            timeout: budget,
          );
        } on TimeoutException catch (error) {
          if (cancellation?.isCancelled == true) return;
          publish(index, _failedOutcome(task, error));
          continue;
        } catch (error) {
          if (cancellation?.isCancelled == true) return;
          publish(index, _failedOutcome(task, error));
          continue;
        }
        if (permit == null || cancellation?.isCancelled == true) {
          permit?.release();
          return;
        }

        final remaining = budget - taskWatch.elapsed;
        if (remaining <= Duration.zero) {
          permit.release();
          publish(
            index,
            _failedOutcome(task, TimeoutException('等待来源并发名额超时', budget)),
          );
          continue;
        }

        final sourcePermit = permit;
        final request =
            _legadoSearchLoader == null &&
                task.target.provider == NovelSearchProvider.legado
            ? LegadoHttpCancellation()
            : null;
        if (request != null) cancellation?._legadoRequests.add(request);
        final sourceFuture = Future<List<AggregatedNovelSearchEntry>>.sync(
          () => request?.run(task.run) ?? task.run(),
        );
        // The UI-facing timeout/cancellation may finish first, but the actual
        // provider slot stays occupied until the unabortable loader settles.
        unawaited(
          sourceFuture.then<void>(
            (_) => sourcePermit.release(),
            onError: (Object _, StackTrace _) => sourcePermit.release(),
          ),
        );

        try {
          // The outer worker wait already races cancellation. A separate
          // listener per completed source would retain every race until the
          // query is cancelled, even for a successful multi-thousand run.
          final entries = await sourceFuture.timeout(remaining);
          if (cancellation?.isCancelled == true) return;
          publish(index, _SourceOutcome(entries: entries));
        } catch (error) {
          if (error is TimeoutException) request?.cancel();
          if (cancellation?.isCancelled == true) return;
          publish(index, _failedOutcome(task, error));
        } finally {
          if (request != null) cancellation?._legadoRequests.remove(request);
        }
      }
    }

    // Per-search limits never expand the shared provider budget.
    final limit = (parallelism ?? maxConcurrentSources).clamp(
      1,
      maxConcurrentSources,
    );
    final workerCount = tasks.length < limit ? tasks.length : limit;
    final workers = Future.wait(List.generate(workerCount, (_) => worker()));
    if (cancellation == null) {
      await workers;
    } else {
      await Future.any<Object?>([
        workers.then<Object?>((_) => null),
        cancellation.whenCancelled.then<Object?>((_) => null),
      ]);
    }

    if (cancellation?.isCancelled == true) {
      return AggregatedNovelSearchResponse(
        entries: const [],
        failures: List.unmodifiable(failures),
      );
    }

    // Stable provider order within each of the three match ranks.
    final ranked = List.generate(3, (_) => <AggregatedNovelSearchEntry>[]);
    final seen = <String>{};
    for (final outcome in outcomes) {
      if (outcome == null) continue;
      if (outcome.failure case final failure?) failures.add(failure);
      for (final entry in outcome.entries) {
        if (seen.add(entry.identityKey)) {
          ranked[entry.exactMatchRank(query)].add(entry);
        }
      }
    }
    return AggregatedNovelSearchResponse(
      entries: List.unmodifiable(ranked.expand((bucket) => bucket)),
      failures: List.unmodifiable(failures),
    );
  }
}

/// Keep the source's short stage/HTTP diagnostic. Do not expose request URLs
/// or raw network exceptions in the list of failed sources.
String novelSourceError(Object error) {
  if (error is StateError) {
    final message = error.message.trim();
    if (message.length <= 160 &&
        RegExp(r'[\u4e00-\u9fff]').hasMatch(message) &&
        !message.contains('://')) {
      return message;
    }
  }
  return userFacingError(error);
}

_SourceOutcome _failedOutcome(_SourceTask task, Object error) => _SourceOutcome(
  entries: const [],
  failure: AggregatedNovelSearchFailure(
    target: task.target,
    sourceLabel: task.sourceLabel,
    message: novelSourceError(error),
  ),
);

class _SourceTask {
  const _SourceTask(this.target, this.sourceLabel, this.run);

  final NovelSearchTarget target;
  final String sourceLabel;
  final Future<List<AggregatedNovelSearchEntry>> Function() run;
}

class _SourceOutcome {
  const _SourceOutcome({required this.entries, this.failure});

  final List<AggregatedNovelSearchEntry> entries;
  final AggregatedNovelSearchFailure? failure;
}

class _SourcePermitPool {
  _SourcePermitPool(this.limit);

  final int limit;
  final Queue<_SourcePermitWaiter> _waiters = Queue<_SourcePermitWaiter>();
  int _activeRequests = 0;

  int get activeRequests => _activeRequests;

  int get queuedRequests => _waiters.length;

  Future<_SourcePermit?> acquire({
    required AggregatedNovelSearchCancellation? cancellation,
    required Duration timeout,
  }) {
    if (cancellation?.isCancelled == true) return Future.value(null);
    if (_activeRequests < limit) {
      _activeRequests++;
      return Future.value(_SourcePermit(this));
    }

    final waiter = _SourcePermitWaiter(cancellation);
    _waiters.addLast(waiter);
    waiter.timer = Timer(timeout, () {
      if (waiter.completer.isCompleted) return;
      _waiters.remove(waiter);
      waiter.completer.completeError(TimeoutException('等待来源并发名额超时', timeout));
    });
    cancellation?.whenCancelled.then((_) {
      if (waiter.completer.isCompleted) return;
      _waiters.remove(waiter);
      waiter.timer?.cancel();
      waiter.completer.complete(null);
    });
    return waiter.completer.future;
  }

  void _release() {
    while (_waiters.isNotEmpty) {
      final waiter = _waiters.removeFirst();
      waiter.timer?.cancel();
      if (waiter.cancellation?.isCancelled == true) {
        if (!waiter.completer.isCompleted) waiter.completer.complete(null);
        continue;
      }
      if (!waiter.completer.isCompleted) {
        // Transfer the existing slot without lowering the active count.
        waiter.completer.complete(_SourcePermit(this));
        return;
      }
    }
    _activeRequests--;
  }
}

class _SourcePermitWaiter {
  _SourcePermitWaiter(this.cancellation);

  final AggregatedNovelSearchCancellation? cancellation;
  final Completer<_SourcePermit?> completer = Completer<_SourcePermit?>();
  Timer? timer;
}

class _SourcePermit {
  _SourcePermit(this._pool);

  final _SourcePermitPool _pool;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _pool._release();
  }
}

String _exactText(String value) => value.trim().toLowerCase();
