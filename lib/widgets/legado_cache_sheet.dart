import 'dart:async';

import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_download.dart';
import '../services/legado_book_service.dart';
import '../services/legado_cache_batch.dart';
import '../services/legado_cache_foreground.dart';
import '../services/legado_cache_queue.dart';
import '../services/legado_reader_bridge.dart';
import '../services/legado_reader_catalogue.dart';
import '../services/legado_source_store.dart';
import '../services/legado_webview_client.dart';
import '../services/reader_chapter_order.dart';
import 'home/home_sheet.dart';
import 'missing_text_chapters.dart';

/// [currentIndex] is a zero-based index into the original TOC, including
/// volume headings. The user's range follows the effective reading order.
Future<void> showLegadoCacheSheet(
  BuildContext context, {
  required LegadoBookSource source,
  required LegadoBookItem book,
  required List<LegadoChapterItem> chapters,
  required int currentIndex,
  bool fromReader = false,
  LegadoBookService? service,
  ChapterCache? cache,
}) async {
  final batch = LegadoCacheBatch(
    source: source,
    book: book,
    chapters: chapters,
    cache: cache,
    service: service,
  );
  if (batch.saved.chapters.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('目录中没有可缓存的章节')));
    return;
  }
  await ReaderChapterOrder.instance.load();
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
  await showHomeSheet<void>(
    context: context,
    title: '离线缓存',
    children: [_LegadoCachePanel(batch, currentIndex, fromReader)],
  );
}

/// Only an explicit tap on the cache action may fetch the directory. Opening
/// the shelf menu, pausing or resuming a task does not need this lookup.
Future<void> showShelfLegadoCacheSheet(
  BuildContext context, {
  required MediaItem item,
  ChapterCache? cache,
  LegadoBookService? service,
}) async {
  final store = LegadoSourceStore.instance;
  final engine = service ?? LegadoBookService.instance;
  LegadoBookSource? selected;
  final probe = LegadoBackgroundProbe(
    () =>
        context.mounted &&
        (selected == null || identical(store.findByKey(item.source), selected)),
  );
  Future<Widget> load() async {
    await store.init();
    final book = await LegadoReaderBridge.loadRememberedBook(item.id);
    final source = selected = store.findByKey(item.source);
    if (book == null ||
        book.scopedBookId != item.id ||
        source == null ||
        source.sourceId != book.sourceUrl) {
      return const Text('找不到原书或书源，请先重新打开书籍或换源。');
    }
    if (!source.enabled) {
      return const Text('原书源已停用，请先启用或换源。');
    }
    await ReaderChapterOrder.instance.load();
    return LegadoBookService.withSession<Widget>(source, () async {
      probe.check();
      final needInfo =
          source.needsBookInitialization ||
          (book.tocUrl.isEmpty &&
              (source.ruleBookInfo?.tocUrl.trim().isNotEmpty ?? false));
      final detail = needInfo ? await engine.bookInfo(source, book) : book;
      probe.check();
      final toc = await engine.toc(source, detail);
      probe.check();
      final batch = LegadoCacheBatch(
        source: source,
        book: detail,
        chapters: toc,
        cache: cache,
        service: engine,
      );
      if (batch.saved.chapters.isEmpty) {
        return const Text('目录中没有可缓存的章节。');
      }
      final index = await LegadoReaderBridge.savedChapterIndex(item.id, toc);
      return _LegadoCachePanel(batch, index, true);
    });
  }

  // A local failure may arrive before the sheet mounts its FutureBuilder.
  Future<Widget> panel() async {
    try {
      return await probe.run(const Duration(seconds: 30), load);
    } on LegadoWebViewUnavailableException {
      return const Text('书源需要验证，请打开书籍完成验证后再试。');
    } on TimeoutException {
      return const Text('目录加载超时，请稍后再试。');
    } catch (_) {
      return const Text('暂时无法获取目录，请检查网络或换源。');
    }
  }

  try {
    await showHomeSheet<void>(
      context: context,
      title: '离线缓存',
      children: [
        FutureBuilder<Widget>(
          future: panel(),
          builder: (context, snapshot) {
            return snapshot.data ??
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: LinearProgressIndicator(semanticsLabel: '正在读取目录'),
                );
          },
        ),
      ],
    );
  } finally {
    probe.cancel();
  }
}

class _LegadoCachePanel extends StatefulWidget {
  _LegadoCachePanel(this.batch, int? currentIndex, this.fromReader)
    : ordered = ReaderChapterOrder.instance.chapters(
        batch.saved.id,
        batch.saved.chapters,
      ) {
    final current = currentIndex == null
        ? null
        : batch.catalogue.readerIndex(currentIndex);
    start = current == null
        ? 0
        : ReaderChapterOrder.instance.isReversed(book.id)
        ? ordered.length - current - 1
        : current;
  }

  final LegadoCacheBatch batch;
  LegadoBookSource get source => batch.source;
  ChapterCache get cache => batch.cache;
  CachedBook get book => batch.saved;
  final List<Chapter> ordered;
  late final int start;
  final bool fromReader;

  @override
  State<_LegadoCachePanel> createState() => _LegadoCachePanelState();
}

class _LegadoCachePanelState extends State<_LegadoCachePanel> {
  late final _first = TextEditingController(text: '${widget.start + 1}');
  late final _last = TextEditingController(text: '${widget.ordered.length}');
  // Counts up to, but not including, an index in reading order. Range edits
  // should not rescan a long TOC with every digit typed.
  List<int>? _cachedBefore;
  int _storedCount = 0;
  Timer? _refreshTimer;
  bool _clearing = false;
  String? _notice;
  bool _readFailed = false;
  int _request = 0;
  int _taskRevision = 0;

  String get _id => widget.book.id;
  ChapterCacheStore? get _store => widget.cache is ChapterCacheStore
      ? widget.cache as ChapterCacheStore
      : null;
  ChapterDownloadState? get _state => WholeBookDownload.taskForBook(_id)?.value;
  bool get _enabled => LegadoReaderCatalogue.isEnabled(widget.source);

  ChapterDownloadState? _lastState;

  @override
  void initState() {
    super.initState();
    _lastState = _state;
    WholeBookDownload.changes.addListener(_changed);
    LegadoSourceStore.instance.addListener(_sourceChanged);
    _store?.changes.addListener(_cacheChanged);
    unawaited(_refreshCount());
  }

  @override
  void dispose() {
    WholeBookDownload.changes.removeListener(_changed);
    LegadoSourceStore.instance.removeListener(_sourceChanged);
    _store?.changes.removeListener(_cacheChanged);
    _refreshTimer?.cancel();
    _first.dispose();
    _last.dispose();
    super.dispose();
  }

  void _sourceChanged() => setState(() {});

  void _cacheChanged() {
    // The task already reports its own progress. Read the inventory once
    // when it stops, and coalesce independent reader/eviction notifications.
    if (_state?.running == true || _clearing) return;
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 200), _refreshCount);
  }

  void _changed() {
    final state = _state;
    if (identical(state, _lastState)) return;
    _lastState = state;
    _taskRevision++;
    if (state?.running == true) _notice = null;
    setState(() {});
    if (state?.running != true && !_clearing) unawaited(_refreshCount());
  }

  Future<void> _refreshCount() async {
    _refreshTimer?.cancel();
    final request = ++_request;
    try {
      final cached = await widget.cache.cachedChapterIds(_id);
      if (!mounted || request != _request) return;
      final counts = List<int>.filled(widget.ordered.length + 1, 0);
      for (var i = 0; i < widget.ordered.length; i++) {
        counts[i + 1] =
            counts[i] + (cached.contains(widget.ordered[i].itemId) ? 1 : 0);
      }
      setState(() {
        _cachedBefore = counts;
        _storedCount = cached.length;
        _readFailed = false;
      });
    } catch (_) {
      if (mounted && request == _request) {
        setState(() {
          _cachedBefore = null;
          _storedCount = 0;
          _readFailed = true;
        });
      }
    }
  }

  Future<void> _clearBook() async {
    final store = _store;
    if (store == null || _clearing) return;
    final bookId = _id;
    final state = _state;
    final revision = _taskRevision;
    final count = _storedCount;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('清除本书缓存？'),
        content: Text(
          '将删除「${widget.source.bookSourceName}」中《${widget.book.title}》的本地缓存（$_storedCount 章），包括已下载的正文和离线插图。书架和阅读进度会保留。'
          '${_enabled ? '' : '\n原书源已停用，清除后可能无法重新下载。'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('确认清除'),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    // A new batch may have started and then stopped while the dialog was
    // open. Its final state can be null again, just like the initial state.
    if (revision != _taskRevision ||
        count != _storedCount ||
        _state?.running == true ||
        _state?.paused == true) {
      setState(() => _notice = '缓存任务已变化，请重新确认。');
      return;
    }
    _refreshTimer?.cancel();
    _request++;
    setState(() {
      _clearing = true;
      _notice = null;
    });
    try {
      await store.clear(bookId: bookId);
      // The sheet may already have been dismissed. Only remove the exact
      // finished task the user confirmed, never a newer download.
      if (state != null &&
          identical(state, WholeBookDownload.taskForBook(bookId)?.value)) {
        WholeBookDownload.dismiss(bookId);
      }
      if (mounted) setState(() => _notice = '已清除本书缓存');
    } catch (_) {
      if (mounted) setState(() => _notice = '清除缓存失败，请稍后重试。');
    } finally {
      if (mounted) {
        await _refreshCount();
        if (mounted) setState(() => _clearing = false);
      }
    }
  }

  void _start(int first, int last) {
    if (!_enabled ||
        _clearing ||
        _state?.running == true ||
        _state?.paused == true) {
      return;
    }
    FocusScope.of(context).unfocus();
    _notice = null;
    try {
      widget.batch.startSelection(widget.ordered.getRange(first, last + 1));
    } on StateError catch (e) {
      setState(() => _notice = e.message);
    }
  }

  Widget _field(TextEditingController controller, String key, String label) =>
      TextField(
        key: ValueKey(key),
        controller: controller,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        onChanged: (_) => setState(() {}),
      );

  Widget _rangeFields() => LayoutBuilder(
    builder: (context, constraints) {
      final first = _field(_first, 'legado-cache-start', '起始章');
      final last = _field(_last, 'legado-cache-end', '结束章');
      if (constraints.maxWidth < 240 ||
          MediaQuery.textScalerOf(context).scale(16) * 11 >
              constraints.maxWidth) {
        return Column(children: [first, const SizedBox(height: 12), last]);
      }
      return Row(
        children: [
          Expanded(child: first),
          const SizedBox(width: 12),
          Expanded(child: last),
        ],
      );
    },
  );

  Widget _statusCard(ChapterDownloadState? state, int total) {
    final cached = _cachedBefore?.last;
    final task = state != null && (state.running || state.paused)
        ? state
        : null;
    final fraction = task?.fraction ?? (cached == null ? null : cached / total);
    final percentage = fraction == null ? null : '${(fraction * 100).floor()}%';
    final label = task != null
        ? '${task.paused ? '已暂停' : '本次已保存'} ${task.completed} / ${task.total} 章'
        : '已缓存 ${cached ?? '…'} / $total 章';
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.book.title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            if (_readFailed && task == null)
              TextButton(
                onPressed: _refreshCount,
                child: const Text('读取缓存失败，点击重试'),
              )
            else ...[
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 8,
                children: [
                  Text(label),
                  if (percentage != null)
                    Text(
                      percentage,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                ],
              ),
              if (fraction != null) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: fraction,
                  semanticsLabel: label,
                  semanticsValue: percentage,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(6),
                ),
              ],
            ],
            if (state != null && state.message != null && task == null) ...[
              const SizedBox(height: 8),
              Text(
                state.message!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: state.incomplete || state.failed
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (task != null)
              ValueListenableBuilder<String?>(
                valueListenable: LegadoCacheForeground.instance.notice,
                builder: (_, notice, _) => notice == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(notice),
                      ),
              ),
            if (task != null)
              ValueListenableBuilder<bool>(
                valueListenable: LegadoCacheQueue.instance.unavailable,
                builder: (_, unavailable, _) => unavailable
                    ? const Text('任务记录未保存，重启后可能需要重新选择缓存范围')
                    : const SizedBox.shrink(),
              ),
            if (_notice != null) ...[const SizedBox(height: 8), Text(_notice!)],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.ordered.length;
    final remaining = total - widget.start - 1;
    final state = _state;
    final ready = _enabled;
    final first = int.tryParse(_first.text) ?? 0;
    final last = int.tryParse(_last.text) ?? 0;
    final valid = first >= 1 && first <= last && last <= total;
    final counts = _cachedBefore;
    final reuse = valid && counts != null
        ? counts[last] - counts[first - 1]
        : null;
    final canStart =
        !_clearing && state?.running != true && state?.paused != true;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _statusCard(state, total),
        if (!ready) const Text('原书源已禁用或删除，已保存的章节仍可离线阅读。'),
        if (state != null && !_clearing && !state.isCompleted) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              if (state.running)
                OutlinedButton(
                  onPressed: () => WholeBookDownload.pause(_id),
                  child: const Text('暂停'),
                ),
              if (state.paused && ready)
                FilledButton(
                  onPressed: () => WholeBookDownload.resume(_id),
                  child: const Text('继续缓存'),
                ),
              if (state.running || state.paused)
                TextButton(
                  onPressed: () {
                    _notice = '已停止缓存，已保存的章节会保留';
                    unawaited(WholeBookDownload.cancel(_id));
                  },
                  child: const Text('停止缓存'),
                ),
              if (state.failed && ready)
                FilledButton(
                  onPressed: () => WholeBookDownload.retry(_id),
                  child: const Text('重试'),
                ),
            ],
          ),
          if (state.incomplete)
            MissingTextChapters(
              chapters: state.missingTextChapters,
              fetchErrors: state.textFetchErrors,
              onRetry: ready
                  ? (chapter) => WholeBookDownload.retry(_id, chapter: chapter)
                  : null,
              onRetryAll: ready ? () => WholeBookDownload.retry(_id) : null,
            ),
        ],
        if (ready && canStart) ...[
          const SizedBox(height: 14),
          Text(
            '当前第 ${widget.start + 1} 章 · ${widget.ordered[widget.start].title}',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (widget.fromReader && remaining > 0)
                for (final count in {
                  for (final n in const [10, 20, 50])
                    n > remaining ? remaining : n,
                })
                  OutlinedButton(
                    onPressed: () =>
                        _start(widget.start + 1, widget.start + count),
                    child: Text('后续 $count 章'),
                  ),
              OutlinedButton(
                onPressed: () => _start(widget.start, total - 1),
                child: const Text('从当前章到末章'),
              ),
              OutlinedButton(
                onPressed: () => _start(0, total - 1),
                child: const Text('缓存全本'),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _rangeFields(),
          const SizedBox(height: 8),
          if (!valid)
            Text('请输入 1 到 $total 之间的章号，结束章不能小于起始章。')
          else ...[
            Text(
              '${widget.ordered[first - 1].title} 至 ${widget.ordered[last - 1].title}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (reuse != null)
              Text(
                '已选 ${last - first + 1} 章 · 可复用 $reuse 章 · 待下载 ${last - first + 1 - reuse} 章',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
          const SizedBox(height: 8),
          FilledButton(
            onPressed: valid ? () => _start(first - 1, last - 1) : null,
            child: const Text('缓存所选范围'),
          ),
        ],
        const SizedBox(height: 8),
        const Text('章号按阅读顺序计算，不含分卷标题。关闭面板后可在下载管理查看任务。'),
        if (_clearing)
          const Text('正在清除本书缓存…')
        else if (canStart && _storedCount > 0 && _store != null)
          TextButton(
            onPressed: _clearBook,
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('清除本书缓存'),
          ),
      ],
    );
  }
}
