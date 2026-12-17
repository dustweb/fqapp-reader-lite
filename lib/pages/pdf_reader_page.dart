import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/library_store.dart';
import '../services/local_pdf_document.dart';
import '../services/reader_history.dart';

/// Dedicated local PDF viewer preserving physical page identity and progress.
///
/// Renders rasterized native pages without fabricating text selection or
/// full-text search; unsupported text interactions are explained explicitly.
class PdfReaderPage extends StatefulWidget {
  const PdfReaderPage({
    super.key,
    required this.bookId,
    required this.title,
    required this.filePath,
    required this.initialPageCount,
    this.startPage = 0,
    this.readerStore,
    this.renderer,
  });

  final String bookId;
  final String title;
  final String filePath;
  final int initialPageCount;
  final int startPage;
  final ReaderStore? readerStore;
  final LocalPdfRenderer? renderer;

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage> {
  late final LocalPdfRenderer _renderer =
      widget.renderer ?? const MethodChannelLocalPdfRenderer();
  late final ReaderHistory _history = ReaderHistory(
    widget.readerStore ?? LibraryStore.instance,
  );
  final TransformationController _transform = TransformationController();
  final Map<int, RenderedPdfPage> _pageCache = {};

  late int _pageCount = widget.initialPageCount.clamp(1, 20000);
  late int _currentPage = widget.startPage.clamp(0, _pageCount - 1);
  bool _loading = true;
  bool _chromeVisible = true;
  String? _error;
  int _renderGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_openAndRender(_currentPage));
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  int _targetWidthFor(BuildContext context) {
    final media = MediaQuery.maybeOf(context);
    if (media == null) return 1080;
    final px = (media.size.width * media.devicePixelRatio).round();
    return px.clamp(600, 1800);
  }

  Future<void> _openAndRender(int pageIndex) async {
    final generation = ++_renderGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final realCount = await _renderer.pageCount(widget.filePath);
      if (!mounted || generation != _renderGeneration) return;
      final clampedCount = realCount.clamp(1, 20000);
      final clampedPage = pageIndex.clamp(0, clampedCount - 1);
      final width = _targetWidthFor(context);
      final rendered = await _renderer.renderPage(
        widget.filePath,
        pageIndex: clampedPage,
        targetWidth: width,
      );
      if (!mounted || generation != _renderGeneration) return;
      _putCache(clampedPage, rendered);
      setState(() {
        _pageCount = rendered.pageCount.clamp(1, 20000);
        _currentPage = clampedPage;
        _loading = false;
      });
      await _persistPage(clampedPage, _pageCount);
    } on LocalPdfException catch (error) {
      if (!mounted || generation != _renderGeneration) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    } catch (error) {
      if (!mounted || generation != _renderGeneration) return;
      setState(() {
        _loading = false;
        _error = 'PDF 渲染失败：$error';
      });
    }
  }

  Future<void> _goToPage(int target) async {
    final clamped = target.clamp(0, _pageCount - 1);
    if (clamped == _currentPage &&
        _pageCache.containsKey(clamped) &&
        !_loading) {
      return;
    }
    _transform.value = Matrix4.identity();
    final cached = _pageCache[clamped];
    if (cached != null) {
      setState(() {
        _currentPage = clamped;
        _loading = false;
        _error = null;
      });
      await _persistPage(clamped, _pageCount);
      return;
    }
    final generation = ++_renderGeneration;
    setState(() {
      _currentPage = clamped;
      _loading = true;
      _error = null;
    });
    try {
      final width = _targetWidthFor(context);
      final rendered = await _renderer.renderPage(
        widget.filePath,
        pageIndex: clamped,
        targetWidth: width,
      );
      if (!mounted || generation != _renderGeneration) return;
      _putCache(clamped, rendered);
      setState(() {
        _pageCount = rendered.pageCount.clamp(1, 20000);
        _loading = false;
      });
      await _persistPage(clamped, _pageCount);
    } on LocalPdfException catch (error) {
      if (!mounted || generation != _renderGeneration) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    } catch (error) {
      if (!mounted || generation != _renderGeneration) return;
      setState(() {
        _loading = false;
        _error = 'PDF 渲染失败：$error';
      });
    }
  }

  void _putCache(int pageIndex, RenderedPdfPage page) {
    _pageCache[pageIndex] = page;
    // Keep at most 5 rendered bitmaps in memory to stay light on low-RAM devices.
    while (_pageCache.length > 5) {
      final farthest = _pageCache.keys.reduce(
        (a, b) => (a - pageIndex).abs() >= (b - pageIndex).abs() ? a : b,
      );
      _pageCache.remove(farthest);
    }
  }

  Future<void> _persistPage(int pageIndex, int totalPages) async {
    try {
      await _history.save({
        'id': widget.bookId,
        'bookId': widget.bookId,
        'kind': 'book',
        'title': widget.title,
        'chapterId': '${widget.bookId}:page:$pageIndex',
        'episode': pageIndex,
        'chapterCount': totalPages,
        'ep': '第 ${pageIndex + 1} 页',
        'progress': totalPages <= 0 ? 0.0 : (pageIndex + 1) / totalPages,
        'time': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {
      // History persistence failure must not block reading.
    }
  }

  void _showCapabilityInfo() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('本地 PDF 阅读说明'),
        content: const Text(
          '当前以本地原版面方式渲染 PDF 并保留物理页码与进度。\n'
          '暂不支持 PDF 文本划词选区、划线与全文搜索，也不会生成假文本替代。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _showJumpDialog() async {
    final controller = TextEditingController(text: '${_currentPage + 1}');
    final picked = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('跳转到物理页码'),
        content: TextField(
          key: const ValueKey('pdf-jump-input'),
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: InputDecoration(
            labelText: '页码（1 - $_pageCount）',
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('pdf-jump-confirm'),
            onPressed: () {
              final value = int.tryParse(controller.text.trim());
              if (value != null && value >= 1 && value <= _pageCount) {
                Navigator.pop(dialogContext, value - 1);
              }
            },
            child: const Text('跳转'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (picked != null && mounted) {
      await _goToPage(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rendered = _pageCache[_currentPage];
    return Scaffold(
      backgroundColor: const Color(0xFF1F2124),
      appBar: _chromeVisible
          ? AppBar(
              title: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                IconButton(
                  key: const ValueKey('pdf-jump-button'),
                  tooltip: '跳转页码',
                  icon: const Icon(Icons.pin_outlined),
                  onPressed: _showJumpDialog,
                ),
                IconButton(
                  key: const ValueKey('pdf-capability-info'),
                  tooltip: 'PDF 阅读说明',
                  icon: const Icon(Icons.info_outline),
                  onPressed: _showCapabilityInfo,
                ),
              ],
            )
          : null,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _chromeVisible = !_chromeVisible),
        child: Center(
          child: _error != null
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.picture_as_pdf_outlined,
                        size: 48,
                        color: Colors.white70,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        key: const ValueKey('pdf-error-message'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 16),
                      OutlinedButton(
                        key: const ValueKey('pdf-retry-button'),
                        onPressed: () =>
                            unawaited(_openAndRender(_currentPage)),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                )
              : _loading && rendered == null
              ? const CircularProgressIndicator()
              : rendered == null
              ? const SizedBox.shrink()
              : InteractiveViewer(
                  transformationController: _transform,
                  minScale: 1.0,
                  maxScale: 4.0,
                  child: Image.memory(
                    rendered.bytes,
                    key: ValueKey('pdf-page-image-$_currentPage'),
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                  ),
                ),
        ),
      ),
      bottomNavigationBar: _chromeVisible
          ? SafeArea(
              top: false,
              child: Material(
                color: Theme.of(context).colorScheme.surface,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          IconButton(
                            key: const ValueKey('pdf-prev-page'),
                            tooltip: '上一页',
                            onPressed: _currentPage > 0
                                ? () => unawaited(_goToPage(_currentPage - 1))
                                : null,
                            icon: const Icon(Icons.chevron_left),
                          ),
                          Expanded(
                            child: _pageCount > 1
                                ? Slider(
                                    key: const ValueKey('pdf-page-slider'),
                                    value: _currentPage.toDouble(),
                                    min: 0,
                                    max: (_pageCount - 1).toDouble(),
                                    divisions: _pageCount - 1,
                                    onChanged: (value) =>
                                        unawaited(_goToPage(value.round())),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          IconButton(
                            key: const ValueKey('pdf-next-page'),
                            tooltip: '下一页',
                            onPressed: _currentPage + 1 < _pageCount
                                ? () => unawaited(_goToPage(_currentPage + 1))
                                : null,
                            icon: const Icon(Icons.chevron_right),
                          ),
                        ],
                      ),
                      Text(
                        '第 ${_currentPage + 1} / $_pageCount 页 · 原版面 PDF（不支持文本选区与检索）',
                        key: const ValueKey('pdf-page-indicator'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
    );
  }
}
