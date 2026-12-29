import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/book_comment.dart';
import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../services/aggregated_novel_search.dart';
import '../services/drama_feature_preferences.dart';
import '../services/legado_book_service.dart';
import '../services/legado_candidates.dart';
import '../services/legado_reader_bridge.dart';
import '../services/legado_source_store.dart';
import '../services/legado_switch.dart';
import '../services/legado_webview_client.dart';
import '../services/plugin_media_router.dart';
import '../services/search_history_store.dart';
import '../services/shelf_store.dart';
import '../widgets/app_refresh_indicator.dart';
import '../widgets/book_export_dialog.dart';
import '../widgets/book_source_switcher.dart';
import '../widgets/detail/detail_reviews_sheet.dart';
import '../widgets/detail/legado_book_directory.dart';
import '../widgets/expressive/expressive_feedback.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/legado_cache_sheet.dart';
import '../widgets/legado_search_scope.dart';
import '../widgets/legado_switch_sheet.dart';
import '../widgets/search/expressive_search.dart' show DetailedSearchSkeleton;
import '../widgets/shelf/shelf_cover_image.dart';
import 'legado_source_manager_page.dart';
import 'plugin_novel_pages.dart';
import 'search_page.dart';
import 'shuqi_detail_page.dart';

/// Home body displayed when a Legado JSON book source is selected as the active
/// first-class book source. Shows explore channels (`exploreUrl`), quick search,
/// and explicit degradation when explore is unsupported or the source fails.
class LegadoSourceHomeBody extends StatefulWidget {
  const LegadoSourceHomeBody({
    super.key,
    required this.source,
    this.exploreLoader,
  });

  final Future<List<LegadoBookItem>> Function(
    LegadoBookSource source,
    String url,
  )?
  exploreLoader;

  final LegadoBookSource source;

  @override
  State<LegadoSourceHomeBody> createState() => _LegadoSourceHomeBodyState();
}

class _LegadoSourceHomeBodyState extends State<LegadoSourceHomeBody> {
  List<LegadoExploreChannel> _channels = const [];
  int _selectedChannel = 0;
  int _request = 0;
  List<LegadoBookItem> _books = const [];
  // 空列表也是已完成加载的频道，下拉时仍需保留可滚动的刷新视图。
  bool _hasResult = false;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initExplore();
  }

  @override
  void didUpdateWidget(covariant LegadoSourceHomeBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.source;
    final source = widget.source;
    if (previous.sourceId != source.sourceId ||
        previous.exploreUrl != source.exploreUrl ||
        previous.supportsExplore != source.supportsExplore ||
        previous.ruleExplore != source.ruleExplore ||
        previous.ruleSearch != source.ruleSearch) {
      _initExplore();
    }
  }

  Future<void> _initExplore() async {
    final request = ++_request;
    // Verification or a same-address edit can replace the channel list.
    // Never show a previous channel's content under new rules.
    setState(() {
      _channels = const [];
      _selectedChannel = 0;
      _hasResult = false;
      _books = const [];
      _loading = widget.source.supportsExplore;
      _error = null;
    });
    if (!_loading) return;
    try {
      final ch = await LegadoBookService.instance.parseExploreChannels(
        widget.source,
      );
      if (!mounted || request != _request) return;
      _channels = ch;
      if (ch.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      await _loadChannel(0);
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadChannel(int index) async {
    if (index < 0 || index >= _channels.length) return;
    final request = ++_request;
    final refreshing = _selectedChannel == index && _hasResult;
    setState(() {
      if (index != _selectedChannel) {
        _books = const [];
        _hasResult = false;
      }
      _selectedChannel = index;
      _loading = true;
      _error = null;
    });
    try {
      final list =
          await (widget.exploreLoader ?? LegadoBookService.instance.explore)(
            widget.source,
            _channels[index].url,
          );
      if (!mounted || request != _request) return;
      setState(() {
        _books = list;
        _hasResult = true;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      if (refreshing) showRefreshFailure(context);
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final src = widget.source;
    final page = CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: _header(context, src)),
        if (_channels.isNotEmpty)
          PinnedHeaderSliver(child: _channelBar(context)),
        if (_hasResult)
          _booksSliver(src)
        else
          SliverFillRemaining(
            hasScrollBody: false,
            child: _status(context, src),
          ),
      ],
    );
    if (_channels.isEmpty) return page;
    return AppRefreshIndicator(
      key: ValueKey((src.sourceId, _selectedChannel)),
      loading: _loading,
      onRefresh: () => _loadChannel(_selectedChannel),
      child: page,
    );
  }

  Widget _channelBar(BuildContext context) {
    final channels = _channels;
    final theme = Theme.of(context);
    void select(int index) {
      if (!mounted || !identical(channels, _channels)) return;
      if (_loading && _selectedChannel == index) return;
      _loadChannel(index);
    }

    return Material(
      color: theme.scaffoldBackgroundColor,
      child: Row(
        children: [
          Expanded(
            child: DefaultTabController(
              length: channels.length,
              initialIndex: _selectedChannel,
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                onTap: select,
                tabs: [
                  for (final channel in channels)
                    Tab(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.sizeOf(context).width * .6,
                        ),
                        child: Text(
                          channel.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (channels.length > 1)
            PopupMenuButton<int>(
              tooltip: '全部发现频道',
              icon: const Icon(Icons.grid_view_rounded),
              initialValue: _selectedChannel,
              onSelected: select,
              itemBuilder: (_) => [
                for (final (index, channel) in channels.indexed)
                  CheckedPopupMenuItem(
                    value: index,
                    checked: index == _selectedChannel,
                    child: Text(channel.title),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, LegadoBookSource src) {
    final cs = Theme.of(context).colorScheme;
    final check = LegadoSourceStore.instance.checkResultOf(src.sourceId);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: cs.secondaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.code, size: 18, color: cs.secondary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Legado 书源：${src.bookSourceName}'
                        '${src.bookSourceGroup.isEmpty ? '' : ' · ${src.bookSourceGroup}'}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton(
                      onPressed: () => showBookSourceSwitcherSheet(context),
                      child: const Text('切换'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (src.supportsSearch)
                      ActionChip(
                        avatar: const Icon(Icons.search, size: 16),
                        label: const Text('搜索本书源'),
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  LegadoSearchPage(initialSource: src),
                            ),
                          );
                        },
                      ),
                    ActionChip(
                      avatar: const Icon(Icons.manage_search, size: 16),
                      label: const Text('聚合搜索'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const LegadoSearchPage(),
                          ),
                        );
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.public, size: 16),
                      label: const Text('WebView 验证'),
                      onPressed: () async {
                        try {
                          await LegadoWebViewClient.fetch(
                            source: src,
                            url: src.bookSourceUrl,
                            title: '${src.bookSourceName} · 网页验证',
                            interactive: true,
                          );
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                '「${src.bookSourceName}」WebView 验证与独立 Cookie 已同步',
                              ),
                            ),
                          );
                          if (src.supportsExplore) _initExplore();
                        } catch (e) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(
                            context,
                          ).showSnackBar(SnackBar(content: Text('$e')));
                        }
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.tune, size: 16),
                      label: const Text('书源管理'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const LegadoSourceManagerPage(),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (check != null && !check.ok)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                border: Border.all(color: Colors.red.withValues(alpha: 0.4)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber, color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '该书源最近校验失效（${check.stage}）：${check.message}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.red.shade800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _status(BuildContext context, LegadoBookSource src) {
    final cs = Theme.of(context).colorScheme;
    if (!src.supportsExplore ||
        (_channels.isEmpty && !_loading && _error == null)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 110),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.explore_off_outlined,
                size: 46,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                '当前 Legado 书源未配置「发现」频道',
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                src.supportsSearch
                    ? '可以直接搜索「${src.bookSourceName}」，或切换其他书源。'
                    : '可以使用聚合搜索，或切换其他书源。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (src.supportsSearch)
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                LegadoSearchPage(initialSource: src),
                          ),
                        );
                      },
                      icon: const Icon(Icons.search),
                      label: const Text('搜索本书源'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () =>
                        LegadoSourceStore.instance.setActiveSource(null),
                    icon: const Icon(Icons.restore),
                    label: const Text('切回默认书源'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 110),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off, size: 44, color: Colors.red.shade400),
            const SizedBox(height: 10),
            Text(
              '书源「${src.bookSourceName}」加载失败（已降级）',
              style: Theme.of(context).textTheme.titleSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              _error!,
              style: Theme.of(context).textTheme.bodySmall,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              children: [
                FilledButton.tonal(
                  onPressed: _channels.isEmpty
                      ? _initExplore
                      : () => _loadChannel(_selectedChannel),
                  child: const Text('重试'),
                ),
                OutlinedButton(
                  onPressed: () =>
                      LegadoSourceStore.instance.setActiveSource(null),
                  child: const Text('切回默认书源'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _booksSliver(LegadoBookSource src) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      sliver: SliverList.separated(
        itemCount: _books.isEmpty ? 1 : _books.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (ctx, i) {
          if (_books.isEmpty) {
            return const Padding(
              padding: EdgeInsets.only(top: 100),
              child: Center(child: Text('该频道暂无书籍，可下拉刷新')),
            );
          }
          final b = _books[i];
          return Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  if (b.author.isNotEmpty) b.author,
                  if (b.kind.isNotEmpty) b.kind,
                  if (b.lastChapter.isNotEmpty) b.lastChapter,
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.push(
                  ctx,
                  MaterialPageRoute<void>(
                    builder: (_) => LegadoBookDetailPage(source: src, book: b),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// Search page for a specific Legado book source or aggregated search across
/// all enabled Legado sources, displaying explicit degradation notices for any
/// failing/invalid sources.
class LegadoSearchPage extends StatefulWidget {
  const LegadoSearchPage({
    super.key,
    this.initialSource,
    this.initialQuery = '',
    this.searchService,
  });

  final LegadoBookSource? initialSource;
  final String initialQuery;
  final AggregatedNovelSearchService? searchService;

  @override
  State<LegadoSearchPage> createState() => _LegadoSearchPageState();
}

class _LegadoSearchPageState extends State<LegadoSearchPage> {
  late final _ctrl = TextEditingController(text: widget.initialQuery);
  List<AggregatedNovelSearchEntry> _results = const [];
  List<AggregatedNovelSearchFailure> _failures = const [];
  final _groupIndex = NovelSearchGroups();
  int _indexedCount = 0;
  (bool, bool)? _indexedFilters;
  List<AggregatedNovelSearchCandidateGroup>? _sorted;
  Map<ValueKey<String>, int> _indices = const {};
  int? _retryOriginalTotal;
  AggregatedNovelSearchCancellation? _cancellation;
  int _searchGeneration = 0;
  String _searchedQuery = '';
  RegExp? _highlightPattern;
  bool _exactOnly = false;
  bool _searching = false;
  bool _hasSearched = false;
  int _completed = 0;
  int _total = 0;
  int _failed = 0;
  String? _group;
  late LegadoBookSource? _source = widget.initialSource;
  int _parallelism = 6;
  List<String> _history = const [];
  int _historyGeneration = 0;

  Future<void> _updateHistory(Future<List<String>> operation) async {
    final generation = ++_historyGeneration;
    try {
      final items = await operation;
      if (mounted && generation == _historyGeneration) {
        setState(() => _history = items);
      }
    } catch (error) {
      debugPrint('搜索历史不可用，$error');
      if (mounted && generation == _historyGeneration) {
        showAppNotice(context, '搜索历史暂不可用');
      }
    }
  }

  Future<void> _confirmClearHistory() async {
    FocusScope.of(context).unfocus();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AppConfirmDialog(
        title: '清空搜索历史',
        content: const Text('将清空搜索页和聚合搜索共用的全部记录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _updateHistory(
      SearchHistoryStore.instance.clear().then((_) => const <String>[]),
    );
  }

  void _changeScope(String scope) {
    final query = _ctrl.text.trim();
    if (scope == 'fanqie' || scope == 'shuqi') {
      _cancellation?.cancel();
      ++_searchGeneration;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(
          builder: (_) => SearchPage(
            initialQuery: query,
            initialShuqi: scope == 'shuqi',
            fromAggregate: true,
          ),
        ),
      );
      return;
    }
    _onQueryChanged();
    setState(() {
      _source = scope.startsWith('source:')
          ? LegadoSourceStore.instance.findByUrl(scope.substring(7))
          : null;
      _group = scope.startsWith('group:') ? scope.substring(6) : null;
    });
    if (query.isNotEmpty) unawaited(_doSearch());
  }

  final _expanded = <String>{};
  final _openedDuringSearch = <String, LegadoBookItem>{};
  Map<String, int>? _pinnedOrder;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _doSearch();
      });
    } else {
      unawaited(_updateHistory(SearchHistoryStore.instance.load()));
    }
  }

  @override
  void dispose() {
    _cancellation?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    // Results belong to the committed query, never to the text currently in
    // the field. Invalidate the generation before a provider can complete.
    _cancellation?.cancel();
    _cancellation = null;
    ++_searchGeneration;
    setState(() {
      _searching = false;
      _hasSearched = false;
      _searchedQuery = '';
      _highlightPattern = null;
      _total = _completed = _failed = 0;
      _pinnedOrder = null;
      _replaceResults(const []);
      _failures = const [];
      _retryOriginalTotal = null;
      _expanded.clear();
      _openedDuringSearch.clear();
    });
  }

  void _replaceResults(List<AggregatedNovelSearchEntry> entries) {
    _results = entries;
    _groupIndex.clear();
    _indexedCount = 0;
    _sorted = null;
    _indices = const {};
  }

  Future<void> _doSearch({bool retry = false}) async {
    final kw = _ctrl.text.trim();
    if (kw.isEmpty || !mounted) return;
    if (retry && (_searching || kw != _searchedQuery || _failures.isEmpty)) {
      return;
    }
    FocusScope.of(context).unfocus();
    if (!retry) unawaited(_updateHistory(SearchHistoryStore.instance.add(kw)));
    _cancellation?.cancel();
    final cancellation = AggregatedNovelSearchCancellation();
    _cancellation = cancellation;
    final generation = ++_searchGeneration;

    setState(() {
      _searching = true;
      _hasSearched = true;
      _searchedQuery = kw;
      _highlightPattern = RegExp(
        RegExp.escape(kw),
        caseSensitive: false,
        unicode: true,
      );
      _retryOriginalTotal = retry ? _total : null;
      if (!retry) {
        _replaceResults([]);
        _pinnedOrder = null;
        _expanded.clear();
        _failures = const [];
      }
      _openedDuringSearch.clear();
      _total = _completed = _failed = 0;
    });

    try {
      final src = _source;
      final group = _group;
      if (src != null && !src.supportsSearch) {
        throw StateError('未配置搜索规则');
      }
      final engine =
          widget.searchService ??
          AggregatedNovelSearchService(
            legadoCatalogLoader: src == null ? null : () async => [src],
          );
      final response = await engine.search(
        kw,
        cancellation: cancellation,
        onlyFailures: retry ? _failures : null,
        parallelism: _parallelism,
        legadoOnly: group != null || src != null,
        includeLegado: (item) =>
            (group == null || item.groups.contains(group)) &&
            (src == null || item.sourceId == src.sourceId),
        onProgress: (done, count, rows, failed) {
          if (!mounted || generation != _searchGeneration) return;
          setState(() {
            _completed = done;
            _total = count;
            _failed = failed;
            // Commit retries atomically so cancellation leaves the original
            // list, failed targets and scroll position intact.
            if (!retry) _results.addAll(rows);
          });
        },
      );

      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        if (retry) {
          final previousTasks = _failures
              .where((item) => item.target?.id != null)
              .length;
          _completed = _total =
              _retryOriginalTotal! + (_total - previousTasks).clamp(0, _total);
          _retryOriginalTotal = null;
          _replaceResults([..._results, ...response.entries]);
        } else {
          _replaceResults(response.entries);
        }
        _failures = response.failures;
        _failed = _failures.length;
        _searching = false;
      });
      // A reader can open a fast result while other sources are still
      // returning. Keep those later editions available on the next switch.
      for (final book in _openedDuringSearch.values) {
        _rememberCandidates(book);
      }
      _openedDuringSearch.clear();
    } catch (error) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        if (retry) {
          _restoreRetry();
        } else {
          _failures = [
            AggregatedNovelSearchFailure(
              sourceLabel: _source?.bookSourceName ?? '搜索',
              message: novelSourceError(error),
            ),
          ];
        }
        _searching = false;
      });
      if (retry) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('重试失败：${novelSourceError(error)}')),
        );
      }
    }
  }

  void _restoreRetry() {
    if (_retryOriginalTotal case final total?) {
      _completed = _total = total;
      _failed = _failures.length;
      _retryOriginalTotal = null;
    }
  }

  void _cancelSearch() {
    if (!_searching) return;
    _cancellation?.cancel();
    ++_searchGeneration;
    setState(() {
      _restoreRetry();
      _searching = false;
    });
  }

  void _rememberCandidates(LegadoBookItem book) {
    unawaited(
      LegadoCandidates.save(
        book,
        _results.map((e) => e.legadoBook).whereType<LegadoBookItem>(),
      ).catchError((Object error) => debugPrint('候选书源保存失败，$error')),
    );
  }

  void _openResult(BuildContext context, AggregatedNovelSearchEntry entry) {
    switch (entry.kind) {
      case AggregatedNovelSourceKind.officialPlugin:
      case AggregatedNovelSourceKind.thirdPartyPlugin:
        final plugin = entry.plugin!;
        final book = entry.pluginBook!;
        if (!allowsPluginMedia(book.category, book.tags)) return;
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => PluginNovelDetailPage(
              plugin: plugin,
              bookId: book.bookId,
              initialTitle: book.title,
              initialItem: book,
            ),
          ),
        );
        break;
      case AggregatedNovelSourceKind.shuqi:
        final item = entry.mediaItem!;
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => ShuqiDetailPage(
              bookId: item.id,
              initialTitle: item.title,
              initialCover: item.cover,
            ),
          ),
        );
        break;
      case AggregatedNovelSourceKind.legado:
        final book = entry.legadoBook!;
        if (_searching) _openedDuringSearch[entry.identityKey] = book;
        _rememberCandidates(book);
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => LegadoBookDetailPage(
              source: entry.legadoSource!,
              book: entry.legadoBook!,
            ),
          ),
        );
        break;
    }
  }

  MediaItem _shelfItemFor(AggregatedNovelSearchEntry entry) =>
      switch (entry.kind) {
        AggregatedNovelSourceKind.officialPlugin ||
        AggregatedNovelSourceKind.thirdPartyPlugin =>
          entry.pluginBook!.toMediaItem(
            kind: pluginChannelToKind('novel'),
            source: entry.plugin!.id,
          ),
        AggregatedNovelSourceKind.shuqi => entry.mediaItem!,
        AggregatedNovelSourceKind.legado => LegadoReaderBridge.toShelfMediaItem(
          entry.legadoSource!,
          entry.legadoBook!,
        ),
      };

  Widget _emptyResults(BuildContext context) {
    if (_searching) {
      return ListView.builder(
        itemCount: 4,
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        itemBuilder: (_, _) => const DetailedSearchSkeleton(),
      );
    }
    if (!_hasSearched && _ctrl.text.trim().isEmpty) {
      if (_history.isNotEmpty) {
        return _NovelSearchHistory(
          history: _history,
          onClear: _confirmClearHistory,
          onRemove: (word) =>
              _updateHistory(SearchHistoryStore.instance.remove(word)),
          onPick: (word) {
            _ctrl.value = TextEditingValue(
              text: word,
              selection: TextSelection.collapsed(offset: word.length),
            );
            _doSearch();
          },
        );
      }
      final source = _source;
      final sources = source == null
          ? LegadoSourceStore.instance.enabledSources
          : [source];
      final count = sources
          .where(
            (s) =>
                s.enabled &&
                s.bookSourceType == 0 &&
                s.supportsSearch &&
                (_group == null || s.groups.contains(_group)),
          )
          .length;
      final theme = Theme.of(context);
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.menu_book_outlined,
                size: 38,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text('搜书名或作者', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                '当前范围内有 $count 个可搜索的社区书源',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
    }
    return Center(
      child: Text(
        !_hasSearched
            ? '搜索词已变化，请重新搜索'
            : _exactOnly
            ? '没有标题或作者与搜索词完全一致的结果'
            : '未搜索到匹配书籍',
        textAlign: TextAlign.center,
      ),
    );
  }

  TextSpan _highlight(String text, Color accent) {
    final match = _highlightPattern?.firstMatch(text);
    if (match == null) return TextSpan(text: text);
    return TextSpan(
      children: [
        TextSpan(text: text.substring(0, match.start)),
        TextSpan(
          text: match.group(0),
          style: TextStyle(color: accent, fontWeight: FontWeight.bold),
        ),
        TextSpan(text: text.substring(match.end)),
      ],
    );
  }

  Widget _resultList(
    List<AggregatedNovelSearchCandidateGroup> groups, {
    required IndexedWidgetBuilder itemBuilder,
  }) {
    final indices = _indices;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth != 0) return false;
        // Keep new matches below the rows being read until the list is idle
        // at the top, even if the final provider finishes during the drag.
        if (notification is ScrollStartNotification) {
          _pinnedOrder ??= indices.map(
            (key, index) => MapEntry(key.value, index),
          );
        } else if (notification is ScrollEndNotification &&
            notification.metrics.extentBefore == 0 &&
            _pinnedOrder != null) {
          setState(() {
            _pinnedOrder = null;
            _sorted = null;
          });
        }
        return false;
      },
      child: ValueListenableBuilder<int>(
        valueListenable: ShelfStore.instance.listenable,
        builder: (context, _, _) => ListView.separated(
          padding: const EdgeInsets.all(12),
          itemCount: groups.length,
          findItemIndexCallback: (key) => indices[key],
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: itemBuilder,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DramaFeaturePreferences.visibility,
    builder: (context, _, _) => _buildResults(context),
  );

  List<AggregatedNovelSearchCandidateGroup> _visibleGroups() {
    final filters = (_exactOnly, DramaFeaturePreferences.visible);
    if (_indexedFilters != filters) {
      _indexedFilters = filters;
      _replaceResults(_results);
    }
    // Filter before grouping to keep hidden editions out of the chooser.
    // Index only new rows. Progress-only frames reuse the order and indices.
    while (_indexedCount < _results.length) {
      final entry = _results[_indexedCount++];
      final book = entry.pluginBook;
      if (book != null && !allowsPluginMedia(book.category, book.tags)) {
        continue;
      }
      if (_exactOnly && entry.exactMatchField(_searchedQuery) == null) continue;
      final key = _groupIndex.add(entry);
      final order = _pinnedOrder;
      if (order != null) order.putIfAbsent(key, () => order.length);
      _sorted = null;
    }
    if (_sorted case final cached?) return cached;
    final candidateGroups = _groupIndex.values.toList();
    if (candidateGroups.length > 1) {
      final q = _searchedQuery.toLowerCase();
      int score(AggregatedNovelSearchCandidateGroup g) {
        final name = g.title.toLowerCase();
        return name == q
            ? 5
            : g.author.toLowerCase() == q
            ? 4
            : name.startsWith(q)
            ? 3
            : name.contains(q)
            ? 2
            : 1;
      }

      final order = _pinnedOrder;
      final ranks = {
        for (final (index, group) in candidateGroups.indexed)
          group: (
            position: order?[group.key] ?? order?.length ?? 0,
            score: score(group),
            index: index,
          ),
      };
      candidateGroups.sort((a, b) {
        final left = ranks[a]!;
        final right = ranks[b]!;
        final position = left.position.compareTo(right.position);
        if (position != 0) return position;
        final byScore = right.score.compareTo(left.score);
        if (byScore != 0) return byScore;
        final count = b.candidates.length.compareTo(a.candidates.length);
        return count != 0 ? count : left.index.compareTo(right.index);
      });
    }
    _indices = {
      for (final (index, group) in candidateGroups.indexed)
        ValueKey(group.key): index,
    };
    return _sorted = candidateGroups;
  }

  Future<void> _showFailures() async {
    final failures = _failures;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (context) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text('搜索失败的来源（${failures.length}）'),
              trailing: IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: failures.length,
                itemBuilder: (context, index) {
                  final failure = failures[index];
                  final id = failure.target?.id;
                  final host =
                      failure.target?.provider == NovelSearchProvider.legado &&
                          id != null
                      ? Uri.tryParse(id)?.host
                      : null;
                  return ListTile(
                    title: Text(failure.sourceLabel),
                    subtitle: Text(
                      [
                        if (host != null && host.isNotEmpty) host,
                        failure.message,
                      ].join('\n'),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResults(BuildContext context) {
    final palette = HomePalette.of(context);
    final candidateGroups = _visibleGroups();

    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        toolbarHeight: 56,
        leadingWidth: 48,
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.maybePop(context),
          icon: Icon(LucideIcons.chevron_left, size: 22, color: palette.ink),
        ),
        titleSpacing: 0,
        title: Container(
          constraints: const BoxConstraints(minHeight: 40),
          margin: const EdgeInsets.only(right: homeGutter),
          decoration: BoxDecoration(
            color: palette.searchBar,
            borderRadius: BorderRadius.circular(20),
          ),
          child: TextField(
            key: const Key('search-input'),
            controller: _ctrl,
            autofocus: widget.initialQuery.trim().isEmpty,
            textInputAction: TextInputAction.search,
            onChanged: (_) => _onQueryChanged(),
            onSubmitted: (_) => _doSearch(),
            style: TextStyle(fontSize: 14, color: palette.ink),
            decoration: InputDecoration(
              isDense: true,
              hintText: _source != null
                  ? '在「${_source!.bookSourceName}」中搜索'
                  : '书名或作者',
              hintStyle: TextStyle(fontSize: 13.5, color: palette.muted),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 10,
              ),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              suffixIconConstraints: const BoxConstraints(minWidth: 48),
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _ctrl,
                builder: (context, value, _) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (value.text.isNotEmpty)
                      IconButton(
                        tooltip: '清空',
                        onPressed: () {
                          _ctrl.clear();
                          _onQueryChanged();
                        },
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 36,
                          height: 36,
                        ),
                        icon: Icon(
                          LucideIcons.x,
                          size: 16,
                          color: palette.muted,
                        ),
                      ),
                    TextButton(
                      onPressed: _searching ? _cancelSearch : _doSearch,
                      style: TextButton.styleFrom(
                        foregroundColor: palette.accentText,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: const Size(48, 40),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        _searching ? '取消' : '搜索',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: LegadoSearchScopeButton(
                    current: _source != null
                        ? 'source:${_source!.sourceId}'
                        : _group != null
                        ? 'group:$_group'
                        : 'all',
                    onSelected: _changeScope,
                    child: SizedBox(
                      height: 48,
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              _source?.bookSourceName ?? _group ?? '聚合搜索',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          const Icon(Icons.arrow_drop_down),
                        ],
                      ),
                    ),
                  ),
                ),
                Tooltip(
                  message: '只显示书名或作者完全匹配的结果',
                  child: FilterChip(
                    key: const Key('novel-search-exact-only-mode'),
                    label: const Text('精确匹配'),
                    selected: _exactOnly,
                    onSelected: (value) => setState(() {
                      _pinnedOrder = null;
                      _exactOnly = value;
                    }),
                  ),
                ),
                if (_source == null)
                  PopupMenuButton<int>(
                    tooltip: '搜索并发数',
                    icon: const Icon(Icons.tune, size: 21),
                    initialValue: _parallelism,
                    itemBuilder: (_) => [
                      for (final n in [1, 2, 4, 6])
                        CheckedPopupMenuItem(
                          value: n,
                          checked: n == _parallelism,
                          child: Text('同时搜索 $n 个来源'),
                        ),
                    ],
                    onSelected: (value) {
                      if (value == _parallelism) return;
                      setState(() => _parallelism = value);
                      // Keep an in-flight retry scoped to its failed sources.
                      // The new limit applies to the next search or retry.
                      if (_searching && _retryOriginalTotal == null) {
                        unawaited(_doSearch());
                      }
                    },
                  ),
              ],
            ),
          ),
          if (_total > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '共 ${candidateGroups.length} 本  ·  ${_retryOriginalTotal == null ? "" : "重试 "}$_completed/$_total 个来源${_failed == 0 ? "" : "  ·  失败 $_failed"}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          if (_searching)
            LinearProgressIndicator(
              value: _total == 0 ? null : _completed / _total,
            ),
          if (!_searching && _failures.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: _showFailures,
                    icon: const Icon(Icons.info_outline, size: 18),
                    label: const Text('查看失败来源'),
                  ),
                  if (_failures.any((item) => item.target != null))
                    TextButton.icon(
                      onPressed: () => _doSearch(retry: true),
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('仅重试失败项'),
                    ),
                ],
              ),
            ),
          Expanded(
            child: candidateGroups.isEmpty
                ? _emptyResults(context)
                : _resultList(
                    candidateGroups,
                    itemBuilder: (ctx, i) {
                      final group = candidateGroups[i];
                      final first = group.candidates.firstWhere(
                        (e) =>
                            ShelfStore.instance.containsItem(_shelfItemFor(e)),
                        orElse: () => group.candidates.first,
                      );
                      final compact =
                          group.candidates.length > 1 &&
                          group.candidates.every((e) => e.legadoBook != null);
                      final groupKey = group.key;
                      final expanded = _expanded.contains(groupKey);
                      final cover = first.coverUrl.isEmpty
                          ? group.coverUrl
                          : first.coverUrl;
                      final intro =
                          (first.intro.isEmpty ? group.intro : first.intro)
                              .trim()
                              .replaceAll(RegExp(r'[\r\n]+'), ' ');
                      // Borrow missing display metadata only. Opening a
                      // card still uses the selected edition's identity.
                      String summary(
                        String Function(AggregatedNovelSearchEntry) read,
                      ) {
                        final preferred = read(first).trim();
                        if (!compact || preferred.isNotEmpty) return preferred;
                        for (final entry in group.candidates) {
                          final value = read(entry).trim();
                          if (value.isNotEmpty) return value;
                        }
                        return '';
                      }

                      final words = summary(
                        (e) => e.legadoBook?.wordCount ?? '',
                      );
                      final category = summary((e) => e.category);
                      final latest = summary((e) => e.latestChapter);
                      final meta = [
                        if (group.author.isNotEmpty) group.author,
                        if (compact && category.isNotEmpty) category,
                        if (words.isNotEmpty) words,
                      ].join(' · ');
                      return Card(
                        key: ValueKey(groupKey),
                        margin: EdgeInsets.zero,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            InkWell(
                              onTap: () => _openResult(ctx, first),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  14,
                                  16,
                                  8,
                                ),
                                child: Row(
                                  children: [
                                    if (cover.isNotEmpty) ...[
                                      ShelfCoverImage(
                                        item: _shelfItemFor(
                                          first,
                                        ).copyWith(cover: cover),
                                        width: 58,
                                        height: 80,
                                        radius: 6,
                                      ),
                                      const SizedBox(width: 12),
                                    ],
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text.rich(
                                            _highlight(
                                              group.title,
                                              palette.accentText,
                                            ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(
                                              context,
                                            ).textTheme.titleMedium,
                                          ),
                                          if (meta.isNotEmpty) ...[
                                            const SizedBox(height: 2),
                                            Text.rich(
                                              _highlight(
                                                meta,
                                                palette.accentText,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(
                                                context,
                                              ).textTheme.bodySmall,
                                            ),
                                          ],
                                          if (intro.isNotEmpty)
                                            Text(
                                              intro,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(
                                                context,
                                              ).textTheme.bodySmall,
                                            ),
                                          if (compact && latest.isNotEmpty)
                                            Text(
                                              latest,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (compact)
                              TextButton.icon(
                                icon: Icon(
                                  expanded
                                      ? Icons.expand_less
                                      : Icons.expand_more,
                                ),
                                onPressed: () => setState(() {
                                  if (!_expanded.remove(groupKey)) {
                                    _expanded.add(groupKey);
                                  }
                                }),
                                label: Text(
                                  '${group.candidates.length} 个书源 · ${first.sourceLabel}${ShelfStore.instance.containsItem(_shelfItemFor(first)) ? " · 已在书架" : ""}',
                                ),
                              ),
                            if (!compact || expanded)
                              for (final entry in group.candidates)
                                _NovelSearchCandidateRow(
                                  entry: entry,
                                  exactField: entry.exactMatchField(
                                    _searchedQuery,
                                  ),
                                  inShelf: ShelfStore.instance.containsItem(
                                    _shelfItemFor(entry),
                                  ),
                                  onTap: () => _openResult(ctx, entry),
                                ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _NovelSearchHistory extends StatefulWidget {
  const _NovelSearchHistory({
    required this.history,
    required this.onPick,
    required this.onRemove,
    required this.onClear,
  });

  final List<String> history;
  final ValueChanged<String> onPick;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;

  @override
  State<_NovelSearchHistory> createState() => _NovelSearchHistoryState();
}

class _NovelSearchHistoryState extends State<_NovelSearchHistory> {
  bool _expanded = false;
  bool _overflows = false;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        16,
        4,
        16,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '最近搜索',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (widget.history.length > 1 && (_expanded || _overflows))
              IconButton(
                tooltip: _expanded ? '收起搜索历史' : '展开搜索历史',
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
              ),
            IconButton(
              tooltip: '清空最近搜索',
              onPressed: widget.onClear,
              icon: const Icon(Icons.delete_outline, size: 20),
            ),
          ],
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final chips = [
              for (final word in widget.history)
                Semantics(
                  onLongPressHint: '删除这条搜索记录',
                  child: Material(
                    color: palette.soft,
                    shape: const StadiumBorder(),
                    child: InkWell(
                      customBorder: const StadiumBorder(),
                      onTap: () => widget.onPick(word),
                      onLongPress: () => widget.onRemove(word),
                      child: Container(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth,
                          minHeight: 44,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            word,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ];
            if (_expanded) {
              return Wrap(spacing: 8, runSpacing: 6, children: chips);
            }
            return NotificationListener<ScrollMetricsNotification>(
              onNotification: (notification) {
                final overflow = notification.metrics.maxScrollExtent > 0;
                if (_overflows != overflow) {
                  setState(() => _overflows = overflow);
                }
                return false;
              },
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(spacing: 8, children: chips),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _NovelSearchCandidateRow extends StatelessWidget {
  const _NovelSearchCandidateRow({
    required this.entry,
    required this.exactField,
    required this.inShelf,
    required this.onTap,
  });

  final AggregatedNovelSearchEntry entry;
  final AggregatedNovelExactMatchField? exactField;
  final bool inShelf;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                _NovelSearchSourceBadge(
                  text: entry.sourceLabel,
                  maxWidth: (constraints.maxWidth - 32) * 0.66,
                ),
                if (exactField case final field?)
                  _NovelSearchExactBadge(field: field),
                if (inShelf) const _NovelSearchShelfBadge(),
              ],
            ),
            const SizedBox(height: 4),
            if (entry.category.isNotEmpty || entry.latestChapter.isNotEmpty)
              Text(
                [
                  if (entry.category.isNotEmpty) entry.category,
                  if (entry.latestChapter.isNotEmpty) entry.latestChapter,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            Text(
              '来源 ID：${entry.sourceId}  ·  条目 ID：${entry.candidateId}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    ),
  );
}

class _NovelSearchSourceBadge extends StatelessWidget {
  const _NovelSearchSourceBadge({required this.text, required this.maxWidth});

  final String text;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxWidth),
    child: DecoratedBox(
      key: ValueKey('novel-search-source-${text.hashCode}'),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
  );
}

class _NovelSearchExactBadge extends StatelessWidget {
  const _NovelSearchExactBadge({required this.field});

  final AggregatedNovelExactMatchField field;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const ValueKey('novel-search-exact-badge'),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.primaryContainer,
      borderRadius: BorderRadius.circular(5),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Text(field.label, style: const TextStyle(fontSize: 10)),
    ),
  );
}

class _NovelSearchShelfBadge extends StatelessWidget {
  const _NovelSearchShelfBadge();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const ValueKey('novel-search-in-shelf-badge'),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.tertiaryContainer,
      borderRadius: BorderRadius.circular(5),
    ),
    child: const Padding(
      padding: EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Text('已在书架', style: TextStyle(fontSize: 10)),
    ),
  );
}

/// Book detail & paginated TOC page for a Legado book, wired directly into
/// main `ReaderPage`, `ShelfStore`, `LibraryStore` history, and chapter cache.
class LegadoBookDetailPage extends StatefulWidget {
  const LegadoBookDetailPage({
    super.key,
    required this.source,
    required this.book,
    this.autoOpenReader = false,
    this.service,
  });

  final LegadoBookSource source;
  final LegadoBookItem book;
  final bool autoOpenReader;
  final LegadoBookService? service;

  @override
  State<LegadoBookDetailPage> createState() => _LegadoBookDetailPageState();
}

class _LegadoBookDetailPageState extends State<LegadoBookDetailPage> {
  late LegadoBookItem _book;
  late LegadoBookSource _source;
  int _request = 0;
  int get _firstReadable => _chapters.indexWhere((c) => !c.isVolume);

  void _followSourceChange() {
    final event = LegadoSwitch.changed.value;
    if (event == null || event.oldId != _book.scopedBookId) return;
    _request++;
    final target = event.target;
    setState(() {
      _source = target.source;
      _book = target.book;
      _chapters = target.chapters;
      _resumeIndex = target.index;
      _loadingToc = false;
      _error = null;
      _inShelf = LegadoReaderBridge.isInShelf(_source, _book);
    });
  }

  @override
  void dispose() {
    LegadoSwitch.changed.removeListener(_followSourceChange);
    super.dispose();
  }

  List<LegadoChapterItem> _chapters = const [];
  bool _loadingToc = false;
  bool _inShelf = false;
  bool _openingExport = false;
  String? _error;
  int? _resumeIndex;

  @override
  void initState() {
    super.initState();
    _book = widget.book;
    _source = widget.source;
    LegadoSwitch.changed.addListener(_followSourceChange);
    _inShelf = LegadoReaderBridge.isInShelf(_source, _book);
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loadingToc) return;
    final request = ++_request;
    setState(() {
      _loadingToc = true;
      _error = null;
    });
    try {
      final service = widget.service ?? LegadoBookService.instance;
      final initial = _book;
      // Some sources initialise variables or cookies in the detail rule.
      // Wait for that rule before requesting an uncached directory.
      final source = _source;
      final store = LegadoSourceStore.instance;
      final installed = store.findByUrl(source.sourceId) != null;
      final result = await LegadoBookService.withSession(source, () async {
        if (!mounted || request != _request) return null;
        final enabled = store.findByUrl(source.sourceId)?.enabled;
        if (!source.enabled ||
            enabled == false ||
            (installed && enabled == null)) {
          throw StateError('书源已停用，请启用或换源');
        }
        LegadoBookItem info;
        List<LegadoChapterItem>? offline;
        try {
          info = await service.bookInfo(source, initial);
        } catch (_) {
          if (!mounted || request != _request) return null;
          if (refresh) rethrow;
          // Some sources use the book URL itself as the directory. On a detail
          // failure only reuse a saved directory there, never retry the same URL.
          offline =
              initial.tocUrl.trim().isEmpty || source.needsBookInitialization
              ? await service.cachedToc(source, initial)
              : await service.toc(source, initial);
          if (offline == null || offline.isEmpty) rethrow;
          info = initial;
        }
        if (!mounted || request != _request) return null;
        final loaded = refresh
            ? await service.refreshToc(source, info)
            : offline ?? await service.toc(source, info);
        if (refresh && !loaded.any((chapter) => !chapter.isVolume)) {
          throw StateError('未找到可读章节');
        }
        return (info, loaded);
      });
      if (result == null || !mounted || request != _request) return;
      final (info, loaded) = result;
      setState(() {
        _book = info;
        _chapters = loaded;
        // A refreshed directory may be shorter or reorder existing chapters.
        _resumeIndex = null;
        _inShelf = LegadoReaderBridge.isInShelf(_source, info);
        _loadingToc = false;
      });
      if (!refresh && widget.autoOpenReader && loaded.isNotEmpty) {
        await LegadoReaderBridge.openInMainReader(
          context,
          source: _source,
          book: info,
          chapters: loaded,
          service: service,
          resume: true,
        );
        return;
      }
      await LegadoReaderBridge.rememberBook(_source, info);
      final resumeIndex = await LegadoReaderBridge.savedChapterIndex(
        info.scopedBookId,
        loaded,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _resumeIndex = resumeIndex;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      if (!refresh && widget.autoOpenReader) {
        await LegadoReaderBridge.openOffline(
          context,
          LegadoReaderBridge.toShelfMediaItem(_source, _book),
        );
      }
      if (!mounted || request != _request) return;
      setState(() {
        _error = novelSourceError(e);
        _loadingToc = false;
      });
    }
  }

  Future<void> _toggleShelf() async {
    final added = await LegadoReaderBridge.toggleShelf(_source, _book);
    if (!mounted) return;
    setState(() => _inShelf = added);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(added ? '已加入书架，可缓存章节供离线阅读' : '已移出书架')),
    );
  }

  Future<void> _openReviews() async {
    final service = widget.service ?? LegadoBookService.instance;
    final source = _source;
    final book = _book;
    await showDetailReviewsSheet(
      context,
      bookId: book.scopedBookId,
      title: book.name,
      initialComments: const BookCommentPage(hasMore: true),
      loader: (offset) => service.bookReviews(
        source,
        book,
        cursor: offset == 0 ? null : '$offset',
      ),
    );
  }

  bool _refreshOnReturn = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Replacing a reader completes its original push before the user returns.
    // Wait for this detail route to be visible to read the final position.
    if (_refreshOnReturn && ModalRoute.isCurrentOf(context) == true) {
      _refreshOnReturn = false;
      unawaited(_refreshProgress());
    }
  }

  Future<void> _openChapter(int index) async {
    await LegadoReaderBridge.openInMainReader(
      context,
      source: _source,
      book: _book,
      chapters: _chapters,
      startIndex: index,
      service: widget.service,
    );
    if (!mounted) return;
    if (ModalRoute.isCurrentOf(context) == false) {
      _refreshOnReturn = true;
      return;
    }
    await _refreshProgress();
  }

  Future<void> _refreshProgress() async {
    final request = _request;
    final resumeIndex = await LegadoReaderBridge.savedChapterIndex(
      _book.scopedBookId,
      _chapters,
    );
    if (!mounted || request != _request) return;
    setState(() {
      _inShelf = LegadoReaderBridge.isInShelf(_source, _book);
      _resumeIndex = resumeIndex;
    });
  }

  void _switchSource() {
    showLegadoSwitchSheet(
      context,
      source: _source,
      book: _book,
      service: widget.service,
      currentToc: _chapters.isEmpty ? null : _chapters,
      currentChapter: _resumeIndex == null
          ? null
          : Chapter(
              itemId: _chapters[_resumeIndex!].chapterId,
              title: _chapters[_resumeIndex!].title,
              volumeName: '',
            ),
    );
  }

  Widget _actions() {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        if (_firstReadable >= 0)
          FilledButton.icon(
            onPressed: () => _openChapter(_resumeIndex ?? _firstReadable),
            icon: const Icon(Icons.menu_book),
            label: Text(
              _resumeIndex == null
                  ? '开始阅读'
                  : '继续阅读 · 第${_chapters.take(_resumeIndex! + 1).where((c) => !c.isVolume).length}章',
            ),
          ),
        OutlinedButton.icon(
          onPressed: _toggleShelf,
          icon: Icon(_inShelf ? Icons.bookmark : Icons.bookmark_border),
          label: Text(_inShelf ? '已在书架' : '加入书架'),
        ),
        if (_source.ruleComment?.hasReviews ?? false)
          OutlinedButton.icon(
            key: const Key('legado_detail_reviews'),
            onPressed: _openReviews,
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('书评'),
          ),
        if (_firstReadable >= 0)
          OutlinedButton.icon(
            key: const Key('detail_action_export'),
            onPressed: _openingExport
                ? null
                : () async {
                    setState(() => _openingExport = true);
                    try {
                      await LegadoReaderBridge.rememberBook(_source, _book);
                      if (!mounted) return;
                      await showBookExportFlow(
                        context,
                        item: LegadoReaderBridge.toShelfMediaItem(
                          _source,
                          _book,
                        ),
                        authorOverride: _book.author,
                        coverOverride: _book.coverUrl,
                        initialChapters: LegadoReaderBridge.readerChaptersOf(
                          _chapters,
                        ),
                      );
                    } finally {
                      if (mounted) {
                        setState(() => _openingExport = false);
                      }
                    }
                  },
            icon: const Icon(LucideIcons.hard_drive_download, size: 16),
            label: const Text('导出'),
          ),
      ],
    );
  }

  Widget _metadata(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final size = MediaQuery.sizeOf(context);
    final coverWidth = size.width < 360 ? 92.0 : 116.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ShelfCoverImage(
          item: LegadoReaderBridge.toShelfMediaItem(_source, _book),
          width: coverWidth,
          height: coverWidth * 1.4,
          radius: 10,
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_book.name, style: text.titleLarge),
              const SizedBox(height: 8),
              if (_book.author.isNotEmpty)
                Text(_book.author, style: text.titleSmall),
              if (_book.kind.isNotEmpty || _book.wordCount.isNotEmpty)
                Text(
                  [
                    if (_book.kind.isNotEmpty) _book.kind,
                    if (_book.wordCount.isNotEmpty) _book.wordCount,
                  ].join(' · '),
                  style: text.bodySmall,
                ),
              const SizedBox(height: 8),
              Text('书源：${_source.bookSourceName}', style: text.bodySmall),
            ],
          ),
        ),
      ],
    );
  }

  Widget _emptyDirectory() {
    if (_loadingToc) return const Center(child: Text('正在加载目录…'));
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(
          _error == null ? '暂无可读章节' : '加载详情与目录失败：$_error',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 12),
        Center(
          child: FilledButton.tonal(
            onPressed: () => _load(refresh: _error == null),
            child: const Text('重试'),
          ),
        ),
      ],
    );
  }

  Widget _intro(BuildContext context) {
    final current = _resumeIndex ?? _firstReadable;
    final last = _chapters.lastIndexWhere((chapter) => !chapter.isVolume);
    final latest = last < 0 ? _book.lastChapter : _chapters[last].title;
    final count = _chapters.where((chapter) => !chapter.isVolume).length;
    final text = Theme.of(context).textTheme;
    return ListView(
      key: PageStorageKey('legado-intro-${_book.scopedBookId}'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
      children: [
        _metadata(context),
        const SizedBox(height: 16),
        _actions(),
        const SizedBox(height: 12),
        Card.filled(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            title: Text(
              count > 0
                  ? '目录 · 共 $count 章'
                  : _loadingToc
                  ? '目录加载中…'
                  : _error == null
                  ? '暂无可读章节'
                  : '加载目录失败',
            ),
            subtitle: current < 0
                ? null
                : Text(
                    _chapters[current].title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => DefaultTabController.of(context).animateTo(1),
          ),
        ),
        if (latest.isNotEmpty && last != current) ...[
          const SizedBox(height: 10),
          Text('最新章节 · $latest', style: text.bodySmall),
        ],
        const SizedBox(height: 20),
        Text(
          _book.intro.trim().isEmpty ? '暂无简介' : _book.intro.trim(),
          style: text.bodyLarge?.copyWith(height: 1.65),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    final readable = _firstReadable >= 0;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_book.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            if (compact)
              IconButton(
                key: const Key('legado-detail-switch'),
                tooltip: '换源',
                icon: const Icon(Icons.swap_horiz),
                onPressed: _switchSource,
              )
            else
              TextButton.icon(
                key: const Key('legado-detail-switch'),
                icon: const Icon(Icons.swap_horiz),
                label: const Text('换源'),
                onPressed: _switchSource,
              ),
            if (readable && LegadoCandidates.readable(_source))
              IconButton(
                tooltip: '缓存章节',
                icon: const Icon(Icons.download_outlined),
                onPressed: () => showLegadoCacheSheet(
                  context,
                  source: _source,
                  book: _book,
                  chapters: _chapters,
                  currentIndex: _resumeIndex ?? _firstReadable,
                  service: widget.service,
                ),
              ),
            IconButton(
              tooltip: '刷新目录',
              icon: const Icon(Icons.refresh),
              onPressed: _loadingToc ? null : () => _load(refresh: true),
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: '简介'),
              Tab(text: '目录'),
            ],
          ),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 840),
              child: Column(
                children: [
                  if (_loadingToc)
                    const LinearProgressIndicator(semanticsLabel: '正在加载目录')
                  else if (_error != null && readable)
                    Material(
                      color: Theme.of(context).colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          start: 16,
                          end: 4,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Semantics(
                                liveRegion: true,
                                child: Text(
                                  '目录刷新失败，已保留原目录。$_error',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onErrorContainer,
                                      ),
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () => _load(refresh: true),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        Builder(builder: _intro),
                        if (!readable)
                          _emptyDirectory()
                        else
                          LegadoBookDirectory(
                            key: ValueKey(_book.scopedBookId),
                            bookId: _book.scopedBookId,
                            chapters: _chapters,
                            currentIndex: _resumeIndex,
                            onSelected: _openChapter,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
