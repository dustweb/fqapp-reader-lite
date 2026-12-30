import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../services/aggregated_novel_search.dart';
import '../services/app_log.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_download.dart';
import '../services/legado_book_service.dart';
import '../services/legado_candidates.dart';
import '../services/legado_reader_bridge.dart';
import '../services/legado_source_store.dart';
import '../services/legado_switch.dart';
import '../services/legado_switch_editions.dart';
import '../services/library_store.dart';
import '../services/reader_history.dart';
import '../services/reader_source_anchor.dart';
import '../services/shelf_store.dart';
import 'legado_search_failures.dart';

Future<void> switchLegadoShelfBook(BuildContext context, MediaItem item) async {
  final book = await LegadoReaderBridge.loadRememberedBook(item.id);
  if (!context.mounted) return;
  if (book == null) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('缺少原书资料，请重新搜索该书')));
    return;
  }
  final source =
      LegadoSourceStore.instance.findByUrl(book.sourceUrl) ??
      LegadoBookSource(
        bookSourceUrl: book.sourceUrl,
        bookSourceName: book.sourceName,
        enabled: false,
      );
  await showLegadoSwitchSheet(context, source: source, book: book);
}

Future<void> showLegadoSwitchSheet(
  BuildContext context, {
  required LegadoBookSource source,
  required LegadoBookItem book,
  Chapter? currentChapter,
  List<LegadoChapterItem>? currentToc,
  ReaderSourceAnchor? anchor,
  bool fromReader = false,
  LegadoBookService? service,
  AggregatedNovelSearchService? search,
}) async {
  // A route rebuild (e.g. rotation) must keep the running probes cancellable.
  final coordinator = LegadoSwitch(service: service);
  final searchService = search ?? AggregatedNovelSearchService();
  final target = await showModalBottomSheet<LegadoSwitchTarget>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _SwitchSheet(
      source: source,
      book: book,
      chapter: currentChapter,
      currentToc: currentToc,
      fromReader: fromReader,
      anchor: anchor,
      service: coordinator,
      search: searchService,
    ),
  );
  if (target == null ||
      !context.mounted ||
      ModalRoute.isCurrentOf(context) == false) {
    return;
  }
  final kept = coordinator.retainedBookmarks;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        '已切换至 ${target.source.bookSourceName} · ${target.chapters[target.index].title}'
        '${kept == 0 ? "" : "\n$kept 个书签无法安全迁移，已保留在原书源"}',
      ),
    ),
  );
  if (fromReader) {
    await LegadoReaderBridge.openInMainReader(
      context,
      source: target.source,
      book: target.book,
      chapters: target.chapters,
      startIndex: target.index,
      replace: true,
      service: service,
    );
  }
}

class _ChapterPicker extends StatefulWidget {
  const _ChapterPicker({
    required this.chapters,
    required this.original,
    required this.suggested,
  });

  final List<LegadoChapterItem> chapters;
  final String? original;
  final int suggested;

  @override
  State<_ChapterPicker> createState() => _ChapterPickerState();
}

class _ChapterPickerState extends State<_ChapterPicker> {
  final _search = TextEditingController();
  // The initial position is only a suggestion. A switch still needs a tap.
  late final _directory = ScrollController(
    keepScrollOffset: false,
    initialScrollOffset: widget.suggested > 1
        ? (widget.suggested - 1) * _rowHeight
        : 0,
  );
  double get _rowHeight => 36 + MediaQuery.textScalerOf(context).scale(20);
  List<({int index, int number, String volume})>? _hits;

  @override
  void dispose() {
    _search.dispose();
    _directory.dispose();
    super.dispose();
  }

  void _filter(String value) {
    final query = value.trim().toLowerCase();
    if (query.isEmpty) {
      setState(() => _hits = null);
      return;
    }
    final ordinal = int.tryParse(query);
    final hits = <({int index, int number, String volume})>[];
    var volume = '';
    var number = 0;
    // The reader counts readable chapters. The switch service expects the
    // position in the full directory, including volume headings.
    for (final (index, chapter) in widget.chapters.indexed) {
      if (chapter.isVolume) {
        volume = chapter.title;
        continue;
      }
      number++;
      if (ordinal == null
          ? chapter.title.toLowerCase().contains(query)
          : number == ordinal) {
        hits.add((index: index, number: number, volume: volume));
      }
    }
    setState(() => _hits = hits);
  }

  @override
  Widget build(BuildContext context) {
    final hits = _hits;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: inset),
        child: FractionallySizedBox(
          heightFactor: inset > 0 ? 1 : 0.82,
          child: LayoutBuilder(
            builder: (context, size) => Column(
              children: [
                if (size.maxHeight > _rowHeight * 3 + 64)
                  ListTile(
                    title: const Text('确认切换后的章节'),
                    subtitle: Text(
                      widget.original == null
                          ? '请选择起始章节'
                          : '原章节 · ${widget.original}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: TextField(
                    controller: _search,
                    onChanged: _filter,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: '搜索章名或章序',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _search.clear();
                                _filter('');
                              },
                            ),
                    ),
                  ),
                ),
                Expanded(
                  child: hits != null && hits.isEmpty
                      ? const Center(child: Text('没有匹配的章节'))
                      : ListView.builder(
                          key: ValueKey(_search.text.trim()),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          primary: false,
                          controller: hits == null ? _directory : null,
                          itemExtent: hits == null ? _rowHeight : null,
                          itemCount: hits?.length ?? widget.chapters.length,
                          itemBuilder: (_, row) {
                            final hit = hits?[row];
                            final index = hit?.index ?? row;
                            final chapter = widget.chapters[index];
                            return ListTile(
                              selected: index == widget.suggested,
                              enabled: !chapter.isVolume,
                              title: Text(
                                chapter.title,
                                maxLines: hit == null ? 1 : 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: hit == null
                                  ? null
                                  : Text(
                                      [
                                        '章序 ${hit.number}',
                                        if (hit.volume.isNotEmpty) hit.volume,
                                      ].join(' · '),
                                    ),
                              onTap: chapter.isVolume
                                  ? null
                                  : () => Navigator.pop(context, index),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Preview only the verified sample. Dismissing this sheet never commits a
/// switch or modifies the destination's history and offline chapters.
class _ChapterPreview extends StatelessWidget {
  const _ChapterPreview(this.target, {required this.overwrite, this.host});
  final LegadoSwitchTarget target;
  final bool overwrite;
  final String? host;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = target.preview;
    final match = preview.matchedParagraph;
    final start = match ?? 0;
    const center = ValueKey('legado-preview-start');
    Widget paragraph(int index) => Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      color: index == match ? theme.colorScheme.secondaryContainer : null,
      child: Text(
        preview.paragraphs[index],
        style: theme.textTheme.bodyLarge?.copyWith(
          height: 1.65,
          color: index == match ? theme.colorScheme.onSecondaryContainer : null,
        ),
      ),
    );

    final content = Column(
      children: [
        ListTile(
          title: Text(
            '试读 · ${target.chapters[target.index].title}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            [
              target.source.bookSourceName,
              ?host,
              match == null ? '从章首继续' : '已定位到原文段落',
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: CustomScrollView(
            key: const ValueKey('legado-chapter-preview'),
            primary: false,
            center: center,
            slivers: [
              if (start > 0)
                SliverList.builder(
                  itemCount: start,
                  itemBuilder: (_, i) => paragraph(start - i - 1),
                ),
              SliverList.builder(
                key: center,
                itemCount: preview.paragraphs.length - start,
                itemBuilder: (_, i) => paragraph(start + i),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        if (overwrite)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              '将替换目标书源已有的阅读记录',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: OverflowBar(
            spacing: 8,
            alignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('返回选源'),
              ),
              FilledButton(
                key: const ValueKey('legado-confirm-switch'),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('确认换源'),
              ),
            ],
          ),
        ),
      ],
    );
    return SafeArea(
      top: false,
      child: FractionallySizedBox(
        heightFactor: .85,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Keep the warning and actions reachable when large type or a
            // short landscape window leave no room for the chapter itself.
            final minimum = MediaQuery.textScalerOf(
              context,
            ).scale(overwrite ? 280 : 220);
            if (constraints.maxHeight >= minimum) return content;
            return SingleChildScrollView(
              child: SizedBox(height: minimum, child: content),
            );
          },
        ),
      ),
    );
  }
}

class _SwitchSheet extends StatefulWidget {
  const _SwitchSheet({
    required this.source,
    required this.book,
    required this.chapter,
    required this.currentToc,
    required this.fromReader,
    required this.anchor,
    required this.service,
    required this.search,
  });
  final LegadoBookSource source;
  final LegadoBookItem book;
  final Chapter? chapter;
  final List<LegadoChapterItem>? currentToc;
  final bool fromReader;
  final ReaderSourceAnchor? anchor;
  final LegadoSwitch service;
  final AggregatedNovelSearchService search;
  @override
  State<_SwitchSheet> createState() => _SwitchSheetState();
}

class _SwitchSheetState extends State<_SwitchSheet> {
  final matches = <String, LegadoBookItem>{};
  final _stats = <String, LegadoCandidateStats>{};
  final _failed = <String, String>{};
  List<AggregatedNovelSearchFailure> _searchFailures = const [];
  Map<String, int> _scores = {};
  LegadoSwitchSort _sort = LegadoSwitchSort.score;
  bool _measuring = false;
  int _inspectionTotal = 0, _inspected = 0;
  AggregatedNovelSearchCancellation? _cancel;
  bool _loading = true;
  String? _switchingId;
  bool get _saving => _switchingId != null;
  String? _error;
  int _completed = 0, _total = 0, _found = 0;
  LegadoSwitchEditions _editions = const LegadoSwitchEditions();
  Map<String, int> _counts = {};
  Timer? _inventoryTimer;
  int _inventoryRevision = 0;
  String? _clearing;

  Map<String, LegadoBookItem> get _choices => {
    for (final item in _editions.books.entries)
      if (item.key == _editions.previous || (_counts[item.key] ?? 0) > 0)
        item.key: item.value,
    ...matches,
  };

  bool _enabled(LegadoBookItem item) {
    final source = LegadoSourceStore.instance.findByUrl(item.sourceUrl);
    return source != null && LegadoCandidates.readable(source);
  }

  void _scheduleInventory() {
    _inventoryTimer ??= Timer(const Duration(milliseconds: 350), () {
      _inventoryTimer = null;
      unawaited(_refreshInventory());
    });
  }

  Future<void> _refreshInventory({bool loadEditions = false}) async {
    if (!LibraryStore.instance.isInitialized) return;
    if (loadEditions) {
      try {
        final editions = await LegadoSwitchEditions.load(widget.book);
        if (!mounted) return;
        setState(() => _editions = editions);
      } catch (error, stack) {
        AppLog.w('switch', '无法恢复上个书源', error: error, stack: stack);
      }
    }
    if (!mounted) return;
    final revision = ++_inventoryRevision;
    try {
      final counts = await _editions.counts(
        widget.book.scopedBookId,
        matches.keys,
      );
      if (mounted && revision == _inventoryRevision) {
        setState(() => _counts = counts);
      }
    } catch (error, stack) {
      // A missing inventory must not disable search or offer to delete data.
      AppLog.w('switch', '无法读取各书源的缓存数量', error: error, stack: stack);
      if (mounted && revision == _inventoryRevision) {
        setState(() => _counts = {});
      }
    }
  }

  @override
  void initState() {
    super.initState();
    ChapterCacheStore.instance.changes.addListener(_scheduleInventory);
    unawaited(_refreshInventory(loadEditions: true));
    unawaited(_load());
  }

  void _stopDiscovery() {
    _cancel?.cancel();
    widget.service.cancelInspections();
  }

  @override
  void dispose() {
    ChapterCacheStore.instance.changes.removeListener(_scheduleInventory);
    _inventoryTimer?.cancel();
    _stopDiscovery();
    super.dispose();
  }

  Future<void> _showFailures() async {
    final selected = await showNovelSearchFailures(context, _searchFailures);
    if (selected == null || !mounted || _saving || _loading) return;
    await _load(refresh: true, retryFailure: selected);
  }

  Future<void> _load({
    bool refresh = false,
    AggregatedNovelSearchFailure? retryFailure,
  }) async {
    final current = widget.book;
    _stopDiscovery();
    setState(() {
      _loading = true;
      _measuring = false;
      _error = null;
      _completed = _total = _found = 0;
    });
    final token = _cancel = AggregatedNovelSearchCancellation();
    try {
      final scores = await LegadoCandidates.scores(current);
      if (!mounted || token.isCancelled) return;
      _scores = scores;
      if (!refresh) {
        final saved = await LegadoCandidates.load(current);
        if (!mounted || token.isCancelled) return;
        for (final item in saved) {
          if (item.scopedBookId != current.scopedBookId) {
            matches[item.scopedBookId] = item;
          }
        }
        if (matches.isNotEmpty) return;
      }
      final hadPrevious = matches.isNotEmpty;
      final fresh = <String, LegadoBookItem>{};
      final response = await widget.search.search(
        current.name,
        legadoOnly: true,
        onlyFailures: retryFailure == null ? null : [retryFailure],
        includeLegado: LegadoCandidates.readable,
        cancellation: token,
        onProgress: (done, total, rows, failed) {
          if (!mounted || token.isCancelled) return;
          setState(() {
            _total = total;
            _completed = done;
            for (final row in rows) {
              final item = row.legadoBook;
              if (item == null ||
                  item.scopedBookId == current.scopedBookId ||
                  novelTitleKey(item.name) != novelTitleKey(current.name)) {
                continue;
              }
              final id = item.scopedBookId;
              final prior = matches[id];
              if (prior != null &&
                  LegadoCandidates.sameWork(current, prior) &&
                  !LegadoCandidates.sameWork(current, item)) {
                continue;
              }
              fresh[id] = item;
              matches[id] = item;
              _stats.remove(id);
              _failed.remove(id);
            }
            _found = fresh.length;
          });
        },
      );
      if (!identical(token, _cancel)) return;
      final verified = fresh.values.any(
        (item) => LegadoCandidates.sameWork(current, item),
      );
      if (verified) {
        if (retryFailure == null &&
            !token.isCancelled &&
            response.failures.isEmpty) {
          matches
            ..clear()
            ..addAll(fresh);
          await LegadoCandidates.save(current, fresh.values);
        } else {
          // A partial refresh (including single-source retries) must merge
          // with editions that arrived in the background.
          final saved = await LegadoCandidates.load(current);
          if (!identical(token, _cancel)) return;
          await LegadoCandidates.save(current, fresh.values, previous: saved);
        }
      }
      if (!mounted || token.isCancelled) return;
      _searchFailures = [
        if (retryFailure != null)
          ..._searchFailures.where((item) => item != retryFailure),
        ...response.failures,
      ];
      if (_searchFailures.isEmpty && refresh && hadPrevious && !verified) {
        _error = fresh.isEmpty ? '本次未找到匹配书源，已保留上次结果' : '新候选作者未核实，已保留上次结果';
      }
    } catch (e) {
      if (mounted && !token.isCancelled) {
        _error = '查找书源失败，${novelSourceError(e)}';
      }
    } finally {
      if (mounted && !token.isCancelled) {
        setState(() => _loading = false);
        unawaited(_refreshInventory());
        if (retryFailure == null) {
          _failed.clear();
          _stats.clear();
        }
        if (!_saving) unawaited(_measure(token, refresh: refresh));
      }
    }
  }

  Future<void> _measure(
    AggregatedNovelSearchCancellation token, {
    required bool refresh,
  }) async {
    bool current() => mounted && !token.isCancelled;
    final eligible = _choices.values
        .where(
          (item) =>
              _enabled(item) && !LegadoCandidates.conflicts(widget.book, item),
        )
        .toList();
    final pending = eligible
        .where(
          (item) =>
              !_stats.containsKey(item.scopedBookId) &&
              !_failed.containsKey(item.scopedBookId),
        )
        .toList();
    final queue = pending.iterator;
    setState(() {
      _measuring = true;
      _inspectionTotal = eligible.length;
      _inspected = eligible.length - pending.length;
    });
    Future<void> currentEdition() async {
      final id = widget.book.scopedBookId;
      if (_stats.containsKey(id) || _failed.containsKey(id)) return;
      try {
        final stats = await widget.service.currentStats(
          widget.source,
          widget.book,
          widget.currentToc,
        );
        if (!current() || stats == null) return;
        setState(() {
          _stats[id] = stats;
        });
      } catch (error) {
        // No directory on disk. The saved edition may still have a latest title.
        if (current()) setState(() => _failed[id] = novelSourceError(error));
      }
    }

    Future<void> worker() async {
      while (current() && queue.moveNext()) {
        final item = queue.current;
        final id = item.scopedBookId;
        try {
          final stats = await widget.service.inspect(
            item,
            isCurrent: current,
            refresh: refresh,
          );
          if (!current()) return;
          _stats[id] = stats;
        } catch (error) {
          if (!current()) return;
          _failed[id] = novelSourceError(error);
        }
        setState(() => _inspected++);
      }
    }

    await Future.wait([currentEdition(), worker(), worker(), worker()]);
    if (current()) setState(() => _measuring = false);
  }

  Future<void> _rate(LegadoBookItem item, int score) async {
    try {
      await LegadoCandidates.rate(widget.book, item.sourceUrl, score);
      if (!mounted) return;
      setState(() => _scores[item.sourceUrl] = score);
    } catch (error) {
      if (mounted) setState(() => _error = '保存评分失败，$error');
    }
  }

  void _retryDirectory(String id) {
    if (_saving || _loading || _measuring || !_failed.containsKey(id)) return;
    _failed.remove(id);
    final token = _cancel = AggregatedNovelSearchCancellation();
    unawaited(_measure(token, refresh: true));
  }

  Future<void> _clearEdition(LegadoBookItem item) async {
    final id = item.scopedBookId;
    final count = _counts[id] ?? 0;
    if (_saving ||
        _clearing != null ||
        count == 0 ||
        widget.book.scopedBookId == id ||
        !LegadoCandidates.sameWork(widget.book, item)) {
      return;
    }
    final task = WholeBookDownload.taskForBook(id)?.value;
    if (task?.running == true || task?.paused == true) {
      setState(() => _error = '该版本有未完成的任务，请在下载管理中处理后再清除');
      return;
    }
    final cache = ChapterCacheStore.instance;
    final token = cache.writeToken(id);
    final wasEnabled = _enabled(item);
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('清除这个版本的缓存？'),
        content: Text(
          '只删除「${item.sourceName}」的《${item.name}》离线目录、$count 章正文及离线插图。'
          '保留书签、阅读记录和其他来源的缓存。'
          '${wasEnabled ? "" : "\n此来源已停用或删除，可能无法重新下载。"}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(ctx).colorScheme.error,
            ),
            child: const Text('确认清除'),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    setState(() {
      _clearing = id;
      _error = null;
    });
    try {
      final cleared = await cache.clearEditionIfUnchanged(
        token: token,
        expectedCount: count,
        isCurrent: () =>
            mounted &&
            !_saving &&
            widget.book.scopedBookId != id &&
            _enabled(item) == wasEnabled &&
            identical(task, WholeBookDownload.taskForBook(id)?.value),
      );
      if (!cleared) {
        if (!mounted) return;
        setState(() => _error = '缓存或书源状态已变化，请重新确认');
        await _refreshInventory();
        return;
      }
      if (task != null &&
          identical(task, WholeBookDownload.taskForBook(id)?.value)) {
        WholeBookDownload.dismiss(id);
      }
      if (mounted) await _refreshInventory();
    } catch (error, stack) {
      AppLog.w('switch', '清除旧版缓存失败', error: error, stack: stack);
      if (mounted) setState(() => _error = '清除缓存失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _clearing = null);
    }
  }

  Future<int?> _choose(
    List<LegadoChapterItem> chapters,
    String? title,
    int suggested,
  ) {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) {
      return Future.value(null);
    }
    return showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ChapterPicker(
        chapters: chapters,
        original: title,
        suggested: suggested,
      ),
    );
  }

  Future<void> _select(
    LegadoBookItem candidate, {
    bool preview = false,
    String? host,
  }) async {
    if (_saving) return;
    final resume = _loading || _measuring;
    // Keep streaming search results while the trial covers the sheet. Pause
    // directory probes to give the reader's foreground request priority.
    if (_measuring) _stopDiscovery();
    var committed = false;
    setState(() {
      _switchingId = candidate.scopedBookId;
      _measuring = false;
      _error = null;
    });
    try {
      final target = await widget.service.prepare(
        current: widget.book,
        candidate: candidate,
        currentChapter: widget.chapter,
        currentToc: widget.currentToc,
        anchor: widget.anchor,
        choose: _choose,
      );
      if (!mounted || target == null) return;
      final item = LegadoReaderBridge.toShelfMediaItem(
        target.source,
        target.book,
      );
      if (ShelfStore.instance.containsItem(item)) {
        throw StateError('此版本已在书架中，请直接打开，原进度已保留');
      }
      final prior = await ReaderHistory(LibraryStore.instance).load(item.id);
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (widget.fromReader || preview) {
        final accepted = await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (_) =>
              _ChapterPreview(target, overwrite: prior != null, host: host),
        );
        if (!mounted || accepted != true) return;
      } else if (prior != null) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('目标书源已有阅读记录'),
            content: Text(
              '切换后将从「${target.chapters[target.index].title}」'
              '${target.preview.matchedParagraph == null ? "章首" : "匹配的段落"}继续，替换该版本的阅读进度。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('继续换源'),
              ),
            ],
          ),
        );
        if (ok != true || !mounted) return;
      }
      if (ModalRoute.isCurrentOf(context) != true) return;
      await widget.service.commit(
        widget.source,
        widget.book,
        target,
        expectedProgress: prior,
      );
      committed = true;
      if (mounted) Navigator.pop(context, target);
    } catch (e) {
      if (mounted) {
        final reason = novelSourceError(e);
        setState(() => _error = '换源未完成，$reason');
      }
    } finally {
      if (mounted) {
        setState(() => _switchingId = null);
        if (resume &&
            !_loading &&
            !committed &&
            ModalRoute.isCurrentOf(context) == true) {
          final token = _cancel = AggregatedNovelSearchCancellation();
          unawaited(_measure(token, refresh: false));
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final candidates = _choices;
    final previous = candidates[_editions.previous];
    final choices = LegadoCandidates.ranked(
      book,
      candidates.values,
      order: _sort,
      scores: _scores,
      stats: _stats,
    );
    if (previous != null && _sort == LegadoSwitchSort.score) {
      choices.remove(previous);
      choices.insert(0, previous);
    }
    final seenNames = {book.sourceName};
    final duplicateNames = {
      for (final choice in choices)
        if (!seenNames.add(choice.sourceName)) choice.sourceName,
    };
    final showEmpty =
        choices.isEmpty &&
        !_loading &&
        !_saving &&
        _error == null &&
        _searchFailures.isEmpty;
    final header = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          title: Text(
            '换源 · ${book.name}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            _saving
                ? '正在校验目标章节…'
                : _loading
                ? '正在搜索 $_completed/$_total · 本次匹配 $_found 个'
                : '${choices.length} 个候选来源',
          ),
          trailing: IconButton(
            tooltip: '刷新书源列表',
            icon: const Icon(Icons.refresh),
            onPressed: _loading || _saving ? null : () => _load(refresh: true),
          ),
        ),
        if ((_loading || _saving) && ModalRoute.isCurrentOf(context) == true)
          LinearProgressIndicator(
            value: _saving || _total == 0 ? null : _completed / _total,
          ),
        if (choices.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _measuring
                        ? '目录检测 $_inspected/$_inspectionTotal'
                        : '目录响应耗时',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                PopupMenuButton<LegadoSwitchSort>(
                  key: const ValueKey('legado-switch-sort'),
                  tooltip: '换源排序',
                  enabled: !_saving,
                  initialValue: _sort,
                  onSelected: (value) => setState(() => _sort = value),
                  itemBuilder: (_) => [
                    for (final mode in LegadoSwitchSort.values)
                      CheckedPopupMenuItem(
                        value: mode,
                        checked: _sort == mode,
                        child: Text(mode.label),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_sort.label),
                        const Icon(Icons.arrow_drop_down),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              _error!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (!_loading && _searchFailures.isNotEmpty)
          TextButton.icon(
            onPressed: _saving ? null : _showFailures,
            icon: const Icon(Icons.info_outline, size: 18),
            label: Text('${_searchFailures.length} 个来源未响应 · 查看并重试'),
          ),
      ],
    );
    // In landscape or at large text sizes the alerts and sort controls
    // should scroll with the list, leaving every candidate reachable.
    final scrollHeader =
        MediaQuery.sizeOf(context).height <
        MediaQuery.textScalerOf(context).scale(390);
    // A separate button row pushes later candidates below the fold. Place
    // the trial next to the rating when the sheet has room for both.
    final previewAtEnd =
        MediaQuery.sizeOf(context).width.clamp(0, 640) >=
        MediaQuery.textScalerOf(context).scale(500);
    return PopScope(
      canPop: !_saving,
      onPopInvokedWithResult: (popped, _) {
        if (popped) _stopDiscovery();
      },
      child: SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.72,
          child: Column(
            children: [
              if (!scrollHeader) header,
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount:
                      choices.length +
                      1 +
                      (showEmpty ? 1 : 0) +
                      (scrollHeader ? 1 : 0),
                  itemBuilder: (ctx, index) {
                    if (scrollHeader && index == 0) return header;
                    final i = scrollHeader ? index - 1 : index;
                    if (i > choices.length) {
                      return Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          _total == 0
                              ? '暂无其他可用版本，请启用支持搜索、目录和正文的文本书源。'
                              : '已搜索 $_total 个来源，未找到《${book.name}》的其他版本。',
                          textAlign: TextAlign.center,
                        ),
                      );
                    }
                    final item = i == 0 ? book : choices[i - 1];
                    final colors = Theme.of(ctx).colorScheme;
                    final uncertain =
                        i > 0 && !LegadoCandidates.sameWork(book, item);
                    final conflict = LegadoCandidates.conflicts(book, item);
                    final enabled = i > 0 && _enabled(item) && !conflict;
                    final canPreview = enabled && !widget.fromReader;
                    final host = duplicateNames.contains(item.sourceName)
                        ? legadoSourceHost(item.sourceUrl)
                        : null;
                    final id = item.scopedBookId;
                    final preview = canPreview
                        ? TextButton(
                            key: ValueKey('switch-preview-$id'),
                            onPressed: _saving || _clearing != null
                                ? null
                                : () =>
                                      _select(item, preview: true, host: host),
                            child: Text(
                              '试读',
                              semanticsLabel:
                                  '试读${item.sourceName}${host == null ? "" : "（$host）"}',
                            ),
                          )
                        : null;
                    final cached = _counts[id];
                    final stats = _stats[item.scopedBookId];
                    final latest = stats != null && stats.latest.isNotEmpty
                        ? stats.latest
                        : item.lastChapter;
                    final score = _scores[item.sourceUrl] ?? 0;
                    final elapsed = stats?.elapsedMs;
                    final details = [
                      if (_switchingId == id) '正在校验目标章节…',
                      ?host,
                      if (item.author.isNotEmpty) item.author,
                      if (id == _editions.previous)
                        enabled ? '上个书源，点击切回' : '上个书源',
                      if (i > 0 && !enabled && !conflict) '已停用或删除',
                      if (score > 0) '已推荐',
                      if (score < 0) '低优先级',
                      if (stats != null) '${stats.chapters} 章',
                      if (elapsed != null)
                        elapsed == 0 ? '<1 ms' : '$elapsed ms'
                      else if (stats != null && i > 0)
                        '目录缓存'
                      else if (_failed[id] case final reason?)
                        '目录检测失败：$reason'
                      else if (enabled && _measuring)
                        '检测中…',
                    ].join(' · ');
                    return ListTile(
                      key: ValueKey('switch-${item.scopedBookId}'),
                      contentPadding: const EdgeInsetsDirectional.only(
                        start: 12,
                        end: 8,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      selected: i == 0,
                      selectedColor: colors.onPrimaryContainer,
                      selectedTileColor: colors.primaryContainer,
                      title: Text(
                        item.sourceName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (uncertain)
                            Text(
                              conflict ? '作者不一致，无法换源' : '作者未核实，请确认章节',
                              style: TextStyle(color: colors.error),
                            ),
                          if (latest.isNotEmpty)
                            Text(
                              '最新：$latest',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (details.isNotEmpty) Text(details),
                              if (cached != null) Text('已缓存 $cached 章'),
                              if (enabled && _failed.containsKey(id))
                                TextButton(
                                  key: ValueKey('switch-retry-directory-$id'),
                                  onPressed: _saving || _loading || _measuring
                                      ? null
                                      : () => _retryDirectory(id),
                                  child: const Text('重试目录'),
                                ),
                              if (!previewAtEnd && preview != null) preview,
                              if (i > 0 && !uncertain && (cached ?? 0) > 0)
                                TextButton(
                                  key: ValueKey('switch-clear-$id'),
                                  onPressed: _saving || _clearing != null
                                      ? null
                                      : () => _clearEdition(item),
                                  child: Text(
                                    _clearing == id ? '清除中…' : '清除缓存',
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                      trailing: i == 0
                          ? const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.check_rounded, size: 18),
                                SizedBox(width: 4),
                                Text('当前'),
                              ],
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (previewAtEnd && preview != null) preview,
                                PopupMenuButton<int>(
                                  key: ValueKey(
                                    'switch-score-${item.scopedBookId}',
                                  ),
                                  tooltip: '为本书的${item.sourceName}评分',
                                  enabled: !_saving,
                                  icon: Icon(switch (score) {
                                    1 => Icons.thumb_up,
                                    -1 => Icons.thumb_down,
                                    _ => Icons.thumbs_up_down_outlined,
                                  }),
                                  initialValue: score,
                                  itemBuilder: (_) => [
                                    for (final (value, label) in const [
                                      (1, '优先推荐'),
                                      (0, '取消评分'),
                                      (-1, '排在后面'),
                                    ])
                                      CheckedPopupMenuItem(
                                        value: value,
                                        checked: score == value,
                                        child: Text(label),
                                      ),
                                  ],
                                  onSelected: (value) => _rate(item, value),
                                ),
                              ],
                            ),
                      onTap: !enabled || _saving || _clearing != null
                          ? null
                          : () => _select(item, host: host),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
