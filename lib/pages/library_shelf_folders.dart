part of 'library_page.dart';

/// Folders have no book identity. Only real, directly visible books may enter
/// selection, removal, export or the 3D carousel.
sealed class _ShelfCell {}

final class _ShelfFolder implements _ShelfCell {
  const _ShelfFolder(this.id, this.name, this.count, this.pinnedAt);
  final String id;
  final String name;
  final int count;
  final int? pinnedAt;
}

final class _ShelfContent {
  const _ShelfContent.plain(this.books) : cells = books, _total = null;
  const _ShelfContent._(this.cells, this.books, this._total);

  final List<_ShelfCell> cells;
  final List<_ShelfEntry> books;
  final int? _total;
  int get bookCount => _total ?? books.length;

  /// Collapse the already filtered, sorted projection in one pass. An ordinary
  /// folder occupies its first book's slot, after directly pinned books.
  /// Empty folders follow in creation order unless a filter excludes them.
  factory _ShelfContent.grouped(
    List<_ShelfEntry> entries,
    ShelfGroupStore store, {
    required bool includeEmpty,
  }) {
    final groups = store.groups;
    if (groups.isEmpty) return _ShelfContent.plain(entries);
    final counts = <String, int>{};
    final books = <_ShelfEntry>[];
    final positions = <String, int>{};
    var pinnedBooks = 0;
    for (final entry in entries) {
      final id = store.groupOfKey(entry.contentKey);
      if (id == ShelfCategory.unfiled) {
        books.add(entry);
        if (entry.pinned) pinnedBooks++;
      } else {
        positions.putIfAbsent(id, () => books.length);
        counts[id] = (counts[id] ?? 0) + 1;
      }
    }
    final pinned = <_ShelfFolder>[];
    final cells = <_ShelfCell>[];
    var cursor = 0;
    for (final id in [
      ...positions.keys,
      if (includeEmpty)
        ...groups.keys.where((id) => !positions.containsKey(id)),
    ]) {
      final folder = _ShelfFolder(
        id,
        groups[id]!,
        counts[id] ?? 0,
        store.pinnedAt(id),
      );
      if (folder.pinnedAt != null) {
        pinned.add(folder);
        continue;
      }
      final offset = positions[id] ?? books.length;
      while (cursor < pinnedBooks || cursor < offset) {
        cells.add(books[cursor++]);
      }
      cells.add(folder);
    }
    pinned.sort((a, b) {
      final order = b.pinnedAt!.compareTo(a.pinnedAt!);
      return order != 0 ? order : a.id.compareTo(b.id);
    });
    cells.addAll(books.skip(cursor));
    cells.insertAll(0, pinned);
    return _ShelfContent._(cells, books, entries.length);
  }
}

class _FolderTile extends StatelessWidget {
  const _FolderTile({
    super.key,
    required this.folder,
    required this.grid,
    required this.onOpen,
    required this.onPin,
  });
  final _ShelfFolder folder;
  final bool grid;
  final VoidCallback? onOpen;
  final VoidCallback? onPin;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final pinned = folder.pinnedAt != null;
    final accent = palette.accentText;
    final pin = IconButton(
      key: ValueKey('shelf-folder-pin-${folder.id}'),
      tooltip: '${pinned ? '取消置顶' : '置顶'}文件夹 ${folder.name}',
      onPressed: onPin,
      color: pinned ? accent : palette.muted,
      iconSize: 18,
      icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined),
    );
    final title = Text(
      folder.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: palette.ink,
        fontWeight: FontWeight.w600,
        fontSize: grid ? 14 : 16,
      ),
    );
    final count = Text(
      '${folder.count} 本',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: palette.muted, fontSize: 12),
    );
    final icon = Icon(
      folder.count == 0 ? Icons.folder_open_rounded : Icons.folder_rounded,
      color: accent,
      size: grid ? 56 : 42,
    );
    final tile = Material(
      color: grid && !palette.eink
          ? Color.alphaBlend(
              palette.accentFill.withValues(alpha: .06),
              palette.surface,
            )
          : palette.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(HomePalette.panelRadiusOf(context)),
        side: BorderSide(color: palette.line, width: palette.eink ? 1 : .6),
      ),
      child: InkWell(
        onTap: onOpen,
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.35,
          child: grid
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 34, 8, 12),
                      child: Column(
                        children: [
                          Expanded(
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: icon,
                              ),
                            ),
                          ),
                          title,
                          const SizedBox(height: 3),
                          count,
                        ],
                      ),
                    ),
                    Positioned(top: 0, right: 0, child: pin),
                  ],
                )
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 6, 16),
                  child: Row(
                    children: [
                      icon,
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [title, const SizedBox(height: 4), count],
                        ),
                      ),
                      pin,
                    ],
                  ),
                ),
        ),
      ),
    );
    if (!grid || palette.isClassic) return tile;
    // Archive grid rows use an unconstrained SliverList. Follow the same
    // cover ratio and fixed-density geometry as ShelfBookGridTile.
    final geometry = BookGridScope.of(context);
    if (geometry?.fixed == true) {
      return SizedBox(height: geometry!.rowHeight, child: tile);
    }
    return LayoutBuilder(
      builder: (context, constraints) => SizedBox(
        height:
            constraints.maxWidth / BookCollectionLayout.gridCoverAspectRatio +
            10 +
            MediaQuery.textScalerOf(context).scale(14) * 1.4 +
            4 +
            48,
        child: tile,
      ),
    );
  }
}
