import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/audio_page_theme.dart';
import '../../services/book_cover_preferences.dart';
import '../../services/poster_cache.dart';

class AudioCoverImage extends StatelessWidget {
  final String url;

  const AudioCoverImage({
    super.key,
    required this.url,
    this.video = false,
    this.placeholder,
    this.iconColor,
    this.iconSize = 36,
    this.decodeWidth,
  });

  final bool video;
  final Color? placeholder;
  final Color? iconColor;
  final double iconSize;
  final int? decodeWidth;

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    final background = placeholder ?? theme.card;
    final fallback = ColoredBox(
      color: background,
      child: Icon(
        video ? LucideIcons.clapperboard : LucideIcons.book_open,
        color: iconColor ?? theme.muted,
        size: iconSize,
      ),
    );
    if (url.isEmpty) return fallback;
    final width =
        decodeWidth ?? (48 * MediaQuery.devicePixelRatioOf(context)).ceil();
    if (video) {
      return Image.network(
        url,
        fit: BoxFit.cover,
        cacheWidth: width,
        errorBuilder: (_, _, _) => fallback,
      );
    }

    return ColoredBox(
      color: background,
      child: CachedNetworkImage(
        // Retry a blocked load when connectivity returns. Keep the file
        // cache key unchanged so an offline card can use an existing copy.
        key: ValueKey(BookCoverScope.of(context).offlineOnly),
        cacheManager: PosterCache.instance,
        httpHeaders: PosterCacheFileService.coverHeaders,
        imageUrl: url,
        fit: BoxFit.contain,
        memCacheWidth: width,
        fadeInDuration: Duration.zero,
        fadeOutDuration: Duration.zero,
        placeholder: (context, _) => ColoredBox(color: background),
        errorWidget: (context, _, _) => fallback,
      ),
    );
  }
}
