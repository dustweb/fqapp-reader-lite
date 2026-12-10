import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/media_item.dart';
import '../chapter_cache_store.dart';
import '../chapter_text_formatter.dart';
import '../reader_chapter_order.dart';
import 'ai_controller.dart';
import 'ai_coordinator.dart';

/// 全本校对里单章的结论。
enum AiProofreadOutcome {
  /// 模型返回且全部修改通过校验。
  passed,

  /// 没有真正校对：AI 未启用、超出预算、正文为空、被停止或不可校验。
  skipped,

  /// 请求或校验失败。
  failed,
}

class AiProofreadEntry {
  const AiProofreadEntry({
    required this.chapterId,
    required this.title,
    required this.outcome,
    this.message,
  });

  final String chapterId;
  final String title;
  final AiProofreadOutcome outcome;
  final String? message;
}

/// 整本书逐章跑一遍 AI 阅读的校对链路（与阅读器里「预校对」同一套）。
///
/// 复用 [AiReadingController.requestChapter]：提示词、预算、限速、正式缓存
/// 都只有一处实现，已校对过的章节直接命中缓存，不会重复计费。
///
/// 每个 [bookId] 只有一个实例（[shared]）：离开页面再回来要能看到原来的
/// 结果和进度，不能因为页面重建就把这批记录丢掉。
class AiBookProofread extends ChangeNotifier {
  AiBookProofread({
    required this.bookId,
    required List<Chapter> chapters,
    required this.loader,
    this.cache,
  }) : _sourceChapters = List.unmodifiable(chapters),
       _chapters = List.unmodifiable(chapters) {
    _unsubscribeOrder = ReaderChapterOrder.instance.subscribe(
      bookId,
      _applyOrder,
    );
  }

  static final _byBook = <String, AiBookProofread>{};

  /// 取这本书的唯一校对器；没有就建一个。
  static AiBookProofread shared({
    required String bookId,
    required List<Chapter> chapters,
    required Future<String> Function(Chapter chapter) loader,
    ChapterCache? cache,
  }) {
    final existing = _byBook[bookId];
    if (existing != null) {
      existing._sourceChapters = List.unmodifiable(chapters);
      existing.loader = loader;
      existing.cache = cache;
      existing._setOrder();
      return existing;
    }
    return _byBook[bookId] = AiBookProofread(
      bookId: bookId,
      chapters: chapters,
      loader: loader,
      cache: cache,
    );
  }

  final String bookId;
  List<Chapter> _sourceChapters;
  List<Chapter> _chapters;
  List<Chapter> get chapters => _chapters;
  late final VoidCallback _unsubscribeOrder;
  Future<void>? _preparation;

  /// 缓存未命中时取正文。
  Future<String> Function(Chapter chapter) loader;
  ChapterCache? cache;

  final _entries = <AiProofreadEntry>[];
  final _pendingIds = <String>{};
  final _batchChapters = <String, Chapter>{};
  int _chapterCursor = 0;
  int? _batchTotal;
  int _done = 0;
  bool _running = false;
  bool _stopped = false;
  bool _budgetConfirmed = false;
  bool _halted = false;
  String? _currentChapterId;
  Completer<void>? _stopSignal;

  List<AiProofreadEntry> get entries => List.unmodifiable(_entries);
  int get done => _done;

  /// 本批目标按身份固定；反转只改变尚未处理章节的执行顺序。
  int get total => _batchTotal ?? chapters.length;
  bool get running => _running;

  /// 已经点了停止、正在收尾。
  bool get stopping => _running && _stopped;

  /// 本批次是被停止结束的（收尾之后仍然保留，用来说明为什么没跑完）。
  bool get halted => _halted;

  int get passed => _count(AiProofreadOutcome.passed);
  int get failed => _count(AiProofreadOutcome.failed);
  int get skipped => _count(AiProofreadOutcome.skipped);

  double get fraction => total == 0 ? 0 : _done / total;

  int _count(AiProofreadOutcome outcome) =>
      _entries.where((entry) => entry.outcome == outcome).length;

  Future<void> prepare() => _preparation ??= _prepare();

  Future<void> _prepare() async {
    try {
      await ReaderChapterOrder.instance.load();
      _setOrder();
    } catch (_) {
      _preparation = null;
      rethrow;
    }
  }

  void _setOrder() {
    _chapters = ReaderChapterOrder.instance.chapters(bookId, _sourceChapters);
    _chapterCursor = 0;
    for (final chapter in _chapters) {
      if (_batchChapters.containsKey(chapter.itemId)) {
        _batchChapters[chapter.itemId] = chapter;
      }
    }
  }

  Future<void> _applyOrder() async {
    _setOrder();
    notifyListeners();
  }

  Chapter? _nextPending() {
    while (_chapterCursor < _chapters.length) {
      final chapter = _chapters[_chapterCursor++];
      if (_pendingIds.remove(chapter.itemId)) return chapter;
    }
    // A refreshed catalogue may remove a target while a batch is running.
    // Retain its identity instead of silently dropping already accepted work.
    if (_pendingIds.isEmpty) return null;
    final id = _pendingIds.first;
    _pendingIds.remove(id);
    return _batchChapters[id];
  }

  /// 顺序校对整本；[confirmedOverBudget] 表示用户已在开始前确认可能超额。
  /// [startIndex] 用于「从当前章节开始」。
  Future<void> start({
    bool confirmedOverBudget = false,
    int startIndex = 0,
    String? startChapterId,
  }) async {
    if (_running) return;
    _running = true;
    _stopped = false;
    _halted = false;
    try {
      await prepare();
      if (_stopped) return;
      final identityIndex = startChapterId == null
          ? -1
          : chapters.indexWhere((chapter) => chapter.itemId == startChapterId);
      if (startChapterId != null && identityIndex < 0) {
        throw StateError('起始章节已不在目录，请重新选择');
      }
      final first = identityIndex >= 0
          ? identityIndex
          : startIndex.clamp(0, chapters.length);
      _pendingIds.clear();
      _batchChapters.clear();
      _chapterCursor = first;
      for (final chapter in chapters.skip(first)) {
        _pendingIds.add(chapter.itemId);
        _batchChapters[chapter.itemId] = chapter;
      }
      _batchTotal = _pendingIds.length;
      _budgetConfirmed = confirmedOverBudget;
      _done = 0;
      _currentChapterId = null;
      _stopSignal = null;
      _entries.clear();
      notifyListeners();
      final blocked = _gateBlocked();
      if (blocked != null) {
        // AI 没开就整本标跳过：不拉正文，也不发任何请求，批量更新后统一通知。
        while (!_stopped) {
          final chapter = _nextPending();
          if (chapter == null) break;
          _entries.add(
            AiProofreadEntry(
              chapterId: chapter.itemId,
              title: chapter.title,
              outcome: AiProofreadOutcome.skipped,
              message: blocked,
            ),
          );
          _done++;
        }
        return;
      }
      while (!_stopped) {
        final chapter = _nextPending();
        if (chapter == null) break;
        _entries.add(await _proofread(chapter));
        _done++;
        notifyListeners();
      }
    } finally {
      _running = false;
      _stopped = false;
      _currentChapterId = null;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _unsubscribeOrder();
    super.dispose();
  }

  /// 停止：立刻取消当前章的请求，页面马上回到空闲，不等模型返回。
  void stop() {
    if (!_running || _stopped) return;
    _stopped = true;
    _halted = true;
    final current = _currentChapterId;
    if (current != null) {
      AiReadingController.instance.cancelChapterRequest(bookId, current);
    }
    _stopSignal?.complete();
    notifyListeners();
  }

  /// 开始前的整体闸门：任一条不满足，整本都不会产生正文请求。
  String? _gateBlocked() {
    final settings = AiReadingController.instance.settings;
    final effective = settings.resolve(bookId);
    if (!effective.enabled) return '本书未开启 AI 阅读，已跳过';
    if (!settings.device.cloudConsent || settings.device.deviceDisabled) {
      return '未同意云端 AI 或本机已停用，已跳过';
    }
    return null;
  }

  Future<AiProofreadEntry> _proofread(Chapter chapter) async {
    _currentChapterId = chapter.itemId;
    final stop = _stopSignal = Completer<void>();
    try {
      final text = await _text(chapter);
      if (_stopped) return _stoppedEntry(chapter);
      if (text == null || text.trim().isEmpty) {
        return AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.skipped,
          message: '正文为空，已跳过',
        );
      }
      final ChapterContent content;
      try {
        content = ChapterContent.isStructuredCache(text)
            ? ChapterContent.fromCacheText(text)
            : parseChapterContent(text);
      } catch (_) {
        return AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.failed,
          message: '正文无法解析',
        );
      }
      AiTaskResult? result;
      try {
        // 停止信号与请求赛跑：点停止后立即收尾，迟到的结果直接丢弃。
        result = await Future.any<AiTaskResult?>([
          AiReadingController.instance.requestChapter(
            bookId: bookId,
            chapterId: chapter.itemId,
            chapterTitle: chapter.title,
            content: content,
            chapterVersion: chapter.version,
            automatic: false,
            confirmedOverBudget: _budgetConfirmed,
          ),
          stop.future.then((_) => null),
        ]);
      } catch (error) {
        if (_stopped) return _stoppedEntry(chapter);
        return AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.failed,
          message: '请求失败：$error',
        );
      }
      if (_stopped) return _stoppedEntry(chapter);
      if (result == null) {
        return AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.skipped,
          message: 'AI 未启用或该章不可校对，已跳过',
        );
      }
      if (result.needsBudgetConfirmation) {
        return AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.skipped,
          message: result.budgetMessage ?? '超出预算，已跳过',
        );
      }
      if (!result.ok) {
        return AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.failed,
          message: result.error ?? '校对未通过',
        );
      }
      final validation = result.validation;
      if (validation != null && !validation.valid) {
        final codes = validation.errors
            .map((issue) => issue.code)
            .where((code) => code.isNotEmpty)
            .toSet()
            .join('、');
        return AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.failed,
          message: codes.isEmpty ? '校对未通过' : '校对未通过：$codes',
        );
      }
      return AiProofreadEntry(
        chapterId: chapter.itemId,
        title: chapter.title,
        outcome: AiProofreadOutcome.passed,
      );
    } finally {
      _currentChapterId = null;
      if (identical(_stopSignal, stop)) _stopSignal = null;
    }
  }

  AiProofreadEntry _stoppedEntry(Chapter chapter) => AiProofreadEntry(
    chapterId: chapter.itemId,
    title: chapter.title,
    outcome: AiProofreadOutcome.skipped,
    message: '已停止',
  );

  Future<String?> _text(Chapter chapter) async {
    try {
      final cached = await cache?.read(
        bookId: bookId,
        chapterId: chapter.itemId,
      );
      if (cached != null && cached.isNotEmpty) return cached;
      return await loader(chapter);
    } catch (_) {
      return null;
    }
  }
}
