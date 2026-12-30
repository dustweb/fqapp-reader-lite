import 'package:material_ui/material_ui.dart';

import '../../models/media_item.dart';
import '../../services/chapter_cache_store.dart';
import '../../services/chapter_download.dart';
import '../../services/legado_source_store.dart';
import 'shelf_cover_image.dart';

/// Only reads shelf metadata, the local inventory and live task progress.
/// Getting a fresh directory is an explicit action, even for an empty shelf cache.
class ShelfLegadoActions extends StatelessWidget {
  const ShelfLegadoActions({
    super.key,
    required this.item,
    required this.readingText,
    required this.groupName,
    required this.cache,
    required this.onEdit,
    required this.onCache,
    required this.onSwitch,
    required this.onCheck,
  });

  final MediaItem item;
  final String? readingText;
  final String? groupName;
  final ChapterCache cache;
  final VoidCallback onEdit, onCache, onSwitch, onCheck;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final id = item.id;
    final store = LegadoSourceStore.instance;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tooltip(
                message: '编辑封面',
                child: InkWell(
                  key: const Key('shelf-quick-cover'),
                  onTap: onEdit,
                  borderRadius: BorderRadius.circular(8),
                  child: Stack(
                    children: [
                      ShelfCoverImage(
                        item: item,
                        width: 66,
                        height: 94,
                        radius: 8,
                      ),
                      const Positioned(
                        right: 4,
                        bottom: 4,
                        child: CircleAvatar(
                          backgroundColor: Colors.black54,
                          radius: 12,
                          child: Icon(
                            Icons.edit_outlined,
                            color: Colors.white,
                            size: 16,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: theme.textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (item.author.trim().isNotEmpty || groupName != null)
                      Text(
                        [
                          if (item.author.trim().isNotEmpty) item.author,
                          ?groupName,
                        ].join(' · '),
                        style: theme.textTheme.bodySmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 4),
                    ListenableBuilder(
                      listenable: store,
                      builder: (context, _) {
                        final source = store.findByKey(item.source);
                        final name =
                            source?.bookSourceName ??
                            (item.badge.isEmpty ? '原书源' : item.badge);
                        final status = source == null
                            ? ' · 已移除'
                            : source.enabled
                            ? ''
                            : ' · 已停用';
                        return Text(
                          '$name$status',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.primary,
                          ),
                        );
                      },
                    ),
                    Text(
                      readingText ?? '尚未阅读',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ListenableBuilder(
            listenable: Listenable.merge([WholeBookDownload.changes, store]),
            builder: (context, _) {
              final state = WholeBookDownload.taskForBook(id)?.value;
              if (state == null || !(state.running || state.paused)) {
                return _StoredCount(
                  id: id,
                  cache: cache,
                  issue: state?.failed == true
                      ? '上次缓存失败'
                      : state?.incomplete == true
                      ? '部分章节缺失'
                      : null,
                );
              }
              final canResume = store.findByKey(item.source)?.enabled == true;
              final status = state.running ? '缓存中' : '已暂停';
              final label = '$status · ${state.completed}/${state.total} 章';
              return Material(
                color: colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 6, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(label, style: theme.textTheme.labelLarge),
                            const SizedBox(height: 6),
                            LinearProgressIndicator(
                              value: state.fraction,
                              semanticsLabel: label,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        key: const Key('shelf-cache-toggle'),
                        tooltip: state.running ? '暂停缓存' : '继续缓存',
                        onPressed: state.running
                            ? () => WholeBookDownload.pause(id)
                            : canResume
                            ? () => WholeBookDownload.resume(id)
                            : null,
                        icon: Icon(
                          state.running ? Icons.pause : Icons.play_arrow,
                        ),
                      ),
                      IconButton(
                        tooltip: '停止缓存并保留已下载章节',
                        onPressed: () => WholeBookDownload.cancel(id),
                        icon: const Icon(Icons.stop_outlined),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 4),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextButton.icon(
                key: const Key('shelf-quick-cache'),
                onPressed: onCache,
                icon: const Icon(Icons.download_outlined),
                label: const Text('缓存'),
              ),
              TextButton.icon(
                key: const Key('shelf-quick-check-updates'),
                onPressed: onCheck,
                icon: const Icon(Icons.refresh),
                label: const Text('查更'),
              ),
              TextButton.icon(
                key: const Key('shelf-quick-switch-source'),
                onPressed: onSwitch,
                icon: const Icon(Icons.swap_horiz),
                label: const Text('换源'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StoredCount extends StatefulWidget {
  const _StoredCount({required this.id, required this.cache, this.issue});

  final String id;
  final ChapterCache cache;
  final String? issue;

  @override
  State<_StoredCount> createState() => _StoredCountState();
}

class _StoredCountState extends State<_StoredCount> {
  late final _ids = widget.cache.cachedChapterIds(widget.id);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Set<String>>(
      future: _ids,
      builder: (context, snapshot) {
        final text = snapshot.hasError
            ? '暂时无法读取缓存'
            : switch (snapshot.data?.length) {
                null => '正在读取缓存…',
                0 => '尚未缓存',
                final count => '已缓存 $count 章',
              };
        return Text(
          [text, ?widget.issue].join(' · '),
          style: Theme.of(context).textTheme.bodyMedium,
        );
      },
    );
  }
}
