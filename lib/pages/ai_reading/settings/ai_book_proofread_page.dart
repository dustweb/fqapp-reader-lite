import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../../models/media_item.dart';
import '../../../services/ai_reading/ai_book_proofread.dart';
import '../../../services/ai_reading/ai_controller.dart';
import '../../../services/api_client.dart';
import '../../../services/chapter_cache_store.dart';
import '../../../services/library_store.dart';
import '../../../services/reader_chapter_order.dart';
import '../../../services/reader_history.dart';

/// 全本校对：从第一章（或当前章节）逐章跑 AI 校对，报告通过 / 失败 / 跳过。
///
/// 记录与进度属于 [AiBookProofread] 本身（按 bookId 共享），离开页面再回来
/// 仍然能看到原来那批结果，也能接着看正在跑的任务。
class AiBookProofreadPage extends StatefulWidget {
  const AiBookProofreadPage({
    super.key,
    required this.bookId,
    required this.title,
    this.chapters = const [],
    this.cache,
  });

  final String bookId;
  final String title;

  /// 源顺序目录；为空时页面自己取（阅读器侧的 AI 面板不持有目录）。
  final List<Chapter> chapters;
  final ChapterCache? cache;

  @override
  State<AiBookProofreadPage> createState() => _AiBookProofreadPageState();
}

class _AiBookProofreadPageState extends State<AiBookProofreadPage> {
  late List<Chapter> _sourceChapters = widget.chapters;
  List<Chapter> _chapters = const [];
  VoidCallback? _unsubscribeOrder;
  AiBookProofread? _runner;
  int _currentIndex = -1;
  bool _aiReady = false;
  bool _checked = false;
  bool _loading = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loading = true;
    _unsubscribeOrder = ReaderChapterOrder.instance.subscribe(
      widget.bookId,
      _onOrderChanged,
    );
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    if (_sourceChapters.isEmpty) {
      try {
        final volumes = await ApiClient.instance.directoryChapters(
          widget.bookId,
        );
        if (!mounted) return;
        _sourceChapters = volumes.expand((volume) => volume).toList();
      } catch (_) {
        if (mounted) setState(() => _loadError = '目录读取失败，请联网后重试');
      }
    }
    try {
      await ReaderChapterOrder.instance.load();
      if (!mounted) return;
      _chapters = ReaderChapterOrder.instance.chapters(
        widget.bookId,
        _sourceChapters,
      );
      await _attachRunner();
    } catch (_) {
      if (mounted) setState(() => _loadError = '目录顺序读取失败，请重试');
    }
    try {
      await AiReadingController.instance.init();
    } catch (_) {
      // 初始化失败按未就绪处理。
    }
    if (_chapters.isNotEmpty) _currentIndex = await _loadCurrentIndex();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _aiReady = AiReadingController.instance.isReady;
      _checked = true;
    });
  }

  Future<void> _onOrderChanged() async {
    if (!mounted) return;
    final chapters = ReaderChapterOrder.instance.chapters(
      widget.bookId,
      _sourceChapters,
    );
    final currentIndex = await _loadCurrentIndex(chapters);
    if (!mounted) return;
    setState(() {
      _chapters = chapters;
      _currentIndex = currentIndex;
    });
  }

  /// 这本书上次读到的章节；找不到返回 -1。
  Future<int> _loadCurrentIndex([List<Chapter>? chapters]) async {
    try {
      final saved = await ReaderHistory(
        LibraryStore.instance,
      ).load(widget.bookId);
      final id = saved?['chapterId']?.toString() ?? '';
      if (id.isEmpty) return -1;
      return (chapters ?? _chapters).indexWhere(
        (chapter) => chapter.itemId == id,
      );
    } catch (_) {
      return -1;
    }
  }

  /// 拿到共享的校对器并开始监听；页面退出只摘监听，不销毁它。
  Future<void> _attachRunner() async {
    final runner = AiBookProofread.shared(
      bookId: widget.bookId,
      chapters: _sourceChapters,
      loader: (chapter) => ApiClient.instance.contentText(chapter.itemId),
      cache: widget.cache,
    );
    await runner.prepare();
    if (!mounted) return;
    if (identical(runner, _runner)) return;
    _runner?.removeListener(_onChanged);
    _runner = runner..addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _unsubscribeOrder?.call();
    _runner?.removeListener(_onChanged);
    super.dispose();
  }

  Future<void> _start({required bool fromCurrent}) async {
    final runner = _runner;
    if (runner == null || !_aiReady || _chapters.isEmpty || runner.running) {
      return;
    }
    final startIndex = fromCurrent && _currentIndex > 0 ? _currentIndex : 0;
    final startChapterId = fromCurrent && _currentIndex >= 0
        ? _chapters[_currentIndex].itemId
        : null;
    final reversed = ReaderChapterOrder.instance.isReversed(widget.bookId);
    final count = _chapters.length - startIndex;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(fromCurrent && startIndex > 0 ? '从当前章节校对' : '全本校对'),
        content: Text(
          fromCurrent && startIndex > 0
              ? '将从第 ${startIndex + 1} 章开始校对 $count 章，按当前模型计费，'
                    '可随时停止；已校对过的章节会直接复用缓存。'
              : '将从第一章开始逐章校对 ${_chapters.length} 章，按当前模型计费，'
                    '可随时停止；已校对过的章节会直接复用缓存。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('开始'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (reversed != ReaderChapterOrder.instance.isReversed(widget.bookId)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('目录顺序已变化，请重新确认校对范围')));
      return;
    }
    unawaited(
      runner
          .start(
            confirmedOverBudget: true,
            startIndex: startIndex,
            startChapterId: startChapterId,
          )
          .catchError((Object error) {
            if (!mounted) return;
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text('校对未开始：$error')));
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final runner = _runner;
    final busy = runner?.running ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('全本校对')),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title,
                    style: theme.textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Text(_hint(), style: theme.textTheme.bodySmall),
                  const SizedBox(height: 10),
                  if (runner != null) ...[
                    Text(_summary(runner)),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: runner.fraction),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('ai_proofread_start'),
                    onPressed:
                        !_aiReady || _loading || _chapters.isEmpty || busy
                        ? null
                        : () => _start(fromCurrent: false),
                    icon: const Icon(LucideIcons.book_open_check, size: 18),
                    label: Text((runner?.done ?? 0) == 0 ? '开始全本校对' : '重新校对'),
                  ),
                  if (_currentIndex > 0)
                    OutlinedButton.icon(
                      key: const ValueKey('ai_proofread_from_current'),
                      onPressed:
                          !_aiReady || _loading || _chapters.isEmpty || busy
                          ? null
                          : () => _start(fromCurrent: true),
                      icon: const Icon(LucideIcons.play, size: 18),
                      label: Text('从第 ${_currentIndex + 1} 章开始'),
                    ),
                  if (busy)
                    TextButton.icon(
                      key: const ValueKey('ai_proofread_stop'),
                      onPressed: runner!.stopping ? null : runner.stop,
                      icon: const Icon(LucideIcons.circle_stop, size: 18),
                      label: Text(runner.stopping ? '停止中…' : '停止'),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Expanded(child: _list(theme, runner)),
          ],
        ),
      ),
    );
  }

  String _hint() {
    if (_loading) return '正在读取目录…';
    if (_loadError != null) return _loadError!;
    if (_checked && !_aiReady) return '未启用 AI 阅读：请先在「设置 → AI 阅读」配置模型。';
    return '逐章校对整本正文（与阅读器里的校对同一套），只记录结果，不覆盖正文。';
  }

  String _summary(AiBookProofread runner) {
    if (_chapters.isEmpty) return '目录为空，无法校对';
    final base =
        '共 ${runner.total} 章 · 已校对 ${runner.done} · '
        '通过 ${runner.passed} · 失败 ${runner.failed} · 跳过 ${runner.skipped}';
    if (runner.stopping) return '$base（停止中…）';
    if (runner.halted) return '$base（已停止）';
    return base;
  }

  Widget _list(ThemeData theme, AiBookProofread? runner) {
    final entries = runner?.entries ?? const <AiProofreadEntry>[];
    if (entries.isEmpty) {
      return Center(
        child: Text(
          _aiReady ? '点「开始全本校对」逐章检查整本书' : 'AI 阅读未就绪',
          style: theme.textTheme.bodyMedium,
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: entries.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final entry = entries[index];
        final (icon, color) = switch (entry.outcome) {
          AiProofreadOutcome.passed => (
            LucideIcons.circle_check,
            theme.colorScheme.primary,
          ),
          AiProofreadOutcome.failed => (
            LucideIcons.circle_alert,
            theme.colorScheme.error,
          ),
          AiProofreadOutcome.skipped => (
            LucideIcons.skip_forward,
            theme.hintColor,
          ),
        };
        return ListTile(
          dense: true,
          leading: Icon(icon, size: 20, color: color),
          title: Text(
            entry.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: entry.message == null ? null : Text(entry.message!),
        );
      },
    );
  }
}
