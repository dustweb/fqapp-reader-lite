import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../services/cached_library.dart';
import '../services/chapter_cache_store.dart';
import '../services/drama_feature_preferences.dart';
import '../services/library_store.dart';
import '../services/reader_chapter_order.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/shelf/shelf_cover_image.dart';
import '../widgets/shelf/shelf_empty.dart';
import '../widgets/shelf/shelf_kind_filter.dart';
import '../widgets/wenku/src/dock_layout.dart';
import 'audio_page.dart';
import 'cached_book_reader.dart';
import 'player_page.dart';

class LibraryCachedView extends StatefulWidget {
  const LibraryCachedView({
    super.key,
    required this.library,
    this.active = true,
    this.onBrowse,
    this.readerStore,
    this.emptyBuilder,
  });
  final CachedLibrary library;
  final bool active;
  final VoidCallback? onBrowse;
  final ReaderStore? readerStore;
  final WidgetBuilder? emptyBuilder;

  @override
  State<LibraryCachedView> createState() => _LibraryCachedViewState();
}

class _LibraryCachedViewState extends State<LibraryCachedView>
    with WidgetsBindingObserver {
  CachedLibrarySnapshot? _snapshot;
  String? _kind;
  bool _failed = false;
  bool _refreshing = false;
  bool _pending = false;
  bool _opening = false;
  final Set<String> _deleting = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.library.changes.addListener(_changed);
    _pending = true;
  }

  bool get _visible =>
      widget.active &&
      TickerMode.valuesOf(context).enabled &&
      (ModalRoute.isCurrentOf(context) ?? true);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pending && _visible) unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant LibraryCachedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _kind = null;
      unawaited(_reload());
    }
  }

  void _changed() {
    _pending = true;
    if (_visible && !_opening) unawaited(_reload());
  }

  @override
  void dispose() {
    widget.library.changes.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_reload());
  }

  Future<void> _reload() async {
    if (!_visible || _opening) {
      _pending = true;
      return;
    }
    if (_refreshing) {
      _pending = true;
      return;
    }
    _refreshing = true;
    do {
      _pending = false;
      try {
        final snapshot = await widget.library.load();
        if (mounted) {
          setState(() {
            _snapshot = snapshot;
            _failed = false;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _failed = true);
      }
    } while (mounted && _pending && _visible && !_opening);
    _refreshing = false;
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _delete(CachedContent entry) async {
    if (_deleting.contains(entry.key)) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '删除《${entry.item.title}》的缓存',
      message: entry.item.kind == 'book'
          ? '只清理缓存正文与目录，阅读历史和排版设置会保留。'
          : '已下载的 ${entry.progress}会从设备删除，联网后可重新缓存。${entry.toneId == null ? '' : '只删除当前音色的音频，章节正文缓存不受影响。'}',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _deleting.add(entry.key));
    try {
      await widget.library.remove(entry);
      await _reload();
    } catch (_) {
      _message('清理失败，请重试');
    } finally {
      if (mounted) setState(() => _deleting.remove(entry.key));
    }
  }

  Future<void> _open(CachedContent previous) async {
    if (_opening || _deleting.contains(previous.key)) return;
    _opening = true;
    try {
      // Recheck on tap: another page or the OS may have removed the files.
      final latest = await widget.library.load();
      if (!mounted) return;
      setState(() => _snapshot = latest);
      final matches = latest.entries.where((e) => e.key == previous.key);
      if (matches.isEmpty) {
        _message('缓存已失效，请重新下载');
        return;
      }
      final entry = matches.first;
      final item = entry.item;
      if (item.kind == 'book') {
        final opened = await openCachedBook(
          context,
          book: CachedBook(
            id: item.id,
            title: item.title,
            cover: item.cover,
            chapters: entry.chapters,
          ),
          cache: widget.library.novels,
          readerStore: widget.readerStore,
          startAtFirstCachedChapter: true,
        );
        if (!opened) _message('缓存章节无法打开，请从目录选择已缓存章节');
      } else {
        var audioStartIndex = entry.firstCachedIndex;
        if (item.kind == 'audio') {
          await ReaderChapterOrder.instance.load();
          if (!mounted) return;
          final orderedIndex = ReaderChapterOrder.instance
              .firstMatchingSourceIndex(
                item.id,
                entry.chapters,
                (chapter) => entry.cachedIds.contains(chapter.itemId),
              );
          if (orderedIndex >= 0) audioStartIndex = orderedIndex;
        }
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => item.kind == 'audio'
                ? AudioPage(
                    bookId: item.id,
                    title: item.title,
                    cover: item.cover,
                    chapters: entry.chapters,
                    startIndex: audioStartIndex,
                    initialToneId: entry.toneId,
                    resumeSession: false,
                    historyStore: widget.readerStore,
                    downloadStore: widget.library.audio,
                    voicesLoader: () async => const [],
                    sourceLoaderToneId: entry.toneId,
                    sourceLoader: (id, {toneId}) async {
                      final chapter = await widget.library.audio.chapter(
                        id,
                        toneId: entry.toneId!,
                      );
                      if (chapter == null ||
                          File(chapter.filePath).statSync().size !=
                              chapter.bytes) {
                        throw StateError('该章节未缓存');
                      }
                      return chapter.toSource();
                    },
                  )
                : PlayerPage(
                    bookId: item.id,
                    title: item.title,
                    cover: item.cover,
                    kind: item.kind,
                    eps: entry.chapters,
                    startIndex: entry.firstCachedIndex,
                    shortSeries: true,
                    historyStore: widget.readerStore,
                    store: widget.library.videos,
                  ),
          ),
        );
      }
    } catch (_) {
      _message('无法打开缓存，请重试');
    } finally {
      _opening = false;
      if (mounted) await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final entries =
        snapshot?.entries
            .where(
              (entry) =>
                  DramaFeaturePreferences.allowsKind(entry.item.kind) &&
                  (_kind == null || entry.item.kind == _kind),
            )
            .toList() ??
        const <CachedContent>[];
    return RefreshIndicator(
      onRefresh: _reload,
      child: CustomScrollView(
        key: const PageStorageKey('library-cached-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (_failed)
            SliverToBoxAdapter(
              child: TextButton(
                onPressed: _reload,
                child: const Text('无法读取缓存，点击重试'),
              ),
            ),
          if (snapshot != null && snapshot.failedKinds.isNotEmpty)
            SliverToBoxAdapter(
              child: TextButton(
                onPressed: _reload,
                child: Text('${snapshot.failedKinds.join('、')}缓存读取失败，点击重试'),
              ),
            ),
          if (snapshot == null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: _failed
                    ? const Text('离线缓存暂不可用')
                    : const CircularProgressIndicator(),
              ),
            )
          else ...[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              sliver: SliverToBoxAdapter(
                child: ShelfKindFilter(
                  selected: _kind,
                  onChanged: (kind) => setState(() => _kind = kind),
                ),
              ),
            ),
            if (_kind != null && entries.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text('暂无已缓存的${ShelfKindFilter.labels[_kind]}'),
                ),
              )
            else if (entries.isEmpty &&
                !_failed &&
                snapshot.failedKinds.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child:
                    widget.emptyBuilder?.call(context) ??
                    ShelfCachedEmptyState(onBrowse: widget.onBrowse),
              )
            else
              for (final group in ShelfKindFilter.labels.entries)
                if (group.key != null &&
                    entries.any((e) => e.item.kind == group.key)) ...[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                      child: Text(
                        group.value,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ),
                  SliverList.builder(
                    itemCount: entries
                        .where((e) => e.item.kind == group.key)
                        .length,
                    itemBuilder: (context, index) => _row(
                      entries
                          .where((e) => e.item.kind == group.key)
                          .elementAt(index),
                    ),
                  ),
                ],
            SliverToBoxAdapter(
              child: SizedBox(height: DockLayout.scrollPaddingOf(context) + 24),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(CachedContent entry) => ListTile(
    key: ValueKey('cached-${entry.key}'),
    contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
    leading: ShelfCoverImage(
      item: entry.item,
      width: 42,
      height: 56,
      radius: 5,
    ),
    title: Text(entry.item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: Text(
      '已缓存 ${entry.progress} · ${formatCacheBytes(entry.bytes)}${entry.toneId == null ? '' : '\n音色 ${entry.toneId}'}${entry.typeUnknown ? '\n旧缓存未记录类型（短剧/漫剧）' : ''}',
    ),
    onTap: () => _open(entry),
    trailing: IconButton(
      key: ValueKey('delete-cached-${entry.key}'),
      tooltip: '删除缓存',
      icon: const Icon(Icons.delete_outline),
      onPressed: _deleting.contains(entry.key) ? null : () => _delete(entry),
    ),
  );
}
