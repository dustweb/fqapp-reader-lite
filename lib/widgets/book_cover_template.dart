import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import '../services/book_cover_preferences.dart';

bool usesBookCover(MediaItem item) =>
    const {'book', 'manga', 'audio'}.contains(item.kind);

/// Preserve the surrounding grid's geometry even when the cover ratio changes.
Widget fitBookCover(Widget child, CoverRatio ratio) =>
    ratio == CoverRatio.original
    ? child
    : Center(
        child: AspectRatio(aspectRatio: ratio.value!, child: child),
      );

class BookCoverTemplate extends StatelessWidget {
  const BookCoverTemplate({
    super.key,
    required this.item,
    required this.design,
    required this.brightness,
  });
  final MediaItem item;
  final CoverDesign design;
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    final seed = item.id.trim().isEmpty
        ? item.title
        : ShelfIdentity.contentKeyOf(item);
    final path = design.spec.resolveCoverPath(seed);
    return LayoutBuilder(
      builder: (context, bounds) {
        final dark = brightness == Brightness.dark;
        final scheme = Theme.of(context).colorScheme;
        final ink = dark ? const Color(0xffffedcd) : const Color(0xff453128);
        final width = bounds.hasBoundedWidth ? bounds.maxWidth : 100.0;
        final height = bounds.hasBoundedHeight ? bounds.maxHeight : width * 1.4;
        final artwork = DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: dark
                  ? [const Color(0xff34323a), const Color(0xff201e22)]
                  : [
                      const Color(0xfffff5e3),
                      Color.alphaBlend(
                        scheme.primary.withValues(alpha: .13),
                        const Color(0xfff6dfc6),
                      ),
                    ],
            ),
          ),
          child: Padding(
            padding: EdgeInsets.all(width * .06),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(
                  width: .8,
                  color: ink.withValues(alpha: .30),
                ),
              ),
              child: Align(
                alignment: const Alignment(0, .72),
                child: Icon(
                  Icons.auto_stories_outlined,
                  size: width * .16,
                  color: ink.withValues(alpha: .35),
                ),
              ),
            ),
          ),
        );
        Widget image(String file) => Image.file(
          File(file),
          fit: BoxFit.cover,
          cacheWidth: (width * MediaQuery.devicePixelRatioOf(context))
              .ceil()
              .clamp(1, 1536),
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) {
            // An album file may have been removed independently of the default.
            final fallback = design.spec.defaultCoverPath;
            if (fallback == null || fallback.isEmpty || fallback == file) {
              return artwork;
            }
            return image(fallback);
          },
        );
        return SizedBox(
          width: width,
          height: height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (path == null) artwork else image(path),
              if (path != null && (design.title || design.author))
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0x99000000),
                        Color(0x77000000),
                        Color(0x22000000),
                      ],
                    ),
                  ),
                ),
              if (design.title || design.author)
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: width * .12,
                    vertical: height * .13,
                  ),
                  child: DefaultTextStyle(
                    style: TextStyle(
                      color: path != null ? Colors.white : ink,
                      fontFamily: 'Home Serif',
                      height: 1.32,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (design.title)
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: SizedBox(
                                width: width * .76,
                                child: Text(
                                  item.title.trim().isEmpty ? '无题' : item.title,
                                  textAlign: TextAlign.center,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: width * .15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (design.author && item.author.trim().isNotEmpty) ...[
                          SizedBox(height: height * .04),
                          // Reserve a readable single line before fitting the
                          // title in the remaining space, even on square covers.
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: height * .24,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: width * .76,
                                ),
                                child: Text(
                                  item.author,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: width * .085),
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (path == null) SizedBox(height: height * .11),
                      ],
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
