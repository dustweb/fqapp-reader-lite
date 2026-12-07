import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/app_theme.dart';
import '../../services/audio_floating_routes.dart';
import '../../services/chapter_text_formatter.dart';
import '../../services/poster_cache.dart';
import '../../services/wic_heif_decoder.dart';
import 'eink_image_provider.dart';
import 'heif_illustration_provider.dart';

typedef ReaderImageProviderFactory =
    ImageProvider<Object> Function(ChapterImage image);

class ReaderIllustration extends StatefulWidget {
  final ChapterImage image;
  final ReaderImageProviderFactory? providerFactory;
  final bool allowFullscreen;

  /// 章节正文插图在 Windows 上走 HEIC 桥；评论配图等缩略图显式传 false，
  /// 保持原来的网络解码路径（这些图没有 HEIF 来源，也不需要 WIC 通道）。
  final bool allowHeifBridge;

  /// Decode cap for the inline view. Defaults leave chapter illustrations at
  /// their native size; thumbnail callers (comment attachments) pass their
  /// box size so a 96dp image never decodes as a 2048×4096 bitmap.
  ///
  /// The fullscreen viewer builds a new instance without these caps, so
  /// tapping a thumbnail still opens the full-resolution image.
  final int? maxDecodeWidth;
  final int? maxDecodeHeight;

  const ReaderIllustration({
    super.key,
    required this.image,
    this.providerFactory,
    this.allowFullscreen = true,
    this.allowHeifBridge = true,
    this.maxDecodeWidth,
    this.maxDecodeHeight,
  });

  @override
  State<ReaderIllustration> createState() => _ReaderIllustrationState();
}

class _ReaderIllustrationState extends State<ReaderIllustration> {
  /// A CDN connection can stall without completing or throwing, which left the
  /// placeholder spinning forever (#266). After this long without a first
  /// frame, offer the failure UI and a retry instead.
  static const _loadTimeout = Duration(seconds: 20);

  late ImageProvider<Object> _provider = _createProvider();
  int _attempt = 0;
  bool _retrying = false;
  bool _stalled = false;
  bool _frameReady = false;
  Timer? _loadTimer;

  /// Set when the last failure cannot be fixed by downloading again — no HEIF
  /// decoder on this system, bytes the decoder refuses, a closing window or a
  /// decode backlog. The next retry then re-reads the cached file instead of
  /// fetching it again, so a machine missing the HEIF extension does not keep
  /// pulling the same illustration.
  String? _permanentFailure;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.allowFullscreen) {
      AudioFloatingRouteScope.configure(context, hidden: true);
    }
  }

  @override
  void initState() {
    super.initState();
    einkModeNotifier.addListener(_onEinkChanged);
    _restartLoadTimer();
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    einkModeNotifier.removeListener(_onEinkChanged);
    super.dispose();
  }

  /// Restarts the first-frame deadline. Called whenever the provider changes,
  /// so a retry gets a fresh window.
  void _restartLoadTimer() {
    _loadTimer?.cancel();
    _frameReady = false;
    _loadTimer = Timer(_loadTimeout, () {
      if (!mounted || _frameReady) return;
      setState(() => _stalled = true);
    });
  }

  void _onEinkChanged() {
    if (!mounted) return;
    setState(() {
      _stalled = false;
      _provider = _createProvider();
      ++_attempt;
    });
    _restartLoadTimer();
  }

  ImageProvider<Object> _createProvider() {
    final base =
        widget.providerFactory?.call(widget.image) ?? _networkProvider();
    // 墨水屏：包一层灰度抖动处理，彩色插图不再靠屏幕自己量化。
    if (einkModeNotifier.value) return EinkImageProvider(base);
    return base;
  }

  /// 章节插图默认走 CachedNetworkImageProvider；只有 Windows 上、上游地址
  /// 明确是 .heic/.heif 的插图改走 WIC 桥（Flutter 在 Windows 没有 HEIF
  /// 解码器）。调用方显式关闭 [ReaderIllustration.allowHeifBridge] 时始终
  /// 沿用原路径。
  /// Whether this illustration goes through the WIC bridge.
  ///
  /// The same predicate [_networkProvider] uses to pick the provider. It cannot
  /// be read back off [_provider]: in e-ink mode that field holds the
  /// [EinkImageProvider] wrapper, and a failed HEIF image would then be retried
  /// as an ordinary one.
  bool get _usesHeifBridge =>
      widget.providerFactory == null &&
      widget.allowHeifBridge &&
      shouldUseHeifBridge(widget.image.url);

  ImageProvider<Object> _networkProvider() {
    final url = widget.image.url;
    final maxWidth = widget.maxDecodeWidth ?? 2048;
    final maxHeight = widget.maxDecodeHeight ?? 4096;
    if (widget.allowHeifBridge && shouldUseHeifBridge(url)) {
      return HeifIllustrationProvider(
        url,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
    }
    return CachedNetworkImageProvider(
      url,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      // 与海报共用 PosterCache（2000 对象 / 256MiB）：默认的
      // DefaultCacheManager 只有 200 对象上限，插图更容易被挤出重下。
      cacheManager: PosterCache.instance,
    );
  }

  @override
  void didUpdateWidget(covariant ReaderIllustration oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image.url != widget.image.url ||
        oldWidget.providerFactory != widget.providerFactory ||
        oldWidget.allowHeifBridge != widget.allowHeifBridge ||
        oldWidget.maxDecodeWidth != widget.maxDecodeWidth ||
        oldWidget.maxDecodeHeight != widget.maxDecodeHeight) {
      _stalled = false;
      _permanentFailure = null;
      _provider = _createProvider();
      ++_attempt;
      _restartLoadTimer();
    }
  }

  Future<void> _retry() async {
    if (_retrying) return;
    // A failure the decoder itself cannot fix keeps its cached bytes:
    // re-downloading would only spend traffic to fail the same way. Reading the
    // cached file again still picks up a system that has since gained the
    // decoder, so the retry stays useful.
    final keepCachedBytes = _permanentFailure != null;
    final usesHeifBridge = _usesHeifBridge;
    setState(() => _retrying = true);
    try {
      // Injected providers own their own source; the original code left their
      // cache alone and so does this.
      if (!keepCachedBytes && widget.providerFactory == null) {
        if (usesHeifBridge) {
          // The HEIF path reads PosterCache directly, so drop that disk entry.
          await PosterCache.instance.removeFile(widget.image.url);
        } else {
          // Every other image keeps the original eviction call and store.
          await CachedNetworkImage.evictFromCache(widget.image.url);
        }
      }
      // The in-memory cache holds only decoded frames, so clearing it never
      // costs a download and lets a retry re-read whatever is on disk.
      await _provider.evict();
    } catch (_) {
      // An unavailable cache must not prevent a fresh network attempt.
    }
    if (!mounted) return;
    setState(() {
      _stalled = false;
      _provider = _createProvider();
      ++_attempt;
      _retrying = false;
    });
    _restartLoadTimer();
  }

  void _open() {
    final navigator = Navigator.of(context);
    final image = widget.image;
    final factory = widget.providerFactory;
    // 墨水屏：查看器也用白底黑字，黑底在墨水屏上是大块反色残影。
    final eink = einkModeNotifier.value;
    final chrome = eink ? Colors.white : Colors.black;
    final onChrome = eink ? Colors.black : Colors.white;
    navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: chrome,
          appBar: AppBar(
            backgroundColor: chrome,
            foregroundColor: onChrome,
            title: Text('插图', style: TextStyle(color: onChrome)),
            leading: IconButton(
              tooltip: '关闭插图',
              onPressed: () => navigator.pop(),
              icon: Icon(LucideIcons.x, color: onChrome),
            ),
          ),
          body: SafeArea(
            child: InteractiveViewer(
              key: const ValueKey('reader-illustration-viewer'),
              minScale: 1,
              maxScale: 5,
              child: SizedBox.expand(
                child: ReaderIllustration(
                  image: image,
                  providerFactory: factory,
                  allowFullscreen: false,
                  allowHeifBridge: widget.allowHeifBridge,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    button: widget.allowFullscreen,
    label: widget.image.alt.isEmpty ? '小说插图' : widget.image.alt,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.allowFullscreen ? _open : null,
      child: Image(
        key: ValueKey(_attempt),
        image: _provider,
        fit: BoxFit.contain,
        width: double.infinity,
        height: double.infinity,
        excludeFromSemantics: true,
        frameBuilder: (context, child, frame, synchronous) {
          if (frame != null) {
            // A late frame after the deadline still wins; clear the stalled
            // flag so a later build without a new timer does not show it.
            _frameReady = true;
            _stalled = false;
            _permanentFailure = null;
          }
          if (frame == null) {
            return _message(context, failed: _stalled, timeout: _stalled);
          }
          return child;
        },
        errorBuilder: (context, error, stack) {
          _frameReady = true;
          // Remember failures a retry cannot fix so the next tap re-reads the
          // cached file instead of downloading it again. This is bookkeeping,
          // not UI state, so it does not schedule a rebuild.
          _permanentFailure = error is ReaderImageFailure && !error.retryable
              ? error.message
              : null;
          return _message(context, failed: true);
        },
      ),
    ),
  );

  Widget _message(
    BuildContext context, {
    required bool failed,
    bool timeout = false,
  }) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(failed ? LucideIcons.image_off : LucideIcons.image),
              const SizedBox(height: 8),
              Text(
                timeout
                    ? '插图加载超时'
                    : failed
                    ? '插图加载失败'
                    : '正在加载插图',
              ),
              if (failed && _permanentFailure != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _permanentFailure!,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              if (failed)
                TextButton.icon(
                  onPressed: _retrying ? null : _retry,
                  icon: const Icon(LucideIcons.rotate_ccw, size: 16),
                  label: Text(_retrying ? '正在重试' : '重试插图'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
