part of 'library_page.dart';

/// One manual sweep. Keep its successful rows when retrying a failed subset.
class _LegadoUpdateReport extends ChangeNotifier {
  final results = <String, LegadoUpdateResult>{};
  final queued = <String>{};
  int total = 0;
  int checked = 0;
  bool running = false;

  List<MediaItem> get failures => [
    for (final row in results.values)
      if (row.error != null) row.item,
  ];

  String get summary {
    if (running) return '书源查更 $checked/$total';
    final count = results.values.fold<int>(0, (n, row) => n + row.added.length);
    final failed = failures.length;
    return [
      '已查 ${results.length} 本',
      '新增 $count 章',
      if (failed > 0) '失败 $failed 本',
    ].join(' · ');
  }

  void begin(int length, {required bool retry}) {
    if (retry) {
      results.removeWhere((_, row) => row.error != null);
    } else {
      results.clear();
      queued.clear();
    }
    total = length;
    checked = 0;
    running = true;
    notifyListeners();
  }

  void record(LegadoUpdateResult result) {
    results[result.item.id] = result;
    checked++;
    notifyListeners();
  }

  void finish(List<MediaItem> requested, String reason) {
    for (final item in requested) {
      results.putIfAbsent(
        item.id,
        () => LegadoUpdateResult.failed(item, reason),
      );
    }
    running = false;
    prune();
  }

  void prune() {
    results.removeWhere(
      (_, row) => !ShelfStore.instance.containsItem(row.item),
    );
    queued.retainWhere(results.containsKey);
    notifyListeners();
  }

  void dismiss() {
    results.clear();
    queued.clear();
    notifyListeners();
  }
}

extension _LibraryLegadoUpdates on _LibraryPageStateBase {
  // After popping the quick menu the page's deferred visibility flag can
  // still be stale until the next frame. Check the actual route for this tap.
  bool get _legadoShelfCurrent {
    final shown = shellVisibleTab.value;
    return _tab == 0 &&
        (shown == null || shown == widget.shellIndex) &&
        ModalRoute.isCurrentOf(context) != false;
  }

  Future<void> _refreshLegado(
    List<MediaItem> books, {
    BuildContext? retrySheet,
  }) async {
    if (books.isEmpty) return;
    await _legadoUpdateChecks.run(
      () async {
        // The retry button lives above the shelf, making the underlying route
        // non-current. Only that sheet may continue checking while it is visible.
        bool current(MediaItem item) =>
            mounted &&
            _tab == 0 &&
            (retrySheet == null
                ? _legadoShelfCurrent
                : retrySheet.mounted &&
                      ModalRoute.isCurrentOf(retrySheet) == true) &&
            ShelfStore.instance.containsItem(item);

        _legadoReport.begin(books.length, retry: retrySheet != null);
        var changed = false;
        var reason = '查更中断，请重试';
        try {
          final network = await (widget.connectivity ?? probeConnectivity)();
          if (!mounted) return;
          if (network?.online != true) {
            reason = '网络不可用，请联网后重试';
            return;
          }
          await (widget.legadoUpdates ?? const LegadoUpdates()).check(
            books,
            cache: widget.cacheStore ?? ChapterCacheStore.instance,
            isCurrent: current,
            onResult: _legadoReport.record,
            onUpdated: (item, chapters) {
              changed |= _applyChapterCount(item, chapters.length);
              final key = ShelfIdentity.contentKeyOf(item);
              final id = _historyByIdentity[key]?['chapterId']?.toString();
              final index = chapters.indexWhere((c) => c.itemId == id);
              final position = id != null && index >= 0
                  ? (id: id, sourceIndex: index, total: chapters.length)
                  : null;
              if (_cachedPositions[key] != position) {
                if (position == null) {
                  _cachedPositions.remove(key);
                } else {
                  _cachedPositions[key] = position;
                }
                changed = true;
              }
            },
          );
        } catch (error, stack) {
          AppLog.w('shelf', 'Legado 书架查更失败', error: error, stack: stack);
        } finally {
          if (mounted) {
            _legadoReport.finish(books, reason);
            if (changed) {
              _shelfDirty = true;
              if (_visible) _load();
            }
          }
        }
      },
      interval: Duration.zero,
      force: true,
    );
  }

  Future<void> _showLegadoReport() async {
    if (_legadoReport.running || _legadoReport.results.isEmpty) return;
    _legadoReport.prune();
    if (_legadoReport.results.isEmpty) return;
    final switchItem = await showModalBottomSheet<MediaItem>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => _LegadoUpdateSheet(
        report: _legadoReport,
        retry: () => _refreshLegado(_legadoReport.failures, retrySheet: sheet),
        cacheAdded: (result) =>
            (widget.legadoUpdates ?? const LegadoUpdates()).cacheAdded(
              result,
              cache: widget.cacheStore ?? ChapterCacheStore.instance,
              isCurrent: () =>
                  mounted &&
                  sheet.mounted &&
                  ModalRoute.isCurrentOf(sheet) == true &&
                  ShelfStore.instance.containsItem(result.item),
            ),
      ),
    );
    if (mounted &&
        switchItem != null &&
        ShelfStore.instance.containsItem(switchItem)) {
      await switchLegadoShelfBook(context, switchItem);
      if (mounted && !ShelfStore.instance.containsItem(switchItem)) {
        _legadoReport.prune();
      }
    }
  }

  Widget _legadoUpdateStrip() => ListenableBuilder(
    listenable: _legadoReport,
    builder: (context, _) {
      final report = _legadoReport;
      if (!report.running && report.results.isEmpty) {
        return const SizedBox.shrink();
      }
      final colors = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Material(
          color: colors.secondaryContainer,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  key: const ValueKey('legado-update-report'),
                  onTap: report.running ? null : _showLegadoReport,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
                    child: Row(
                      children: [
                        if (report.running)
                          SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(
                              value: report.checked / report.total,
                              strokeWidth: 2,
                            ),
                          )
                        else
                          Icon(
                            Icons.menu_book_rounded,
                            size: 18,
                            color: colors.onSecondaryContainer,
                          ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            report.summary,
                            semanticsLabel: report.running
                                ? report.summary
                                : '${report.summary}，查看查更结果',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(color: colors.onSecondaryContainer),
                          ),
                        ),
                        if (!report.running)
                          Icon(
                            Icons.chevron_right,
                            color: colors.onSecondaryContainer,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!report.running)
                IconButton(
                  tooltip: '收起查更结果',
                  icon: const Icon(Icons.close, size: 18),
                  color: colors.onSecondaryContainer,
                  onPressed: report.dismiss,
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _LegadoUpdateSheet extends StatefulWidget {
  const _LegadoUpdateSheet({
    required this.report,
    required this.retry,
    required this.cacheAdded,
  });

  final _LegadoUpdateReport report;
  final Future<void> Function() retry;
  final Future<void> Function(LegadoUpdateResult) cacheAdded;

  @override
  State<_LegadoUpdateSheet> createState() => _LegadoUpdateSheetState();
}

class _LegadoUpdateSheetState extends State<_LegadoUpdateSheet> {
  Set<String> get _queued => widget.report.queued;
  final _errors = <String, String>{};
  String? _starting;

  Future<void> _start(List<LegadoUpdateResult> rows) async {
    if (_starting != null || widget.report.running) return;
    for (final row in rows) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) break;
      setState(() {
        _starting = row.item.id;
        _errors.remove(row.item.id);
      });
      try {
        await widget.cacheAdded(row);
        if (identical(widget.report.results[row.item.id], row)) {
          _queued.add(row.item.id);
        }
      } catch (error) {
        _errors[row.item.id] = error is StateError
            ? error.message
            : '加入缓存失败，请重试';
      }
    }
    if (mounted) setState(() => _starting = null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.report,
    builder: (context, _) {
      final report = widget.report;
      final rows = report.results.values.toList();
      final ready = [
        for (final row in rows)
          if (row.added.isNotEmpty && !_queued.contains(row.item.id)) row,
      ];
      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '书源查更',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    const CloseButton(),
                  ],
                ),
              ),
              if (report.running)
                LinearProgressIndicator(value: report.checked / report.total),
              Flexible(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  shrinkWrap: true,
                  itemCount: rows.length + 1,
                  itemBuilder: (context, i) {
                    if (i != 0) return _row(context, rows[i - 1]);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(report.summary),
                        if (!report.running)
                          Wrap(
                            spacing: 8,
                            children: [
                              if (report.failures.isNotEmpty)
                                FilledButton.tonalIcon(
                                  onPressed: _starting == null
                                      ? widget.retry
                                      : null,
                                  icon: const Icon(Icons.refresh),
                                  label: const Text('仅重试失败'),
                                ),
                              if (ready.length > 1)
                                FilledButton.icon(
                                  onPressed: _starting == null
                                      ? () => _start(ready)
                                      : null,
                                  icon: const Icon(Icons.download_outlined),
                                  label: const Text('缓存全部新增'),
                                ),
                            ],
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _row(BuildContext context, LegadoUpdateResult row) {
    final item = row.item;
    final theme = Theme.of(context);
    final enabled = !widget.report.running && _starting == null;
    final queued = _queued.contains(item.id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 24),
        Text(item.title, style: theme.textTheme.titleMedium),
        if (item.badge.isNotEmpty)
          Text(item.badge, style: theme.textTheme.bodySmall),
        const SizedBox(height: 4),
        if (row.error case final error?)
          Text(error, style: TextStyle(color: theme.colorScheme.error))
        else ...[
          Text('最新章节 · ${row.latest}'),
          if (row.added.isEmpty)
            Text(row.baselineMissing ? '已记录当前目录，下次查更可比较新增章节' : '暂无新增'),
        ],
        if (_errors[item.id] case final message?)
          Text(message, style: TextStyle(color: theme.colorScheme.error)),
        if (row.canSwitch)
          TextButton.icon(
            onPressed: enabled ? () => Navigator.pop(context, item) : null,
            icon: const Icon(Icons.swap_horiz),
            label: const Text('换源'),
          )
        else if (row.added.isNotEmpty)
          TextButton.icon(
            onPressed: enabled && !queued ? () => _start([row]) : null,
            icon: Icon(queued ? Icons.check : Icons.download_outlined),
            label: Text(
              queued
                  ? '新增 ${row.added.length} 章已加入下载管理'
                  : _starting == item.id
                  ? '正在加入缓存'
                  : '缓存新增 ${row.added.length} 章',
            ),
          ),
      ],
    );
  }
}
