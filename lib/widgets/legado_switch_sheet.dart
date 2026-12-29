import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../services/aggregated_novel_search.dart';
import '../services/legado_book_service.dart';
import '../services/legado_candidates.dart';
import '../services/legado_reader_bridge.dart';
import '../services/legado_source_store.dart';
import '../services/legado_switch.dart';
import '../services/library_store.dart';
import '../services/reader_history.dart';
import '../services/reader_source_anchor.dart';
import '../services/shelf_store.dart';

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
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        '已切换至 ${target.source.bookSourceName} · ${target.chapters[target.index].title}',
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
  const _ChapterPreview(this.target, {required this.overwrite});
  final LegadoSwitchTarget target;
  final bool overwrite;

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

    return SafeArea(
      top: false,
      child: FractionallySizedBox(
        heightFactor: .85,
        child: Column(
          children: [
            ListTile(
              title: Text(
                '试读 · ${target.chapters[target.index].title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${target.source.bookSourceName} · ${match == null ? "从章首继续" : "已定位到原文段落"}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: CustomScrollView(
                key: const ValueKey('legado-chapter-preview'),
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
  final _failed = <String>{};
  Map<String, int> _scores = {};
  LegadoSwitchSort _sort = LegadoSwitchSort.score;
  bool _measuring = false;
  AggregatedNovelSearchCancellation? _cancel;
  bool _loading = true, _saving = false;
  String? _error;
  int _completed = 0, _total = 0, _found = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  void _stopDiscovery() {
    _cancel?.cancel();
    widget.service.cancelInspections();
  }

  @override
  void dispose() {
    _stopDiscovery();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) async {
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
        if (!token.isCancelled && response.failures.isEmpty) {
          matches
            ..clear()
            ..addAll(fresh);
          await LegadoCandidates.save(current, fresh.values);
        } else {
          // Cancellation also completes search(). Merge once with the latest
          // cache, since a background search can have added other editions.
          final saved = await LegadoCandidates.load(current);
          if (!identical(token, _cancel)) return;
          await LegadoCandidates.save(current, fresh.values, previous: saved);
        }
      }
      if (!mounted || token.isCancelled) return;
      if (response.failures.isNotEmpty) {
        _error = '有 ${response.failures.length} 个来源未响应，请稍后刷新';
      } else if (refresh && hadPrevious && !verified) {
        _error = fresh.isEmpty ? '本次未找到匹配书源，已保留上次结果' : '新候选作者未核实，已保留上次结果';
      }
    } catch (e) {
      if (mounted && !token.isCancelled) _error = '查找书源失败，$e';
    } finally {
      if (mounted && !token.isCancelled) {
        setState(() => _loading = false);
        unawaited(_measure(token, refresh: refresh));
      }
    }
  }

  Future<void> _measure(
    AggregatedNovelSearchCancellation token, {
    required bool refresh,
  }) async {
    bool current() => mounted && !token.isCancelled;
    final pending = matches.values.toList().iterator;
    setState(() {
      _measuring = true;
      _failed.clear();
      _stats.clear();
    });
    Future<void> currentEdition() async {
      try {
        final stats = await widget.service.currentStats(
          widget.source,
          widget.book,
          widget.currentToc,
        );
        if (!current() || stats == null) return;
        setState(() {
          _stats[widget.book.scopedBookId] = stats;
        });
      } catch (_) {
        // No directory on disk. The saved edition may still have a latest title.
        if (current()) setState(() => _failed.add(widget.book.scopedBookId));
      }
    }

    Future<void> worker() async {
      while (current() && pending.moveNext()) {
        final item = pending.current;
        final id = item.scopedBookId;
        try {
          final stats = await widget.service.inspect(
            item,
            isCurrent: current,
            refresh: refresh,
          );
          if (current()) setState(() => _stats[id] = stats);
        } catch (_) {
          if (current()) setState(() => _failed.add(id));
        }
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

  Future<void> _select(LegadoBookItem candidate) async {
    if (_saving) return;
    _stopDiscovery();
    setState(() {
      _saving = true;
      _loading = false;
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
      if (widget.fromReader) {
        final accepted = await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (_) => _ChapterPreview(target, overwrite: prior != null),
        );
        if (!mounted || accepted != true) return;
      } else if (prior != null) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('目标书源已有阅读记录'),
            content: Text(
              '切换后将从「${target.chapters[target.index].title}」章首继续，替换该版本的阅读进度。',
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
      if (mounted) Navigator.pop(context, target);
    } catch (e) {
      if (mounted) {
        final reason = novelSourceError(e);
        setState(() => _error = '换源未完成，$reason');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final choices = LegadoCandidates.ranked(
      book,
      matches.values,
      order: _sort,
      scores: _scores,
      stats: _stats,
    );
    final inspected = _measuring
        ? matches.keys
              .where((id) => _stats.containsKey(id) || _failed.contains(id))
              .length
        : 0;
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
                  onPressed: _loading || _saving
                      ? null
                      : () => _load(refresh: true),
                ),
              ),
              if ((_loading || _saving) &&
                  ModalRoute.isCurrentOf(context) == true)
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
                              ? '目录检测 $inspected/${choices.length}'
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
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: choices.length + 1,
                  itemBuilder: (ctx, i) {
                    final item = i == 0 ? book : choices[i - 1];
                    final colors = Theme.of(ctx).colorScheme;
                    final uncertain =
                        i > 0 && !LegadoCandidates.sameWork(book, item);
                    final stats = _stats[item.scopedBookId];
                    final latest = stats != null && stats.latest.isNotEmpty
                        ? stats.latest
                        : item.lastChapter;
                    final score = _scores[item.sourceUrl] ?? 0;
                    final elapsed = stats?.elapsedMs;
                    final details = [
                      if (item.author.isNotEmpty) item.author,
                      if (score > 0) '已推荐',
                      if (score < 0) '低优先级',
                      if (stats != null) '${stats.chapters} 章',
                      if (elapsed != null)
                        elapsed == 0 ? '<1 ms' : '$elapsed ms'
                      else if (stats != null && i > 0)
                        '目录缓存'
                      else if (_failed.contains(item.scopedBookId))
                        '目录检测失败'
                      else if (i > 0 && _measuring)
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
                              '作者未核实，请确认章节',
                              style: TextStyle(color: colors.error),
                            ),
                          if (latest.isNotEmpty)
                            Text(
                              '最新：$latest',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          if (details.isNotEmpty) Text(details),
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
                          : PopupMenuButton<int>(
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
                      onTap: i == 0 || _saving ? null : () => _select(item),
                    );
                  },
                ),
              ),
              if (!_loading && !_saving && choices.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('暂无其他可用版本，请启用支持搜索、目录和正文的文本书源。'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
