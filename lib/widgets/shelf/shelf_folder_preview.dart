import 'package:material_ui/material_ui.dart';

import '../../models/media_item.dart';
import '../../models/shelf_identity.dart';
import '../../models/shelf_view_state.dart';
import '../../services/app_style_tokens.dart';
import '../../services/shelf_view_store.dart';
import '../home/home_design.dart';
import 'shelf_cover_image.dart';

Future<void> showShelfFolderStyles(BuildContext context) async {
  final store = ShelfViewStore.instance;
  final choice = await showDialog<ShelfFolderStyle>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('书架文件夹样式'),
      children: [
        for (final style in ShelfFolderStyle.values)
          ListTile(
            leading: SizedBox(
              width: 36,
              height: 50,
              child: ShelfFolderPreview(style: style),
            ),
            title: Text(style.label),
            selected: store.state.folderStyle == style,
            trailing: store.state.folderStyle == style
                ? const Icon(Icons.check)
                : null,
            onTap: () => Navigator.pop(context, style),
          ),
      ],
    ),
  );
  if (choice == null) return;
  try {
    await store.setFolderStyle(choice);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('文件夹样式已更新，但未能保存')));
    }
  }
}

class ShelfFolderPreview extends StatelessWidget {
  const ShelfFolderPreview({super.key, required this.style, this.books});
  final ShelfFolderStyle style;
  // Null shows the settings sample. An empty list is a real empty folder.
  final List<MediaItem>? books;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final base = Color.alphaBlend(
      palette.ink.withValues(alpha: .065),
      palette.surface,
    );
    final radius = BorderRadius.circular(
      AppStyleTokens.of(context).coverRadius,
    );
    final stacked = style == ShelfFolderStyle.stacked;
    final framed = style == ShelfFolderStyle.grid;
    final count = books?.length ?? 4;
    if (count == 0) {
      return DecoratedBox(
        decoration: BoxDecoration(color: base, borderRadius: radius),
        child: Center(
          child: FractionallySizedBox(
            widthFactor: .42,
            child: FittedBox(
              child: Icon(Icons.folder_open_rounded, color: palette.muted),
            ),
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, bounds) {
        final w = bounds.maxWidth;
        final h = bounds.maxHeight;
        final inset = framed ? w * .08 : 0.0;
        final gap = w * (framed ? .055 : .035);
        final width = stacked ? w * .76 : (w - 2 * inset - gap) / 2;
        final height = stacked ? h * .76 : (h - 2 * inset - gap) / 2;
        final step = count > 1 ? .24 / (count - 1) : 0.0;
        final corner = BorderRadius.circular(width * .07);
        return DecoratedBox(
          decoration: BoxDecoration(
            color: framed ? base : null,
            borderRadius: radius,
          ),
          child: Stack(
            children: [
              for (int i = (stacked ? count : 4) - 1; i >= 0; i--)
                Positioned(
                  // Gapless playback must never carry artwork across books.
                  key: books != null && i < count
                      ? ValueKey(ShelfIdentity.storageKeyOf(books![i]))
                      : ValueKey(i),
                  left: stacked
                      ? w * (count == 1 ? .12 : step * i)
                      : inset + (i % 2) * (width + gap),
                  top: stacked
                      ? h * (count == 1 ? .12 : .24 - step * i)
                      : inset + (i ~/ 2) * (height + gap),
                  width: width,
                  height: height,
                  child: Container(
                    decoration: BoxDecoration(
                      color: i >= count
                          ? (framed ? palette.surface : base)
                          : null,
                      borderRadius: corner,
                      boxShadow: stacked && !palette.eink
                          ? const [
                              BoxShadow(
                                color: Colors.black26,
                                blurRadius: 3,
                                offset: Offset(1, 1),
                              ),
                            ]
                          : null,
                    ),
                    foregroundDecoration: stacked
                        ? BoxDecoration(
                            border: Border.all(color: palette.surface),
                            borderRadius: corner,
                          )
                        : null,
                    clipBehavior: Clip.antiAlias,
                    child: i >= count
                        ? null
                        : books == null
                        ? ColoredBox(
                            color: palette.ink.withValues(alpha: .85 - .16 * i),
                          )
                        : ShelfCoverImage(
                            item: books![i],
                            width: width,
                            height: height,
                          ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
