import 'dart:async';

import 'package:flutter/foundation.dart';

import '../chapter_text_formatter.dart';
import '../../models/text_replacement_rule.dart';
import '../text_replacement_engine.dart';
import 'ai_budget.dart';
import 'ai_chapter_snapshot.dart';
import 'ai_coordinator.dart';
import 'ai_display_composition.dart';
import 'ai_feedback.dart';
import 'ai_models.dart';
import 'ai_reader_comments.dart';
import 'ai_request_foreground.dart';
import 'ai_settings.dart';
import 'ai_store.dart';

class AiChapterView {
  const AiChapterView({
    required this.bookId,
    required this.chapterId,
    required this.snapshot,
    required this.composition,
    required this.mode,
    required this.status,
    required this.aiEnabled,
    required this.consent,
    this.lastError,
  });

  final String bookId;
  final String chapterId;
  final AiChapterSnapshot snapshot;
  final AiCompositionResult composition;
  final AiDisplayMode mode;
  final String status;
  final bool aiEnabled;
  final bool consent;
  final String? lastError;

  bool get hasCache => composition.formal != null;
}

/// Process-wide facade used by the reader, settings pages and backup.
///
/// It owns no BuildContext. Every operation is safe to call before [init]
/// completes; the store/settings then report unavailable and callers degrade to
/// the original chapter.
class AiReadingController extends ChangeNotifier {
  AiReadingController._();
  static final instance = AiReadingController._();

  final _settings = AiSettingsStore.instance;
  final _store = AiStore.instance;
  final _composition = AiDisplayComposition.instance;
  final _coordinator = AiCoordinator.instance;

  bool _initialized = false;
  Future<void>? _initFuture;
  int revision = 0;
  int _prefetchEpoch = 0;
  final _status = <String, AiChapterRunStatus>{};
  final _inflight = <String, Future<AiTaskResult?>>{};
  final _cancels = <String, Completer<void>>{};
  final _forcedRefreshQueued = <String, Object>{};
  final _progress = <String, ValueNotifier<AiStreamProgress?>>{};
  final _statusRecorded = <String>{};
  // The same chapter ID can name different content after a manual edit or
  // TXT re-split. Keep in-flight work scoped to the content generation,
  // independently of the content-hash-keyed formal cache.
  final _bookStatusGenerations = <String, int>{};
  final _chapterStatusGenerations = <String, int>{};
  Future<void> _statusMutationTail = Future<void>.value();

  /// Rebase the idle queue before a widget test discards its fake async zone.
  @visibleForTesting
  Future<void> drainStatusWritesForTesting() async {
    Future<void> pending;
    do {
      pending = _statusMutationTail;
      await pending;
    } while (!identical(pending, _statusMutationTail));
    _statusMutationTail = Future<void>.value();
  }

  (int, int) _statusGeneration(String bookId, String chapterId) => (
    _bookStatusGenerations[bookId] ?? 0,
    _chapterStatusGenerations[_chapterKey(bookId, chapterId)] ?? 0,
  );

  /// Capture before asynchronous chapter preparation so work holding old
  /// content cannot adopt a newer generation merely by entering viewFor late.
  (int, int) chapterStatusGeneration(String bookId, String chapterId) =>
      _statusGeneration(bookId, chapterId);

  bool _isStatusCurrent(
    String bookId,
    String chapterId,
    (int, int) generation,
  ) => _statusGeneration(bookId, chapterId) == generation;

  // Serialize status-index writes with invalidation. An already started write
  // finishes before deletion; a fresh generation's write follows deletion.
  // A failed mutation must not block subsequent mutations.
  Future<void> _mutateStatus(Future<void> Function() mutate) {
    final next = _statusMutationTail.then((_) => mutate());
    _statusMutationTail = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return next;
  }

  Future<void> _putChapterStatus(
    AiChapterCheckStatus status,
    (int, int) generation,
  ) => _mutateStatus(() async {
    if (_isStatusCurrent(status.bookId, status.chapterId, generation)) {
      await _store.putChapterStatus(status);
    }
  });

  void _forgetStatusWhere(bool Function(String key) matches) {
    // Detach first so a new request for the same chapter cannot join the
    // cancelled request. Its finally block uses identity checks.
    _inflight.removeWhere((key, _) => matches(key));
    _forcedRefreshQueued.removeWhere((key, _) => matches(key));
    final cancelled = [
      for (final key in _cancels.keys.where(matches).toList())
        _cancels.remove(key)!,
    ];
    for (final cancel in cancelled) {
      if (!cancel.isCompleted) cancel.complete();
    }
    _status.removeWhere((key, _) => matches(key));
    _knownDisplays.removeWhere((key, _) => matches(key));
    // A silent invalidation happens while the reader is swapping content.
    // Do not synchronously wake old chapter observers in that window; the
    // next request resets its progress notifier on start.
    // The idle status hides obsolete progress; never notify progress
    // listeners as part of invalidation.
  }

  final _knownDisplays =
      <String, ({String bookId, String hash, int revision})>{};

  /// The last content-derived display revision seen by a reader, or null when
  /// this chapter has no composition yet / it was invalidated. The reader uses
  /// this to avoid composing the whole chapter for unrelated status updates.
  int? knownDisplayRevision(
    String bookId,
    String chapterId,
    String? canonicalHash,
  ) {
    if (canonicalHash == null) return null;
    final entry = _knownDisplays[_chapterKey(bookId, chapterId)];
    if (entry == null || entry.hash != canonicalHash) return null;
    return entry.revision;
  }

  void _recordDisplay(
    String bookId,
    String chapterId,
    String hash,
    int revision,
  ) {
    _knownDisplays[_chapterKey(bookId, chapterId)] = (
      bookId: bookId,
      hash: hash,
      revision: revision,
    );
  }

  void _invalidateDisplays({String? bookId, String? hash}) {
    if (bookId == null && hash == null) {
      _knownDisplays.clear();
      return;
    }
    _knownDisplays.removeWhere((_, entry) {
      if (bookId != null && entry.bookId != bookId) return false;
      if (hash != null && entry.hash != hash) return false;
      return true;
    });
  }

  AiSettingsStore get settings => _settings;
  AiStore get store => _store;

  bool get isReady =>
      _initialized && _settings.isAvailable && _store.isAvailable;

  Future<void> init() {
    if (_initialized) return Future.value();
    return _initFuture ??= _init().whenComplete(() {
      if (!_initialized) _initFuture = null;
    });
  }

  Future<void> _init() async {
    await _settings.init();
    await _store.init();
    try {
      // Shared gate: a probe started before this init must not be mistaken for
      // a leftover reservation when recovery runs.
      await AiBudgetService.instance.ensureRecovered();
      await _store.recoverInterruptedChapterStatuses();
      await _store.prune();
    } catch (_) {
      // Retention cleanup must never block reading.
    }
    _initialized = _settings.isAvailable && _store.isAvailable;
    _settings.removeListener(_onSettingsChanged);
    _settings.addListener(_onSettingsChanged);
    AiFeedbackService.instance.removeListener(_onSettingsChanged);
    AiFeedbackService.instance.addListener(_onSettingsChanged);
    // Views composed before startup completed may still use default settings
    // or have missed an existing formal result. Refresh them once.
    _onSettingsChanged();
  }

  void _onSettingsChanged() {
    // Settings and feedback can change the effective mode or protection layer.
    // Invalidate the cheap display cache; the composition itself still gates
    // the actual layout rebuild.
    _invalidateDisplays();
    revision++;
    notifyListeners();
  }

  String _chapterKey(String bookId, String chapterId) =>
      '$bookId\u0000$chapterId';

  AiChapterRunStatus statusFor(String bookId, String chapterId) =>
      _status[_chapterKey(bookId, chapterId)] ?? AiChapterRunStatus.idle();

  ValueNotifier<AiStreamProgress?> progressFor(
    String bookId,
    String chapterId,
  ) => _progress.putIfAbsent(
    _chapterKey(bookId, chapterId),
    () => ValueNotifier<AiStreamProgress?>(null),
  );

  AiCompositionConfig configFor(String bookId) {
    final effective = _settings.resolve(bookId);
    return AiCompositionConfig(
      aiRequestEnabled: effective.enabled,
      displayMode: effective.displayMode,
    );
  }

  Future<AiChapterView> viewFor({
    required String bookId,
    required String chapterId,
    required String chapterTitle,
    required ChapterContent content,
    required TextReplacementSnapshot customSnapshot,
    bool temporaryOriginal = false,
    int? previewSourceStart,
    int? previewSourceEnd,
    TextReplacementEngine? replacementEngine,
    TextReplacementContext? replacementContext,
    TextReplacementTarget replacementTarget = TextReplacementTarget.content,
    (int, int)? statusGeneration,
    // Pure audio projection may compose older queued content after the
    // reader updates it. Apply hash-keyed results without indexing that view.
    bool recordStatus = true,
  }) async {
    // Reading never waits for AI storage. The app boot and settings pages
    // start [init]; before it finishes, compose with defaults and re-render
    // when the store notifies.
    final generation = statusGeneration ?? _statusGeneration(bookId, chapterId);
    final snapshot = AiChapterSnapshotBuilder.fromContent(
      content,
      chapterTitle,
    );
    // A reader still loading this chapter ignores change notifications.
    // If init finished during composition, retry once before publishing a
    // stale display revision. Never wait for storage on the cold path.
    AiEffectiveSettings effective;
    AiCompositionConfig config;
    AiCompositionResult composition;
    bool startedReady;
    do {
      startedReady = _initialized;
      effective = _settings.resolve(bookId);
      config = AiCompositionConfig(
        aiRequestEnabled: effective.enabled,
        displayMode: effective.displayMode,
        temporaryOriginal: temporaryOriginal,
        previewSourceStart: previewSourceStart,
        previewSourceEnd: previewSourceEnd,
      );
      composition = await _composition.compose(
        bookId: bookId,
        chapterId: chapterId,
        chapterTitle: chapterTitle,
        content: content,
        snapshot: snapshot,
        customSnapshot: customSnapshot,
        config: config,
        replacementEngine: replacementEngine,
        replacementContext: replacementContext,
        replacementTarget: replacementTarget,
      );
    } while (!startedReady && _initialized);
    final formal = composition.formal;
    final current = _isStatusCurrent(bookId, chapterId, generation);
    if (formal != null && current && recordStatus) {
      final recorded = '$bookId\u0000$chapterId\u0000${formal.canonicalHash}';
      if (_statusRecorded.add(recorded)) {
        unawaited(
          _putChapterStatus(
            AiChapterCheckStatus(
              bookId: bookId,
              chapterId: chapterId,
              chapterVersion: '',
              state: AiChapterCheckState.checked,
              canonicalHash: formal.canonicalHash,
              updatedAt: DateTime.now(),
            ),
            generation,
          ).catchError((_) {}),
        );
      }
    }
    if (current && recordStatus) {
      _recordDisplay(
        bookId,
        chapterId,
        snapshot.canonicalHash,
        composition.displayRevision,
      );
    }
    final status = statusFor(bookId, chapterId);
    final label = _statusLabel(
      effective: effective,
      composition: composition,
      status: status,
      config: config,
    );
    return AiChapterView(
      bookId: bookId,
      chapterId: chapterId,
      snapshot: snapshot,
      composition: composition,
      mode: config.effectiveMode,
      status: label,
      aiEnabled: effective.enabled && current,
      consent:
          _settings.device.hasCloudConsent && !_settings.device.deviceDisabled,
      lastError: status.error ?? composition.error,
    );
  }

  String _statusLabel({
    required AiEffectiveSettings effective,
    required AiCompositionResult composition,
    required AiChapterRunStatus status,
    required AiCompositionConfig config,
  }) {
    if (!effective.enabled) return 'AI 阅读优化已关闭';
    if (_settings.device.deviceDisabled) return '本机已停用 AI 请求';
    final consentBlocked = _settings.device.cloudConsentBlockedReason;
    if (consentBlocked != null) return consentBlocked;
    if (status.running) return '校对中';
    if (status.error != null) return '失败，显示原文';
    if (config.effectiveMode == AiDisplayMode.original) {
      final count = composition.formal?.edits.length ?? 0;
      return count == 0 ? '显示原文' : '显示原文，已缓存 $count 处修改';
    }
    if (config.effectiveMode == AiDisplayMode.customOnly) {
      final count = composition.formal?.edits.length ?? 0;
      return count == 0 ? '仅自定义替换' : '显示自定义替换，已缓存 $count 处 AI 修改';
    }
    if (composition.formal != null) {
      if (composition.formal!.edits.isEmpty) return '本章无需修改';
      // 最终可见数只认实际应用后的 spans：回放阶段剔除的已认可修改不会重复
      // 计入，展示层回退到原文时也不应报告有修改被应用。
      final visible = composition.applied?.spans.length ?? 0;
      final dropped = composition.guardDroppedEdits.length;
      if (visible <= 0) {
        final failure = composition.error;
        if (failure != null && failure.trim().isNotEmpty) return failure;
        if (dropped > 0) {
          return composition.skippedByProtection > 0
              ? '修改未通过校验或被锁定跳过'
              : '修改未通过校验，已显示原文';
        }
        return '修改均被锁定跳过';
      }
      if (dropped > 0) return '已应用 $visible 处修改，$dropped 处未通过校验';
      return '已应用 $visible 处修改';
    }
    return '未校对';
  }

  /// Starts a real request. [automatic] means prefetch: over-budget stops
  /// silently instead of asking for confirmation. Manual calls can return
  /// `needsBudgetConfirmation`; the UI then asks and retries with
  /// [confirmedOverBudget].
  Future<AiTaskResult?> requestChapter({
    required String bookId,
    required String chapterId,
    required String chapterTitle,
    required ChapterContent content,
    String? chapterVersion,
    bool forceRefresh = false,
    bool automatic = false,
    bool confirmedOverBudget = false,
    // 本章读者留言：由程序整理的数据，只作为参考交给模型，不当作指令。
    List<AiReaderComment>? comments,
    // 读者留言的惰性加载器：只有确实要发起模型请求时（已开启、已同意、
    // 缓存未命中）才会调用，被门禁拦下或命中缓存的路径不会碰段评接口。
    Future<List<AiReaderComment>> Function()? commentsLoader,
    // 外部停止信号（如整本校对的停止按钮）：直接透传给 coordinator，
    // 不依赖调用方经 [cancelChapterRequest] 间接取消。
    Future<void>? cancelTrigger,
  }) async {
    if (!_initialized) return null;
    final generation = _statusGeneration(bookId, chapterId);
    await init();
    if (!isReady || !_isStatusCurrent(bookId, chapterId, generation)) {
      return null;
    }
    // Ask once for the notification permission used by the foreground
    // service. Denial only hides the system stop action; it must not block the
    // request itself.
    unawaited(AiRequestForeground.ensureNotificationPermission());
    final AiChapterSnapshot snapshot;
    try {
      snapshot = AiChapterSnapshotBuilder.fromContent(content, chapterTitle);
    } on AiSnapshotException {
      return null;
    }
    // A chapter may have only one in-flight request. Different chapters can
    // still run concurrently, and the formal cache remains hash-keyed.
    final key = _chapterKey(bookId, chapterId);
    final existing = _inflight[key];
    if (existing != null) {
      if (!forceRefresh || _forcedRefreshQueued.containsKey(key)) {
        final result = await existing;
        return _isStatusCurrent(bookId, chapterId, generation) ? result : null;
      }
      final queued = Object();
      _forcedRefreshQueued[key] = queued;
      try {
        await existing;
      } catch (_) {
        // A failed in-flight task must not swallow the explicit refresh.
      } finally {
        if (identical(_forcedRefreshQueued[key], queued)) {
          _forcedRefreshQueued.remove(key);
        }
      }
      if (!_isStatusCurrent(bookId, chapterId, generation)) return null;
      return requestChapter(
        bookId: bookId,
        chapterId: chapterId,
        chapterTitle: chapterTitle,
        content: content,
        chapterVersion: chapterVersion,
        forceRefresh: true,
        automatic: automatic,
        confirmedOverBudget: confirmedOverBudget,
        comments: comments,
        commentsLoader: commentsLoader,
        cancelTrigger: cancelTrigger,
      );
    }
    final future = _runRequest(
      bookId: bookId,
      chapterId: chapterId,
      chapterTitle: chapterTitle,
      content: content,
      snapshot: snapshot,
      generation: generation,
      chapterVersion: chapterVersion,
      forceRefresh: forceRefresh,
      automatic: automatic,
      confirmedOverBudget: confirmedOverBudget,
      comments: comments,
      commentsLoader: commentsLoader,
      cancelTrigger: cancelTrigger,
    );
    _inflight[key] = future;
    try {
      final result = await future;
      return _isStatusCurrent(bookId, chapterId, generation) ? result : null;
    } finally {
      if (identical(_inflight[key], future)) _inflight.remove(key);
    }
  }

  Future<AiTaskResult?> _runRequest({
    required String bookId,
    required String chapterId,
    required String chapterTitle,
    required ChapterContent content,
    required AiChapterSnapshot snapshot,
    required (int, int) generation,
    required String? chapterVersion,
    required bool forceRefresh,
    required bool automatic,
    required bool confirmedOverBudget,
    List<AiReaderComment>? comments,
    Future<List<AiReaderComment>> Function()? commentsLoader,
    Future<void>? cancelTrigger,
  }) async {
    final key = _chapterKey(bookId, chapterId);
    final effective = _settings.resolve(bookId);
    if (!effective.enabled) return null;
    if (!_settings.device.hasCloudConsent || _settings.device.deviceDisabled) {
      return null;
    }
    bool current() => _isStatusCurrent(bookId, chapterId, generation);
    if (!current()) return null;
    _status[key] = AiChapterRunStatus.running();
    final cancellation = Completer<void>();
    _cancels[key] = cancellation;
    final progress = progressFor(bookId, chapterId);
    final externalCancel = cancelTrigger?.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    final abortSignal = externalCancel == null
        ? cancellation.future
        : Future.any<void>([cancellation.future, externalCancel]);
    try {
      await _putChapterStatus(
        AiChapterCheckStatus(
          bookId: bookId,
          chapterId: chapterId,
          chapterVersion: chapterVersion ?? '',
          state: AiChapterCheckState.running,
          canonicalHash: snapshot.canonicalHash,
          updatedAt: DateTime.now(),
        ),
        generation,
      );
      if (!current()) return null;
      progress.value = null;
      notifyListeners();
      if (!current()) return null;
      final result = await _coordinator.runFormal(
        bookId: bookId,
        chapterId: chapterId,
        chapterTitle: chapterTitle,
        content: content,
        kind: forceRefresh ? AiRunKind.formalRefresh : AiRunKind.formalFirst,
        forceRefresh: forceRefresh,
        automatic: automatic,
        confirmedOverBudget: confirmedOverBudget,
        comments: comments,
        commentsLoader: commentsLoader,
        cancelTrigger: abortSignal,
        onState: (state) {
          if (!current()) return;
          final status = _status[key];
          if (status == null) return;
          _status[key] = status.copyWith(running: true, state: state);
          notifyListeners();
        },
        onProgress: (value) {
          if (current()) progress.value = value;
        },
        onNotice: (message) {
          if (!current()) return;
          progress.value = (progress.value ?? const AiStreamProgress())
              .copyWith(notice: message);
        },
      );
      if (!current()) return null;
      _status[key] = AiChapterRunStatus(
        running: false,
        success: result.ok,
        error: result.error,
        formal: result.formal,
        needsBudgetConfirmation: result.needsBudgetConfirmation,
        budgetMessage: result.budgetMessage,
        state: result.ok
            ? AiRunState.success
            : result.errorCodes.contains('REQUEST_ABORTED')
            ? AiRunState.cancelled
            : AiRunState.failed,
      );
      await _putChapterStatus(
        AiChapterCheckStatus(
          bookId: bookId,
          chapterId: chapterId,
          chapterVersion: chapterVersion ?? '',
          state: result.ok
              ? AiChapterCheckState.checked
              : AiChapterCheckState.failed,
          canonicalHash: result.snapshot.canonicalHash,
          errorCode: result.errorCodes.isEmpty ? null : result.errorCodes.first,
          updatedAt: DateTime.now(),
        ),
        generation,
      );
      if (!current()) return null;
      _invalidateDisplays(bookId: bookId, hash: result.snapshot.canonicalHash);
      revision++;
      notifyListeners();
      return result;
    } catch (error) {
      if (!current()) return null;
      _status[key] = AiChapterRunStatus(
        running: false,
        success: false,
        error: '$error',
        state: AiRunState.failed,
      );
      try {
        await _putChapterStatus(
          AiChapterCheckStatus(
            bookId: bookId,
            chapterId: chapterId,
            chapterVersion: chapterVersion ?? '',
            state: AiChapterCheckState.failed,
            canonicalHash: snapshot.canonicalHash,
            errorCode: 'EXCEPTION',
            updatedAt: DateTime.now(),
          ),
          generation,
        );
      } catch (_) {}
      if (!current()) return null;
      revision++;
      notifyListeners();
      return null;
    } finally {
      if (identical(_cancels[key], cancellation)) {
        _cancels.remove(key);
      }
    }
  }

  /// Called after an external restore/rebind writes chapters or protections.
  /// Display versions are content-derived, so clearing transient status and
  /// notifying is enough; the reader will recompose only if the final display
  /// actually changed.
  void notifyExternalDataChanged() {
    _status.clear();
    _statusRecorded.clear();
    _invalidateDisplays();
    revision++;
    notifyListeners();
  }

  Future<void> clearFormalCache() async {
    cancelPrefetch();
    await _store.clearFormal();
    _status.clear();
    _statusRecorded.clear();
    _invalidateDisplays();
    revision++;
    notifyListeners();
  }

  /// Removes the formal results for a set of books, leaving every other AI
  /// asset (feedback, protections, prompts, usage) intact.
  Future<void> clearFormalCacheForBooks(Set<String> bookIds) async {
    if (bookIds.isEmpty) return;
    cancelPrefetch();
    await _store.clearFormalForBooks(bookIds);
    _status.removeWhere((key, _) {
      final separator = key.indexOf('\u0000');
      return separator > 0 && bookIds.contains(key.substring(0, separator));
    });
    _statusRecorded.removeWhere((key) {
      final separator = key.indexOf('\u0000');
      return separator > 0 && bookIds.contains(key.substring(0, separator));
    });
    for (final bookId in bookIds) {
      _invalidateDisplays(bookId: bookId);
    }
    revision++;
    notifyListeners();
  }

  /// Removes formal results by canonical hash for one book. Chapters that
  /// share the same 正文 hash share one formal entry, so their status rows are
  /// removed together and the directory falls back to「未校验」.
  Future<void> clearFormalCacheForHashes(
    String bookId,
    Set<String> hashes,
  ) async {
    if (hashes.isEmpty) return;
    cancelPrefetch();
    await _store.clearFormalForHashes(bookId, hashes);
    _status.removeWhere((key, _) => key.startsWith('$bookId\u0000'));
    _statusRecorded.removeWhere((key) => key.startsWith('$bookId\u0000'));
    for (final hash in hashes) {
      _invalidateDisplays(bookId: bookId, hash: hash);
    }
    revision++;
    notifyListeners();
  }

  Future<List<AiChapterCheckStatus>> chapterStatuses(String bookId) async {
    if (!_initialized) return const [];
    // A concurrent invalidation may have queued another operation while
    // this read was waiting. Never restore from a superseded status index.
    while (true) {
      final tail = _statusMutationTail;
      await tail;
      if (!identical(tail, _statusMutationTail)) continue;
      final statuses = await _store.chapterStatuses(bookId);
      if (identical(tail, _statusMutationTail)) return statuses;
    }
  }

  /// 清理某本书的全部章节校对状态（持久化状态 + 进程内状态）。
  ///
  /// 本地 TXT 重切目录会复用 `bookId:chapter:i`；旧状态不清理会让全本校对
  /// 按 chapterId 恢复“已校过（缓存）/失败”并跳过新正文。[notify] 默认广播；
  /// 重切流程传 false，避免阅读器在旧正文尚未替换时响应通知并把旧状态写回。
  Future<void> clearBookChapterStatuses(
    String bookId, {
    bool notify = true,
  }) async {
    cancelPrefetch();
    _bookStatusGenerations.update(
      bookId,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    final prefix = '$bookId\u0000';
    _forgetStatusWhere((key) => key.startsWith(prefix));
    _statusRecorded.removeWhere((key) => key.startsWith(prefix));
    revision++;
    try {
      await _mutateStatus(() async {
        await _store.init();
        await _store.clearChapterStatuses(bookId);
      });
    } finally {
      if (notify) notifyListeners();
    }
  }

  /// 清理单章校对状态；阅读器手动编辑正文后调用，避免旧“已校过（缓存）”
  /// 状态让全本校对跳过编辑后的新正文。
  Future<void> clearChapterStatus(
    String bookId,
    String chapterId, {
    bool notify = true,
  }) async {
    final key = _chapterKey(bookId, chapterId);
    _chapterStatusGenerations.update(
      key,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    _forgetStatusWhere((candidate) => candidate == key);
    _statusRecorded.removeWhere(
      (candidate) => candidate.startsWith('$key\u0000'),
    );
    revision++;
    try {
      await _mutateStatus(() async {
        await _store.init();
        await _store.clearChapterStatus(bookId, chapterId);
      });
    } finally {
      if (notify) notifyListeners();
    }
  }

  /// Stops the request for one chapter. The in-flight HTTP call is aborted;
  /// the provider may still have received it, so the request ledger keeps the
  /// usage as unknown rather than pretending it never happened.
  void cancelChapterRequest(String bookId, String chapterId) {
    final cancel = _cancels.remove(_chapterKey(bookId, chapterId));
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  /// Cancels queued prefetch work. An HTTP request that is already in flight
  /// cannot be un-billed, but no further chapter will be requested.
  void cancelPrefetch() {
    _prefetchEpoch++;
  }

  /// Called by the reader when the progress crosses the configured trigger.
  Future<void> maybePrefetch({
    required String bookId,
    required String nextChapterId,
    required String nextChapterTitle,
    required ChapterContent nextContent,
    String? nextChapterVersion,
    required double chapterProgress,
    // 预取章节的读者留言，使预取结果与按需请求一致。
    List<AiReaderComment>? comments,
    // 读者留言的惰性加载器：只有全部门禁与正式缓存检查都通过后才会调用。
    Future<List<AiReaderComment>> Function()? commentsLoader,
    (int, int)? statusGeneration,
  }) async {
    if (!_initialized) return;
    final epoch = _prefetchEpoch;
    final generation =
        statusGeneration ?? _statusGeneration(bookId, nextChapterId);
    bool current() =>
        epoch == _prefetchEpoch &&
        _isStatusCurrent(bookId, nextChapterId, generation);
    await init();
    if (!isReady || !current()) return;
    final effective = _settings.resolve(bookId);
    if (!effective.enabled || !effective.prefetchEnabled) return;
    if (effective.displayMode != AiDisplayMode.aiOptimized) return;
    if (!_settings.device.hasCloudConsent || _settings.device.deviceDisabled) {
      return;
    }
    if (chapterProgress < effective.prefetchTriggerRatio) return;
    final AiChapterSnapshot snapshot;
    try {
      snapshot = AiChapterSnapshotBuilder.fromContent(
        nextContent,
        nextChapterTitle,
      );
    } on AiSnapshotException {
      return;
    }
    if (_inflight.containsKey(_chapterKey(bookId, nextChapterId))) {
      return;
    }
    final cached = await _store.formal(bookId, snapshot.canonicalHash);
    if (!current()) return;
    if (cached != null) {
      await _putChapterStatus(
        AiChapterCheckStatus(
          bookId: bookId,
          chapterId: nextChapterId,
          chapterVersion: nextChapterVersion ?? '',
          state: AiChapterCheckState.checked,
          canonicalHash: snapshot.canonicalHash,
          updatedAt: DateTime.now(),
        ),
        generation,
      );
      if (!current()) return;
      _status[_chapterKey(bookId, nextChapterId)] = AiChapterRunStatus(
        running: false,
        success: true,
        formal: cached,
        state: AiRunState.success,
      );
      revision++;
      notifyListeners();
      return;
    }
    await requestChapter(
      bookId: bookId,
      chapterId: nextChapterId,
      chapterTitle: nextChapterTitle,
      content: nextContent,
      chapterVersion: nextChapterVersion,
      automatic: true,
      comments: comments,
      commentsLoader: commentsLoader,
    );
  }

  Future<void> setBookDisplayMode(String bookId, AiDisplayMode? mode) async {
    if (mode == null) {
      await _settings.clearBookOverride(bookId, 'displayMode');
    } else {
      await _settings.setBookOverride(bookId, 'displayMode', mode.name);
    }
    _invalidateDisplays();
    revision++;
    notifyListeners();
  }

  Future<void> setCloudConsent(bool value) async {
    if (!value) cancelPrefetch();
    await _settings.saveDevice(_settings.device.copyWith(cloudConsent: value));
    _invalidateDisplays();
    revision++;
    notifyListeners();
  }
}

class AiChapterRunStatus {
  const AiChapterRunStatus({
    required this.running,
    required this.success,
    required this.state,
    this.error,
    this.formal,
    this.needsBudgetConfirmation = false,
    this.budgetMessage,
  });

  factory AiChapterRunStatus.idle() => const AiChapterRunStatus(
    running: false,
    success: false,
    state: AiRunState.interrupted,
  );

  factory AiChapterRunStatus.running() => const AiChapterRunStatus(
    running: true,
    success: false,
    state: AiRunState.running,
  );

  final bool running;
  final bool success;
  final AiRunState state;
  final String? error;
  final AiFormalCacheEntry? formal;
  final bool needsBudgetConfirmation;
  final String? budgetMessage;

  AiChapterRunStatus copyWith({
    bool? running,
    bool? success,
    AiRunState? state,
    String? error,
    AiFormalCacheEntry? formal,
    bool? needsBudgetConfirmation,
    String? budgetMessage,
  }) => AiChapterRunStatus(
    running: running ?? this.running,
    success: success ?? this.success,
    state: state ?? this.state,
    error: error ?? this.error,
    formal: formal ?? this.formal,
    needsBudgetConfirmation:
        needsBudgetConfirmation ?? this.needsBudgetConfirmation,
    budgetMessage: budgetMessage ?? this.budgetMessage,
  );
}
