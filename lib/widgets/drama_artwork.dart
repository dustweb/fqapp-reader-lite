import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/app_style_tokens.dart';
import '../services/poster_cache.dart';
import 'home/home_design.dart';
import 'home/home_archive.dart';
import 'shelf/shelf_cover_image.dart';

/// Keep the same thumbnail for a series across the profile and calendar.
class DramaArtwork extends StatelessWidget {
  const DramaArtwork({
    super.key,
    required this.id,
    required this.title,
    required this.url,
    required this.kind,
  });

  final String id;
  final String title;
  final String url;
  final String kind;

  @override
  Widget build(BuildContext context) {
    final radius = AppStyleTokens.of(context).coverRadius;
    final remote = url.isEmpty ? '' : ApiClient.instance.absoluteUrl(url);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: ShelfCoverImage(
        width: 50,
        height: 70,
        radius: radius,
        item: MediaItem(
          id: id,
          title: title,
          cover: isRemoteCover(remote) ? remote : '',
          author: '',
          badge: '',
          ep: '',
          kind: kind,
        ),
        fallback: _TitlePoster(title),
      ),
    );
  }
}

/// Borrow the archive shelf’s vertical title treatment for missing posters.
/// Use the title stem so sequels keep the same colour as the original work.
class _TitlePoster extends StatelessWidget {
  const _TitlePoster(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final glyphs = title
        .trim()
        .characters
        .where((c) => c.trim().isNotEmpty)
        .take(9)
        .toList();
    final stem = glyphs.take(4);
    final seed = stem.join().runes.fold(0, (n, c) => (n * 37 + c) & 0x7fffffff);
    const tones = [
      Color(0xff895345),
      Color(0xff36595a),
      Color(0xff405675),
      Color(0xff746344),
      Color(0xff684d65),
    ];
    final ink = p.eink ? p.ink : tones[seed % tones.length];
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.lerp(ink, Colors.white, p.eink ? 0 : .22)!,
              ink,
              Color.lerp(ink, Colors.black, .23)!,
            ],
          ),
        ),
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            textDirection: TextDirection.rtl,
            children: [
              _column(stem),
              if (glyphs.length > 4) ...[
                const SizedBox(width: 3),
                _column(
                  glyphs.length > 8
                      ? [...glyphs.skip(4).take(3), '…']
                      : glyphs.skip(4),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // Lettering is part of the poster, with the full accessible title beside it.
  Widget _column(Iterable<String> glyphs) => SizedBox(
    width: 17,
    child: RichText(
      text: TextSpan(
        text: glyphs.join('\n'),
        style: homeSerifStyle(size: 12.5, height: 1.18, color: Colors.white),
      ),
      textAlign: TextAlign.center,
      maxLines: 4,
      softWrap: false,
    ),
  );
}

/// The same person uses one avatar treatment in cast lists and profiles.
class DramaPortrait extends StatelessWidget {
  const DramaPortrait({
    super.key,
    required this.url,
    required this.initial,
    this.size = 40,
  });

  final String url;
  final String initial;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final fallback = Center(
      child: Text(
        initial,
        maxLines: 1,
        textScaler: TextScaler.noScaling,
        style: TextStyle(fontSize: size * .35, color: p.ink),
      ),
    );
    final image = url.isEmpty
        ? fallback
        : CachedNetworkImage(
            imageUrl: ApiClient.instance.absoluteUrl(url),
            cacheManager: PosterCache.instance,
            memCacheWidth: (size * 3).round(),
            fadeInDuration: Duration.zero,
            fadeOutDuration: Duration.zero,
            fit: BoxFit.cover,
            placeholder: (_, _) => fallback,
            errorWidget: (_, _, _) => fallback,
          );
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: p.soft,
        shape: BoxShape.circle,
        border: p.eink ? Border.all(color: p.line) : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: p.eink
          ? ColorFiltered(colorFilter: einkCoverFilter, child: image)
          : image,
    );
  }
}
