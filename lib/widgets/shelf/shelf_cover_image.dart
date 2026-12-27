import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../models/media_item.dart';
import '../../services/app_theme.dart';
import '../../services/book_cover_preferences.dart';
import '../book_cover_template.dart';
import '../../services/poster_cache.dart';
import '../../services/shelf_store.dart';
import '../../services/theme_package.dart';
import '../home/home_archive.dart' show einkCoverFilter, homeSerifStyle;
import '../reader/heif_illustration_provider.dart';
import '../wenku/wenku_archive.dart' show ArchiveDesign;
import 'book_binding.dart';

/// The cover pipeline shared by the archive carousel, the shelf tiles and the
/// existing `bookshelf_card` cards. It keeps fqapp's single poster cache,
/// file/svg local covers and the e-ink grayscale treatment.
///
/// Upstream `NovelCover` loads through `LegacyCover`/`LocalBookMedia`
/// (`W/lib/app_ui.dart:1531-1748`). Those are a second cache; fqapp maps the
/// remote path to `PosterCache` and the local path to direct file reads.

bool isRemoteCover(String value) {
  final lower = value.toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

/// Decoded pixel width for a logical [width], matching the upstream cap.
int shelfCoverDecodeWidth(double width, double devicePixelRatio) =>
    (width * devicePixelRatio).ceil().clamp(1, 1536);

/// Max decoded height paired with [decodeWidth] when routing Windows HEIC
/// covers through [HeifIllustrationProvider], keeping precache and paint keys
/// identical.
int shelfCoverHeifMaxHeight(int decodeWidth) =>
    (decodeWidth * 2).clamp(1, 3072);

/// Applies the active package's cover shape and optional readability overlay.
/// The `radius` remains the inherited style's rounded value when no package
/// cover shape is selected. E-ink always uses the inherited neutral treatment.
Widget applyThemeCoverStyle(
  BuildContext context,
  Widget child, {
  double radius = 0,
  bool includeOverlay = true,
  ThemeCoverSpec? override,
}) {
  final spec = einkModeNotifier.value
      ? null
      : override ?? Theme.of(context).extension<ThemePresentation>()?.covers;
  Widget styled = child;
  if (includeOverlay && spec?.overlay == true) {
    styled = Stack(
      fit: StackFit.expand,
      children: [
        child,
        const IgnorePointer(
          child: DecoratedBox(
            key: ValueKey('theme-cover-overlay'),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0.42, 1],
                colors: [Colors.transparent, Color(0xB8000000)],
              ),
            ),
          ),
        ),
      ],
    );
  }
  return switch (spec?.shape ?? 'rounded') {
    'square' => ClipRect(child: styled),
    'oval' => ClipOval(child: styled),
    _ =>
      radius > 0
          ? ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: styled,
            )
          : styled,
  };
}

/// The [ImageProvider] used for remote and raster file covers.
///
/// SVG covers cannot be decoded by `Image`; [ShelfCoverImage] renders those
/// with `SvgPicture.file`.
///
/// Throws [ArgumentError] when [url] is empty or names an `.svg`: callers that
/// handle arbitrary covers must use [ShelfCoverImage] (which branches first),
/// or check [isRemoteCover]/the extension themselves. Never call this for a
/// blank placeholder.
ImageProvider<Object> shelfCoverImageProvider(
  String url,
  double width,
  double devicePixelRatio, {
  int? decodeWidth,
  bool bookCover = true,
  @visibleForTesting bool? useHeifBridge,
  @visibleForTesting HeifBytesLoader? heifLoader,
  @visibleForTesting HeifPngDecoder? heifDecoder,
}) {
  final value = url.trim();
  final resolvedWidth =
      decodeWidth ?? shelfCoverDecodeWidth(width, devicePixelRatio);
  if (isRemoteCover(value)) {
    if (useHeifBridge ?? shouldUseHeifBridge(value)) {
      return HeifIllustrationProvider(
        value,
        maxWidth: resolvedWidth,
        maxHeight: shelfCoverHeifMaxHeight(resolvedWidth),
        loader:
            heifLoader ??
            (bookCover
                ? (url) => loadCachedIllustrationBytes(
                    url,
                    cache: const PosterCacheHeifCache.bookCover(),
                  )
                : null),
        decoder: heifDecoder,
      );
    }
    // 与 [ShelfCoverImage] 的 CachedNetworkImage(memCacheWidth) 保持同一个
    // provider 形状：磁盘缓存键只看 URL，内存缓存键才会带上解码宽度。
    // 直接用 `maxWidth:` 会改掉磁盘键，预热写进去的文件显示时再下一遍。
    return ResizeImage.resizeIfNeeded(
      resolvedWidth,
      null,
      CachedNetworkImageProvider(
        value,
        cacheManager: PosterCache.instance,
        headers: bookCover ? PosterCacheFileService.coverHeaders : null,
      ),
    );
  }
  if (value.isEmpty || _isSvgPath(value)) {
    throw ArgumentError.value(
      url,
      'url',
      'No image provider for an empty or SVG cover',
    );
  }
  return ResizeImage.resizeIfNeeded(
    resolvedWidth,
    null,
    FileImage(File(value)),
  );
}

/// Warms the poster for [url] at the same resolution the face will use.
/// Local covers and SVGs are skipped: there is no cache entry to warm.
Future<void> precacheShelfCover(
  BuildContext context,
  String url,
  double width, {
  double? devicePixelRatio,
  MediaItem? item,
}) async {
  final value = url.trim();
  if (!isRemoteCover(value)) return;
  final prefs = BookCoverPreferences.instance;
  if ((item == null || usesBookCover(item)) &&
      (prefs.offlineOnly || prefs.value.preferTemplate)) {
    return;
  }
  final ratio = devicePixelRatio ?? MediaQuery.devicePixelRatioOf(context);
  try {
    await precacheImage(
      shelfCoverImageProvider(
        value,
        width,
        ratio,
        bookCover: item == null || usesBookCover(item),
      ),
      context,
      onError: (_, _) {},
    );
  } catch (_) {
    // The visible face keeps its normal error/retry path.
  }
}

File? _coverFile(String value) {
  final path = value.toLowerCase().startsWith('file://')
      ? Uri.tryParse(value)?.toFilePath() ?? ''
      : value;
  return path.isEmpty ? null : File(path);
}

bool _isSvgPath(String value) {
  final path = value.toLowerCase().startsWith('file://')
      ? Uri.tryParse(value)?.path ?? value
      : value;
  return path.toLowerCase().endsWith('.svg');
}

/// Archive fallback face for books without a usable cover.
///
/// Retains the archive stock, radius and typography. The binding is confined
/// to generated book covers and sits behind the title and author.
class ShelfCoverFallback extends StatelessWidget {
  const ShelfCoverFallback({
    super.key,
    required this.item,
    required this.width,
    required this.height,
    this.applyThemeStyle = true,
  });
  final MediaItem item;
  final double width, height;
  final bool applyThemeStyle;

  static const Key coverKey = Key('shelf-cover-fallback');

  @override
  Widget build(BuildContext context) {
    final title = item.title.trim();
    final book = usesBookCover(item);
    final content = ColoredBox(
      color: BookBinding.stock,
      child: CustomPaint(
        painter: book
            ? BookBinding(
                item,
                shelf: true,
                monochrome:
                    einkModeNotifier.value ||
                    MediaQuery.highContrastOf(context),
              )
            : null,
        child: Padding(
          padding: EdgeInsets.all(width * .11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Flexible(
                child: Text(
                  title.isEmpty ? '未命名作品' : title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textScaler: TextScaler.noScaling,
                  style: homeSerifStyle(
                    color: Colors.white,
                    size: width * .16,
                    height: 1.25,
                  ),
                ),
              ),
              if (height >= width &&
                  height > 28 &&
                  item.author.trim().isNotEmpty) ...[
                SizedBox(height: (width * .06).clamp(0.0, 8.0)),
                Text(
                  item.author.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .9),
                    fontSize: (width * .085).clamp(7.0, double.infinity),
                    height: 1.15,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return SizedBox(
      key: coverKey,
      width: width,
      height: height,
      child: applyThemeStyle
          ? applyThemeCoverStyle(
              context,
              content,
              radius: ArchiveDesign.coverRadius,
            )
          : content,
    );
  }
}

/// Renders one shelf cover: remote posters through [PosterCache], local
/// raster files, SVG files, the e-ink grayscale filter and a caller-provided
/// fallback.
class ShelfCoverImage extends StatelessWidget {
  const ShelfCoverImage({
    super.key,
    required this.item,
    required this.width,
    required this.height,
    this.fallback,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.editingCover = false,
    this.radius = 0,
    this.decodeWidth,
    @visibleForTesting this.useHeifBridge,
    @visibleForTesting this.heifLoader,
    @visibleForTesting this.heifDecoder,
  });
  final MediaItem item;
  final double width, height;
  final Widget? fallback;
  final BoxFit fit;
  final Alignment alignment;

  /// The editor owns its draft, including a deliberate clear.
  final bool editingCover;
  final double radius;
  final int? decodeWidth;
  @visibleForTesting
  final bool? useHeifBridge;
  @visibleForTesting
  final HeifBytesLoader? heifLoader;
  @visibleForTesting
  final HeifPngDecoder? heifDecoder;

  @override
  Widget build(BuildContext context) {
    final settings = BookCoverScope.of(context);
    final options = usesBookCover(item)
        ? settings.value
        : const BookCoverOptions();
    final brightness = Theme.of(context).brightness;
    final design = options.custom ? options.design(brightness) : null;
    final baseFallback = fallback ?? _fallback();
    final overridePath = editingCover
        ? item.cover.trim()
        : usesBookCover(item) && item.id.trim().isNotEmpty
        ? ShelfStore.instance.editedCoverOf(item)
        : null;
    final original = item.cover.trim();
    final preferred = overridePath ?? (options.preferTemplate ? '' : original);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final decode = decodeWidth ?? shelfCoverDecodeWidth(width, ratio);
    final coverSpec =
        design?.spec ??
        (einkModeNotifier.value
            ? null
            : Theme.of(context).extension<ThemePresentation>()?.covers);
    final seedKey = item.id.trim().isNotEmpty
        ? '${item.kind}:${item.id.trim()}'
        : item.title.trim();
    final themeCoverPath = coverSpec?.resolveCoverPath(seedKey);
    final Widget placeholder =
        design != null || (options.active && themeCoverPath == null)
        ? BookCoverTemplate(
            item: item,
            design: design ?? const CoverDesign(),
            brightness: brightness,
          )
        : themeCoverPath != null && themeCoverPath.isNotEmpty
        ? Image.file(
            File(themeCoverPath),
            key: const ValueKey('theme-shelf-cover'),
            fit: fit,
            cacheWidth: decode,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => baseFallback,
          )
        : baseFallback;
    // Build the next candidate only on failure. A loading placeholder must
    // never start a speculative network request for the original image.
    Widget source(String value, Widget Function() onMissing) {
      final Widget art;
      if (value.isEmpty) {
        return placeholder;
      } else if (isRemoteCover(value) &&
          options.wifiOnly &&
          settings.offlineOnly) {
        art = _OfflineCover(
          key: ValueKey(value),
          url: value,
          lookup: settings.lookupCached ?? _cachedCoverPath,
          onMissing: onMissing,
          bridge: useHeifBridge ?? shouldUseHeifBridge(value),
          decode: decode,
          fit: fit,
          alignment: alignment,
          placeholder: placeholder,
        );
      } else if (isRemoteCover(value)) {
        if (useHeifBridge ?? shouldUseHeifBridge(value)) {
          art = Image(
            image: shelfCoverImageProvider(
              value,
              width,
              ratio,
              decodeWidth: decode,
              useHeifBridge: true,
              bookCover: usesBookCover(item),
              heifLoader: heifLoader,
              heifDecoder: heifDecoder,
            ),
            fit: fit,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            frameBuilder: (_, child, frame, wasSynchronouslyLoaded) {
              if (wasSynchronouslyLoaded || frame != null) return child;
              return placeholder;
            },
            errorBuilder: (_, _, _) => onMissing(),
          );
        } else {
          art = CachedNetworkImage(
            cacheManager: PosterCache.instance,
            imageUrl: value,
            httpHeaders: usesBookCover(item)
                ? PosterCacheFileService.coverHeaders
                : null,
            fit: fit,
            alignment: alignment,
            memCacheWidth: decode,
            // New grid cells enter the viewport continuously while scrolling.
            // A fade on every cache miss reads as a flash and keeps compositing
            // work on the scroll path; paint the cached result as soon as ready.
            fadeInDuration: Duration.zero,
            fadeOutDuration: Duration.zero,
            placeholderFadeInDuration: Duration.zero,
            useOldImageOnUrlChange: true,
            placeholder: (_, _) => placeholder,
            errorWidget: (_, _, _) => onMissing(),
          );
        }
      } else {
        final file = _coverFile(value);
        if (file == null) {
          art = onMissing();
        } else if (_isSvgPath(value)) {
          art = SvgPicture.file(
            file,
            fit: fit,
            placeholderBuilder: (_) => placeholder,
            errorBuilder: (_, _, _) => onMissing(),
          );
        } else {
          art = Image.file(
            file,
            fit: fit,
            cacheWidth: decode,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => onMissing(),
          );
        }
      }
      return art;
    }

    final art = source(preferred, () {
      if (options.preferTemplate || original.isEmpty || original == preferred) {
        return placeholder;
      }
      return source(original, () => placeholder);
    });
    Widget result = art;
    if (einkModeNotifier.value) {
      result = ColorFiltered(colorFilter: einkCoverFilter, child: result);
    }
    final styled = applyThemeCoverStyle(
      context,
      result,
      radius: radius,
      override: design?.spec,
    );
    return SizedBox(
      width: width,
      height: height,
      child: fitBookCover(styled, design?.ratio ?? CoverRatio.original),
    );
  }

  Widget _fallback() => ShelfCoverFallback(
    item: item,
    width: width,
    height: height,
    applyThemeStyle: false,
  );
}

Future<String?> _cachedCoverPath(String url) async =>
    (await PosterCache.instance.getFileFromCache(url))?.file.path;

/// CacheManager.getFileFromCache never refreshes a stale file over the network.
/// Cache the lookup per URL, including while rebuilding a scrolling shelf.
class _OfflineCover extends StatefulWidget {
  const _OfflineCover({
    super.key,
    required this.url,
    required this.lookup,
    required this.onMissing,
    required this.bridge,
    required this.decode,
    required this.fit,
    required this.alignment,
    required this.placeholder,
  });
  final String url;
  final bool bridge;
  final Widget Function() onMissing;
  final Future<String?> Function(String) lookup;
  final int decode;
  final BoxFit fit;
  final Alignment alignment;
  final Widget placeholder;
  @override
  State<_OfflineCover> createState() => _OfflineCoverState();
}

class _OfflineCoverState extends State<_OfflineCover> {
  late final Future<String?> cached = widget.lookup(widget.url);
  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: cached,
    builder: (context, snapshot) {
      final path = snapshot.data;
      if (snapshot.connectionState != ConnectionState.done) {
        return widget.placeholder;
      }
      if (path == null) return widget.onMissing();
      if (widget.bridge) {
        // Use a local key and loader: never revalidate a stale URL on mobile.
        final file = File(path);
        return Image(
          image: HeifIllustrationProvider(
            file.uri.toString(),
            maxWidth: widget.decode,
            maxHeight: shelfCoverHeifMaxHeight(widget.decode),
            loader: (_) => file.readAsBytes(),
          ),
          fit: widget.fit,
          alignment: widget.alignment,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => widget.onMissing(),
        );
      }
      return Image.file(
        File(path),
        fit: widget.fit,
        alignment: widget.alignment,
        cacheWidth: widget.decode,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => widget.onMissing(),
      );
    },
  );
}
