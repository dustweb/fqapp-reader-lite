import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/book_epub_export.dart';
import '../services/book_export_service.dart';
import '../services/book_txt_export.dart';
import '../services/export_directory_preferences.dart';
import '../services/imported_book_store.dart';
import '../services/last_read_launcher.dart';
import '../services/txt_text_pipeline.dart';
import 'detail/detail_style.dart';
import 'home/home_design.dart';

/// Optional dependency hooks for widget tests.
class BookExportFlowHooks {
  const BookExportFlowHooks({
    this.catalogLoader,
    this.txtSinkFactory,
    this.epubSinkFactory,
    this.coverLoader,
    this.directoryPicker,
    this.defaultDirectoryLoader,
    this.fileOpener,
    this.inAppOpener,
    this.supportsCustomDirectory,
  });

  final Future<BookExportCatalog> Function()? catalogLoader;
  final TxtSink Function(ExportDirectorySelection directory)? txtSinkFactory;
  final EpubSink Function(ExportDirectorySelection directory)? epubSinkFactory;
  final Future<BookExportCover?> Function(String? rawCover)? coverLoader;
  final Future<ExportDirectorySelection?> Function()? directoryPicker;
  final Future<String?> Function()? defaultDirectoryLoader;
  final Future<OpenExportedFileResult> Function(
    ExportTarget target,
    BookExportFormat format,
  )?
  fileOpener;
  final Future<void> Function(BuildContext context, BookExportResult result)?
  inAppOpener;
  final bool? supportsCustomDirectory;
}

@immutable
class _BookExportConfig {
  const _BookExportConfig({
    required this.catalog,
    required this.format,
    required this.range,
    required this.txtOptions,
    required this.directory,
  });

  final BookExportCatalog catalog;
  final BookExportFormat format;
  final BookExportRange range;
  final TxtExportOptions txtOptions;
  final ExportDirectorySelection directory;
}

NavigatorState? _activeExportNavigator;

/// Launches the unified novel export flow:
/// 1) Configuration sheet (TXT/EPUB, All/Cached/Custom range, export directory)
/// 2) Live progress dialog (auto-fetching uncached chapters with cancellation)
/// 3) Completion dialog (full path, copy/open actions, explicit failed chapters)
Future<BookExportResult?> showBookExportFlow(
  BuildContext context, {
  required MediaItem item,
  String? authorOverride,
  String? coverOverride,
  List<Chapter>? initialChapters,
  Set<String>? initialCachedChapterIds,
  BookExportFlowHooks? hooks,
}) async {
  final navigator = Navigator.maybeOf(context, rootNavigator: true);
  if (_activeExportNavigator != null && _activeExportNavigator!.mounted) {
    return null;
  }
  _activeExportNavigator = navigator;
  try {
    await ExportDirectoryPreferences.instance.load();
    if (!context.mounted) return null;

    final palette = HomePalette.of(context);
    final config = await showModalBottomSheet<_BookExportConfig>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: homeSheetColor(palette),
      clipBehavior: Clip.antiAlias,
      shape: homeSheetShape(palette, top: 24),
      builder: (sheetContext) => _BookExportConfigSheet(
        item: item,
        authorOverride: authorOverride,
        coverOverride: coverOverride,
        initialChapters: initialChapters,
        initialCachedChapterIds: initialCachedChapterIds,
        hooks: hooks,
      ),
    );
    if (config == null || !context.mounted) return null;

    final runner = BookExportRunner(
      txtSinkFactory: hooks?.txtSinkFactory,
      epubSinkFactory: hooks?.epubSinkFactory,
      coverLoader: hooks?.coverLoader,
    );
    final resultCompleter = Completer<BookExportResult>();
    unawaited(() async {
      try {
        final result = await runner.run(
          catalog: config.catalog,
          format: config.format,
          range: config.range,
          directory: config.directory,
          txtOptions: config.txtOptions,
        );
        if (!resultCompleter.isCompleted) {
          resultCompleter.complete(result);
        }
      } catch (error) {
        if (!resultCompleter.isCompleted) {
          resultCompleter.complete(
            BookExportResult(
              succeeded: false,
              cancelled: false,
              format: config.format,
              title: config.catalog.title,
              exportedCount: 0,
              totalSelected: config.catalog.chapters.length,
              failedChapters: const [],
              message: '导出失败：${formatExportFailureReason(error)}',
            ),
          );
        }
      }
    }());

    final result = await showDialog<BookExportResult>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _BookExportProgressDialog(
        title: config.catalog.title,
        format: config.format,
        runner: runner,
        resultFuture: resultCompleter.future,
      ),
    );
    runner.dispose();

    if (result == null || !context.mounted) return result;
    if (result.cancelled) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(result.message)));
      return result;
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _BookExportResultDialog(
        result: result,
        hostContext: context,
        hooks: hooks,
      ),
    );
    return result;
  } finally {
    if (identical(_activeExportNavigator, navigator)) {
      _activeExportNavigator = null;
    }
  }
}

class _BookExportConfigSheet extends StatefulWidget {
  const _BookExportConfigSheet({
    required this.item,
    this.authorOverride,
    this.coverOverride,
    this.initialChapters,
    this.initialCachedChapterIds,
    this.hooks,
  });

  final MediaItem item;
  final String? authorOverride;
  final String? coverOverride;
  final List<Chapter>? initialChapters;
  final Set<String>? initialCachedChapterIds;
  final BookExportFlowHooks? hooks;

  @override
  State<_BookExportConfigSheet> createState() => _BookExportConfigSheetState();
}

class _BookExportConfigSheetState extends State<_BookExportConfigSheet> {
  BookExportCatalog? _catalog;
  String? _loadError;
  bool _loadingCatalog = true;

  BookExportFormat _format = BookExportFormat.txt;
  BookExportRangeMode _rangeMode = BookExportRangeMode.all;
  TxtEncoding _encoding = TxtEncoding.utf8;
  TxtExportBody _body = TxtExportBody.original;
  bool _showTxtAdvanced = false;

  final _startController = TextEditingController(text: '1');
  final _endController = TextEditingController(text: '1');

  late ExportDirectorySelection _directory;
  String? _defaultDirPath;
  bool _pickingDirectory = false;
  String? _directoryHint;

  bool get _supportsCustomDirectory =>
      widget.hooks?.supportsCustomDirectory ??
      (!kIsWeb && defaultTargetPlatform != TargetPlatform.iOS);

  @override
  void initState() {
    super.initState();
    _directory = ExportDirectoryPreferences.instance.value;
    unawaited(_loadDefaultDirectory());
    unawaited(_loadCatalog());
  }

  @override
  void dispose() {
    _startController.dispose();
    _endController.dispose();
    super.dispose();
  }

  Future<void> _loadDefaultDirectory() async {
    final loader =
        widget.hooks?.defaultDirectoryLoader ??
        ExportDirectoryPreferences.defaultDirectoryDisplay;
    final path = await loader();
    if (!mounted) return;
    setState(() => _defaultDirPath = path);
  }

  Future<void> _loadCatalog() async {
    setState(() {
      _loadingCatalog = true;
      _loadError = null;
    });
    try {
      final catalog = widget.hooks?.catalogLoader != null
          ? await widget.hooks!.catalogLoader!()
          : await BookExportSourceResolver.loadCatalog(
              item: widget.item,
              authorOverride: widget.authorOverride,
              coverOverride: widget.coverOverride,
              initialChapters: widget.initialChapters,
              initialCachedChapterIds: widget.initialCachedChapterIds,
            );
      if (!mounted) return;
      final total = catalog.chapters.length;
      _startController.text = '1';
      _endController.text = total > 0 ? '$total' : '1';
      setState(() {
        _catalog = catalog;
        _loadingCatalog = false;
        if (catalog.offlineFallback && catalog.cachedCount > 0) {
          _rangeMode = BookExportRangeMode.cached;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingCatalog = false;
        _loadError = formatExportFailureReason(error);
      });
    }
  }

  BookExportRange _currentRange() {
    return switch (_rangeMode) {
      BookExportRangeMode.all => const BookExportRange.all(),
      BookExportRangeMode.cached => const BookExportRange.cached(),
      BookExportRangeMode.custom => BookExportRange.custom(
        start: int.tryParse(_startController.text.trim()) ?? 0,
        end: int.tryParse(_endController.text.trim()) ?? 0,
      ),
    };
  }

  Future<void> _pickDirectory() async {
    if (_pickingDirectory) return;
    setState(() {
      _pickingDirectory = true;
      _directoryHint = null;
    });
    try {
      final picked = widget.hooks?.directoryPicker != null
          ? await widget.hooks!.directoryPicker!()
          : await ExportDirectoryPreferences.instance
                .pickAndSaveCustomDirectory();
      if (!mounted) return;
      if (picked != null) {
        if (widget.hooks?.directoryPicker != null && picked.isCustom) {
          await ExportDirectoryPreferences.instance.setCustomDirectory(
            uri: picked.uri!,
            displayPath: picked.displayPath ?? picked.uri!,
          );
        }
        setState(() {
          _directory = ExportDirectoryPreferences.instance.value.isCustom
              ? ExportDirectoryPreferences.instance.value
              : picked;
          _directoryHint = '已记住此导出位置';
        });
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _directoryHint = error.message ?? '无法选择导出目录';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _directoryHint = '无法打开文件夹选择器';
      });
    } finally {
      if (mounted) {
        setState(() => _pickingDirectory = false);
      }
    }
  }

  Future<void> _resetDirectory() async {
    await ExportDirectoryPreferences.instance.resetToDefault();
    if (!mounted) return;
    setState(() {
      _directory = ExportDirectorySelection.defaultDirectory;
      _directoryHint = '已恢复默认系统下载目录';
    });
  }

  void _submit() {
    final catalog = _catalog;
    if (catalog == null) return;
    final range = _currentRange();
    final error = range.validate(
      catalog.chapters.length,
      cachedCount: catalog.cachedCount,
    );
    if (error != null) return;
    Navigator.pop(
      context,
      _BookExportConfig(
        catalog: catalog,
        format: _format,
        range: range,
        txtOptions: TxtExportOptions(encoding: _encoding, body: _body),
        directory: _directory,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accentFill = detailAccentFill(palette);
    final onAccent = detailOnAccent(palette);
    final catalog = _catalog;
    final total = catalog?.chapters.length ?? 0;
    final cachedCount = catalog?.cachedCount ?? 0;
    final range = _currentRange();
    final rangeError = catalog == null
        ? null
        : range.validate(total, cachedCount: cachedCount);
    final selectedSlice = catalog != null && rangeError == null
        ? range.selectChapters(
            catalog.chapters,
            catalog.cachedChapterIds,
            allCached: catalog.isLocal,
          )
        : null;
    final selectedCount = selectedSlice?.chapters.length ?? 0;
    final uncachedInSelection = (catalog == null || catalog.isLocal)
        ? 0
        : selectedSlice == null
        ? 0
        : selectedSlice.chapters
              .where((c) => !catalog.cachedChapterIds.contains(c.itemId))
              .length;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '导出《${catalog?.title ?? widget.item.title}》',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: palette.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _loadingCatalog
                      ? '正在加载目录与缓存信息…'
                      : _loadError != null
                      ? '目录加载失败'
                      : catalog!.isLocal
                      ? '本地书籍 · 共 $total 章'
                      : '共 $total 章 · 已缓存 $cachedCount 章${catalog.offlineFallback ? '（离线目录）' : ''}',
                  style: TextStyle(fontSize: 12.5, color: palette.muted),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.pop(context),
            icon: Icon(LucideIcons.x, size: 20, color: palette.muted),
          ),
        ],
      ),
    );

    final dragHandle = Center(
      child: Container(
        width: 36,
        height: 4,
        margin: const EdgeInsets.only(top: 10, bottom: 8),
        decoration: BoxDecoration(
          color: palette.line,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );

    final bodyContent = _loadingCatalog
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 36),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: accentFill,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '正在读取书籍目录与缓存状态…',
                    style: TextStyle(fontSize: 13, color: palette.muted),
                  ),
                ],
              ),
            ),
          )
        : _loadError != null
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.triangle_alert,
                  size: 28,
                  color: palette.muted,
                ),
                const SizedBox(height: 10),
                Text(
                  _loadError!,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, color: palette.ink),
                ),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  onPressed: _loadCatalog,
                  icon: const Icon(LucideIcons.rotate_ccw, size: 16),
                  label: const Text('重试加载目录'),
                ),
              ],
            ),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sectionTitle('导出格式', palette),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _FormatChoiceCard(
                      key: const Key('export_format_txt'),
                      title: 'TXT',
                      subtitle: '章节标题正文齐全',
                      icon: LucideIcons.file_text,
                      selected: _format == BookExportFormat.txt,
                      palette: palette,
                      accentFill: accentFill,
                      onTap: () =>
                          setState(() => _format = BookExportFormat.txt),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _FormatChoiceCard(
                      key: const Key('export_format_epub'),
                      title: 'EPUB',
                      subtitle: '含目录、封面与章节',
                      icon: LucideIcons.book_open,
                      selected: _format == BookExportFormat.epub,
                      palette: palette,
                      accentFill: accentFill,
                      onTap: () =>
                          setState(() => _format = BookExportFormat.epub),
                    ),
                  ),
                ],
              ),
              if (_format == BookExportFormat.txt) ...[
                const SizedBox(height: 8),
                _buildTxtAdvancedOptions(palette, accentFill),
              ],
              const SizedBox(height: 18),
              _sectionTitle('章节范围', palette),
              const SizedBox(height: 8),
              _RangeChoiceTile(
                key: const Key('export_range_all'),
                title: '全本',
                subtitle: catalog!.isLocal
                    ? '导出全部 $total 章'
                    : cachedCount == total
                    ? '全部 $total 章均已缓存'
                    : '共 $total 章，未缓存的 ${total - cachedCount} 章将自动拉取',
                selected: _rangeMode == BookExportRangeMode.all,
                enabled: total > 0,
                palette: palette,
                accentFill: accentFill,
                onTap: () =>
                    setState(() => _rangeMode = BookExportRangeMode.all),
              ),
              const SizedBox(height: 8),
              _RangeChoiceTile(
                key: const Key('export_range_cached'),
                title: '已缓存',
                subtitle: cachedCount > 0
                    ? '仅导出已缓存的 $cachedCount 章（无需联网）'
                    : '暂无已缓存章节',
                selected: _rangeMode == BookExportRangeMode.cached,
                enabled: cachedCount > 0,
                palette: palette,
                accentFill: accentFill,
                onTap: () =>
                    setState(() => _rangeMode = BookExportRangeMode.cached),
              ),
              const SizedBox(height: 8),
              _RangeChoiceTile(
                key: const Key('export_range_custom'),
                title: '自定义起止章',
                subtitle: '输入起止章节序号（1 ~ $total）',
                selected: _rangeMode == BookExportRangeMode.custom,
                enabled: total > 0,
                palette: palette,
                accentFill: accentFill,
                onTap: () =>
                    setState(() => _rangeMode = BookExportRangeMode.custom),
              ),
              if (_rangeMode == BookExportRangeMode.custom) ...[
                const SizedBox(height: 10),
                _buildCustomRangeInputs(palette, catalog, rangeError),
              ],
              const SizedBox(height: 18),
              _sectionTitle('导出位置', palette),
              const SizedBox(height: 8),
              _buildDirectoryCard(palette, accentFill),
              if (selectedCount > 0 && rangeError == null) ...[
                const SizedBox(height: 12),
                Text(
                  uncachedInSelection > 0
                      ? '即将导出 $selectedCount 章（${_format.label}），其中 $uncachedInSelection 章未缓存，导出时将自动拉取并显示进度。'
                      : '即将导出 $selectedCount 章（${_format.label}），均已本地就绪。',
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ],
            ],
          );

    final footer = Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => Navigator.pop(context),
              style: OutlinedButton.styleFrom(
                foregroundColor: palette.ink,
                side: BorderSide(color: palette.line),
                minimumSize: const Size.fromHeight(44),
              ),
              child: const Text('取消'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: FilledButton(
              key: const Key('export_start_button'),
              onPressed:
                  (_loadingCatalog ||
                      catalog == null ||
                      rangeError != null ||
                      selectedCount <= 0)
                  ? null
                  : _submit,
              style: FilledButton.styleFrom(
                backgroundColor: accentFill,
                foregroundColor: onAccent,
                minimumSize: const Size.fromHeight(44),
              ),
              child: Text(
                selectedCount > 0 && rangeError == null
                    ? '开始导出（$selectedCount 章）'
                    : '开始导出',
              ),
            ),
          ),
        ],
      ),
    );

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final viewportMax = MediaQuery.sizeOf(context).height * 0.88;
            final availableHeight = constraints.maxHeight.isFinite
                ? constraints.maxHeight.clamp(0.0, viewportMax)
                : viewportMax;
            // On tight viewports (e.g. landscape + soft keyboard), scroll the
            // entire sheet so fixed header/footer chrome cannot overflow.
            if (availableHeight < 280) {
              return ConstrainedBox(
                constraints: BoxConstraints(maxHeight: availableHeight),
                child: SingleChildScrollView(
                  key: const Key('book_export_config_sheet'),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      dragHandle,
                      header,
                      Divider(height: 1, color: palette.line),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                        child: bodyContent,
                      ),
                      Divider(height: 1, color: palette.line),
                      footer,
                    ],
                  ),
                ),
              );
            }
            return ConstrainedBox(
              constraints: BoxConstraints(maxHeight: availableHeight),
              child: Column(
                key: const Key('book_export_config_sheet'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  dragHandle,
                  header,
                  Divider(height: 1, color: palette.line),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                      child: bodyContent,
                    ),
                  ),
                  Divider(height: 1, color: palette.line),
                  footer,
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _sectionTitle(String text, HomePalette palette) => Text(
    text,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: palette.muted,
    ),
  );

  Widget _buildTxtAdvancedOptions(HomePalette palette, Color accentFill) {
    final encodingLabel = switch (_encoding) {
      TxtEncoding.utf8 => 'UTF-8',
      TxtEncoding.utf8Bom => 'UTF-8 BOM',
      TxtEncoding.utf16Le => 'UTF-16 LE',
      TxtEncoding.utf16Be => 'UTF-16 BE',
      TxtEncoding.gbk => 'GBK',
    };
    final bodyLabel = _body == TxtExportBody.original ? '原文' : '阅读正文';
    return Container(
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.line, width: palette.eink ? 1 : 0.6),
      ),
      child: Column(
        children: [
          InkWell(
            key: const Key('export_txt_advanced_toggle'),
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _showTxtAdvanced = !_showTxtAdvanced),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'TXT 编码与正文：$encodingLabel · $bodyLabel',
                      style: TextStyle(fontSize: 12.5, color: palette.ink),
                    ),
                  ),
                  Icon(
                    _showTxtAdvanced
                        ? LucideIcons.chevron_up
                        : LucideIcons.chevron_down,
                    size: 16,
                    color: palette.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_showTxtAdvanced) ...[
            Divider(height: 1, color: palette.line),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '编码格式',
                    style: TextStyle(fontSize: 12, color: palette.muted),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final option in const [
                        (TxtEncoding.utf8, 'UTF-8'),
                        (TxtEncoding.utf8Bom, 'UTF-8 BOM'),
                        (TxtEncoding.gbk, 'GBK'),
                        (TxtEncoding.utf16Le, 'UTF-16 LE'),
                        (TxtEncoding.utf16Be, 'UTF-16 BE'),
                      ])
                        ChoiceChip(
                          label: Text(option.$2),
                          selected: _encoding == option.$1,
                          onSelected: (_) =>
                              setState(() => _encoding = option.$1),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '正文内容',
                    style: TextStyle(fontSize: 12, color: palette.muted),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text('原文'),
                        selected: _body == TxtExportBody.original,
                        onSelected: (_) =>
                            setState(() => _body = TxtExportBody.original),
                      ),
                      ChoiceChip(
                        label: const Text('阅读正文（应用净化规则）'),
                        selected: _body == TxtExportBody.reading,
                        onSelected: (_) =>
                            setState(() => _body = TxtExportBody.reading),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCustomRangeInputs(
    HomePalette palette,
    BookExportCatalog catalog,
    String? rangeError,
  ) {
    final total = catalog.chapters.length;
    final start = int.tryParse(_startController.text.trim());
    final end = int.tryParse(_endController.text.trim());
    final startTitle = (start != null && start >= 1 && start <= total)
        ? catalog.chapters[start - 1].title
        : null;
    final endTitle = (end != null && end >= 1 && end <= total)
        ? catalog.chapters[end - 1].title
        : null;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.line, width: palette.eink ? 1 : 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('export_range_start'),
                  controller: _startController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: '起始章',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text('至', style: TextStyle(color: palette.muted)),
              ),
              Expanded(
                child: TextField(
                  key: const Key('export_range_end'),
                  controller: _endController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: '结束章',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (rangeError != null)
            Text(
              rangeError,
              key: const Key('export_range_error'),
              style: TextStyle(
                fontSize: 12,
                color: palette.eink ? palette.ink : Colors.redAccent,
                fontWeight: FontWeight.w600,
              ),
            )
          else if (startTitle != null && endTitle != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '起：第 $start 章 $startTitle',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
                Text(
                  '止：第 $end 章 $endTitle',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildDirectoryCard(HomePalette palette, Color accentFill) {
    final pathDisplay = _directory.isCustom
        ? (_directory.displayPath ?? _directory.uri!)
        : (_defaultDirPath ?? '系统 Download 文件夹');

    return Container(
      key: const Key('export_directory_card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.line, width: palette.eink ? 1 : 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.folder_open, size: 18, color: accentFill),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _directory.isCustom ? '自定义导出文件夹（已记住）' : '默认：系统下载目录',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: palette.ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            pathDisplay,
            key: const Key('export_directory_path'),
            style: TextStyle(fontSize: 12.5, color: palette.muted),
          ),
          if (_directoryHint != null) ...[
            const SizedBox(height: 4),
            Text(
              _directoryHint!,
              style: TextStyle(fontSize: 12, color: accentFill),
            ),
          ],
          if (_supportsCustomDirectory) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('export_pick_directory'),
                  onPressed: _pickingDirectory ? null : _pickDirectory,
                  icon: const Icon(LucideIcons.folder, size: 15),
                  label: Text(_pickingDirectory ? '正在打开…' : '更改导出目录'),
                ),
                if (_directory.isCustom)
                  TextButton.icon(
                    key: const Key('export_reset_directory'),
                    onPressed: _pickingDirectory ? null : _resetDirectory,
                    icon: const Icon(LucideIcons.rotate_ccw, size: 15),
                    label: const Text('恢复默认 Download'),
                  ),
              ],
            ),
          ] else ...[
            const SizedBox(height: 6),
            Text(
              '当前平台将在生成文件后通过系统分享面板保存。',
              style: TextStyle(fontSize: 12, color: palette.muted),
            ),
          ],
        ],
      ),
    );
  }
}

class _FormatChoiceCard extends StatelessWidget {
  const _FormatChoiceCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.palette,
    required this.accentFill,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final HomePalette palette;
  final Color accentFill;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected ? accentFill.withValues(alpha: 0.1) : palette.soft,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? accentFill : palette.line,
            width: selected ? 1.5 : (palette.eink ? 1 : 0.6),
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 20, color: selected ? accentFill : palette.muted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: palette.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RangeChoiceTile extends StatelessWidget {
  const _RangeChoiceTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    required this.palette,
    required this.accentFill,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final bool enabled;
  final HomePalette palette;
  final Color accentFill;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? accentFill.withValues(alpha: 0.1) : palette.soft,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? accentFill : palette.line,
              width: selected ? 1.5 : (palette.eink ? 1 : 0.6),
            ),
          ),
          child: Row(
            children: [
              Icon(
                selected ? LucideIcons.circle_check : LucideIcons.circle,
                size: 18,
                color: selected ? accentFill : palette.muted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 12, color: palette.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BookExportProgressDialog extends StatefulWidget {
  const _BookExportProgressDialog({
    required this.title,
    required this.format,
    required this.runner,
    required this.resultFuture,
  });

  final String title;
  final BookExportFormat format;
  final BookExportRunner runner;
  final Future<BookExportResult> resultFuture;

  @override
  State<_BookExportProgressDialog> createState() =>
      _BookExportProgressDialogState();
}

class _BookExportProgressDialogState extends State<_BookExportProgressDialog> {
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      widget.resultFuture.then((result) {
        if (!mounted || _closed) return;
        _closed = true;
        Navigator.pop(context, result);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accentFill = detailAccentFill(palette);
    return ValueListenableBuilder<BookExportProgress>(
      valueListenable: widget.runner,
      builder: (context, state, _) {
        final statusText = state.writing
            ? '正在写入 ${widget.format.label} 文件…'
            : state.building
            ? '正在打包 EPUB（目录、封面与章节）…'
            : state.preparingCover
            ? '正在准备书籍封面…'
            : state.total > 0
            ? '正在处理章节 ${state.completed} / ${state.total}（未缓存章节自动拉取）'
            : '正在准备导出…';
        final progressValue =
            (state.building || state.writing || state.total <= 0)
            ? null
            : state.fraction.clamp(0.0, 1.0);

        return PopScope(
          canPop: false,
          child: AlertDialog(
            key: const Key('book_export_progress_dialog'),
            title: Text(
              '正在导出《${widget.title}》',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LinearProgressIndicator(
                  value: progressValue,
                  color: accentFill,
                ),
                const SizedBox(height: 12),
                Text(
                  statusText,
                  style: TextStyle(fontSize: 13.5, color: palette.ink),
                ),
                if (state.failed > 0) ...[
                  const SizedBox(height: 6),
                  Text(
                    '当前已有 ${state.failed} 章拉取失败，完成后将列出详情',
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.eink
                          ? palette.ink
                          : (palette.dark
                                ? const Color(0xFFFFB74D)
                                : const Color(0xFFB45309)),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                key: const Key('export_cancel_button'),
                onPressed: state.canCancel ? widget.runner.cancel : null,
                child: const Text('取消导出'),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _BookExportResultDialog extends StatefulWidget {
  const _BookExportResultDialog({
    required this.result,
    required this.hostContext,
    this.hooks,
  });

  final BookExportResult result;
  final BuildContext hostContext;
  final BookExportFlowHooks? hooks;

  @override
  State<_BookExportResultDialog> createState() =>
      _BookExportResultDialogState();
}

class _BookExportResultDialogState extends State<_BookExportResultDialog> {
  bool _openingExternal = false;
  bool _openingInApp = false;
  String? _actionFeedback;

  Future<void> _copyPath() async {
    final path = widget.result.target?.path;
    if (path == null || path.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: path));
    if (!mounted) return;
    setState(() => _actionFeedback = '已复制完整路径到剪贴板');
  }

  Future<void> _openExternal() async {
    final target = widget.result.target;
    if (target == null || _openingExternal) return;
    setState(() {
      _openingExternal = true;
      _actionFeedback = null;
    });
    try {
      final res = widget.hooks?.fileOpener != null
          ? await widget.hooks!.fileOpener!(target, widget.result.format)
          : await PlatformExportFiles.openExportedFile(
              target,
              format: widget.result.format,
            );
      if (!mounted) return;
      switch (res.status) {
        case OpenExportedFileStatus.opened:
          setState(() => _actionFeedback = '已调用系统应用打开文件');
        case OpenExportedFileStatus.noApp:
          setState(
            () => _actionFeedback =
                '${res.message ?? '系统未安装可打开此文件的应用'}，可点击「本应用阅读」直接查看',
          );
        case OpenExportedFileStatus.failed:
          setState(() => _actionFeedback = res.message ?? '打开文件失败');
      }
    } finally {
      if (mounted) setState(() => _openingExternal = false);
    }
  }

  Future<void> _openInApp() async {
    if (_openingInApp) return;
    if (widget.hooks?.inAppOpener != null) {
      Navigator.pop(context);
      await widget.hooks!.inAppOpener!(widget.hostContext, widget.result);
      return;
    }
    final bytes = widget.result.exportedBytes;
    final fileName =
        widget.result.fileName ??
        '${widget.result.title}.${widget.result.format.extension}';
    if (bytes == null || bytes.isEmpty) {
      setState(() => _actionFeedback = '文件较大，请通过系统文件管理器打开查看');
      return;
    }
    setState(() {
      _openingInApp = true;
      _actionFeedback = null;
    });
    ImportedBook? imported;
    try {
      imported = await ImportedBookStore.instance.importBytes(
        fileName: fileName,
        bytes: bytes,
        txtEncoding: widget.result.format == BookExportFormat.txt
            ? widget.result.txtEncoding
            : null,
      );
      if (!mounted || !widget.hostContext.mounted) {
        await ImportedBookStore.instance
            .deleteBook(imported.id)
            .catchError((_) => false);
        return;
      }
      final previewBook = imported;
      imported = null;
      Navigator.pop(context);
      try {
        await openLocalBook(widget.hostContext, previewBook.toMediaItem());
      } finally {
        await ImportedBookStore.instance
            .deleteBook(previewBook.id)
            .catchError((_) => false);
      }
    } catch (error) {
      if (imported != null) {
        await ImportedBookStore.instance
            .deleteBook(imported.id)
            .catchError((_) => false);
      }
      if (!mounted) return;
      setState(
        () => _actionFeedback = '本应用打开失败：${formatExportFailureReason(error)}',
      );
    } finally {
      if (mounted) setState(() => _openingInApp = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accentFill = detailAccentFill(palette);
    final result = widget.result;
    final failed = result.failedChapters;
    final target = result.target;
    final hasInAppBytes =
        result.succeeded &&
        ((result.exportedBytes != null && result.exportedBytes!.isNotEmpty) ||
            widget.hooks?.inAppOpener != null);

    return PopScope(
      canPop: !_openingInApp,
      child: AlertDialog(
        key: const Key('book_export_result_dialog'),
        title: Row(
          children: [
            Icon(
              result.succeeded
                  ? (failed.isEmpty
                        ? LucideIcons.circle_check
                        : LucideIcons.triangle_alert)
                  : LucideIcons.triangle_alert,
              size: 22,
              color: result.succeeded ? accentFill : palette.ink,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                result.succeeded
                    ? (failed.isEmpty ? '导出完成' : '导出完成（部分章节失败）')
                    : '导出失败',
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (result.succeeded) ...[
                  Text(
                    '已导出《${result.title}》共 ${result.exportedCount} / ${result.totalSelected} 章（${result.format.label}）',
                    style: TextStyle(fontSize: 13.5, color: palette.ink),
                  ),
                  if (target != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      target.isPublic ? '文件完整路径' : '文件完整路径（应用私有目录）',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: palette.muted,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: palette.soft,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: palette.line,
                          width: palette.eink ? 1 : 0.6,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: SelectableText(
                              target.path,
                              key: const Key('export_result_path'),
                              style: TextStyle(
                                fontSize: 12.5,
                                color: palette.ink,
                              ),
                            ),
                          ),
                          IconButton(
                            key: const Key('export_copy_path'),
                            tooltip: '复制完整路径',
                            visualDensity: VisualDensity.compact,
                            onPressed: _copyPath,
                            icon: Icon(
                              LucideIcons.copy,
                              size: 16,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ] else ...[
                  Text(
                    result.message,
                    style: TextStyle(fontSize: 13.5, color: palette.ink),
                  ),
                ],
                if (failed.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    key: const Key('export_failed_chapters'),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: palette.soft,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: palette.line,
                        width: palette.eink ? 1 : 0.6,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          result.format == BookExportFormat.txt
                              ? '以下 ${failed.length} 章拉取失败（TXT 中已保留标题）：'
                              : '以下 ${failed.length} 章拉取失败（EPUB 中已跳过）：',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: palette.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 160),
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final item in failed)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      '• 第 ${item.chapterNumber} 章 ${item.title}${item.reason.trim().isEmpty ? '' : '（${item.reason.trim()}）'}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: palette.muted,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_actionFeedback != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _actionFeedback!,
                    key: const Key('export_result_feedback'),
                    style: TextStyle(fontSize: 12, color: accentFill),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (result.succeeded && target != null)
            TextButton.icon(
              key: const Key('export_open_file'),
              onPressed: _openingExternal ? null : _openExternal,
              icon: const Icon(LucideIcons.external_link, size: 15),
              label: Text(_openingExternal ? '打开中…' : '系统打开'),
            ),
          if (hasInAppBytes)
            TextButton.icon(
              key: const Key('export_open_in_app'),
              onPressed: _openingInApp ? null : _openInApp,
              icon: const Icon(LucideIcons.book_open, size: 15),
              label: Text(_openingInApp ? '打开中…' : '本应用阅读'),
            ),
          FilledButton(
            key: const Key('export_result_close'),
            onPressed: _openingInApp ? null : () => Navigator.pop(context),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }
}
