part of '../pages/audio_page.dart';

/// 分钟档到点暂停，按章定时由 [_onChapterFinished] 在章末处理。
void _applySleepTimerChoice(
  _AudioPlaybackController c,
  SleepTimerChoice next, {
  Duration? extended,
  bool automatic = false,
}) {
  if (c._closed) return;
  c._sleepTimer?.cancel();
  c._sleepTimer = null;
  c._sleepTimerTick?.cancel();
  c._sleepTimerTick = null;

  final atChapterEnd = next.endOfChapter;
  if (c._sleepChoice.endOfChapter != atChapterEnd) {
    if (atChapterEnd) c._discardNextAudio();
    unawaited(AudioPreferences.instance.setSleepAtChapterEnd(atChapterEnd));
  }

  final minutes = next.minutes;
  c._update(() {
    c._sleepChoice = next;
    c._sleepRemaining = minutes == null
        ? null
        : extended ?? Duration(minutes: minutes);
  });
  if (!automatic && extended == null) {
    ++c._sleepRevision;
    c._pendingSleepBook = next.isOff ? null : c._bookId;
    if (!next.isOff) unawaited(c._persistProgress());
  }
  if (next.isOff) c._pendingSleepBook = null;
  _syncShake(c);
  // At chapter end restore the volume only after native pause completes.
  if (!automatic || !next.isOff) _syncFade(c);
  c._publishMoreState();
  if (minutes == null) return;
  c._sleepTimer = Timer(c._sleepRemaining!, () {
    c._sleepTimer = null;
    c._sleepTimerTick?.cancel();
    if (c._closed) return;
    c._pendingSleepBook = null;
    // 到期也要撤销锁屏、挂起和音频中断留下的自动恢复意图。
    if (c._wantPlay && !c._completed) {
      unawaited(c._persistProgress(sleepStop: '$minutes 分钟'));
    }
    unawaited(c._pauseForOtherMedia().whenComplete(() => _syncFade(c)));
    c._update(() {
      c._sleepChoice = const SleepTimerChoice.off();
      c._sleepRemaining = null;
    });
    _syncShake(c);
    c._publishMoreState();
  });
  _startSleepTicker(c);
}

/// 睡眠定时的秒级倒计时刷新。
void _startSleepTicker(_AudioPlaybackController c) {
  c._sleepTimerTick?.cancel();
  final duration = c._sleepRemaining!;
  c._sleepTimerTick = Timer.periodic(const Duration(seconds: 1), (timer) {
    if (c._closed) return;
    final next = duration - Duration(seconds: timer.tick);
    c._update(() => c._sleepRemaining = next > Duration.zero ? next : null);
    if (next > Duration.zero) _syncFade(c);
    c._publishMoreState();
    if (next <= Duration.zero) c._sleepTimerTick?.cancel();
  });
}

void _syncFade(_AudioPlaybackController c) {
  if (c._closed || isMediaDesktop) return;
  var left = c._sleepRemaining;
  if (c._sleepChoice.endOfChapter && c._duration > Duration.zero) {
    final outro = c._effectiveOutro(
      c._smartSkip && c._detectedGeneration == c._generation,
    );
    left = c._options.chapterRemaining(
      c._duration,
      c._position.value,
      outro.outroSeconds,
      c._rate,
    );
  }
  final factor = c._options.fadeFactor(left);
  if (c._fadeFactor == factor) return;
  c._fadeFactor = factor;
  unawaited(c._changeBookVolume(c._bookVolume));
}

void _syncShake(_AudioPlaybackController c) {
  if (c._closed ||
      !isAndroidPlatform ||
      !c._appActive ||
      !c._options.shake ||
      c._sleepRemaining == null) {
    unawaited(c._shake?.cancel());
    c._shake = null;
    return;
  }
  c._shake ??= const AppEventChannel('fqapp/sleep_shake')
      .receiveBroadcastStream()
      .listen(
        (event) {
          final left = c._sleepRemaining;
          if (event != true ||
              c._closed ||
              !c._appActive ||
              !c._options.shake ||
              left == null ||
              left.inMinutes >= 1435) {
            return;
          }
          _applySleepTimerChoice(
            c,
            SleepTimerChoice.minutes(c._sleepChoice.minutes! + 5),
            extended: left + const Duration(minutes: 5),
          );
        },
        onError: (Object _) {
          c._options.shake = false;
        },
        onDone: () {
          c._shake = null;
        },
      );
}

bool _hasPendingTrackRecovery(_AudioPlaybackController c) =>
    c._subtitlesRecoveryPending || c._timeTrackRecoveryPending;

bool _canRecoverTracks(_AudioPlaybackController c) {
  final player = c._player;
  return !c._closed &&
      !c._loading &&
      c._error == null &&
      !c._completed &&
      c._wantPlay &&
      player != null &&
      player.playing &&
      !player.buffering;
}

/// Stops a queued or in-flight recovery request. Pending stays set so resuming
/// the same chapter can arm a fresh probe without reopening reader follow.
void _cancelTrackRecovery(_AudioPlaybackController c) {
  c._trackRecoveryTimer?.cancel();
  c._trackRecoveryTimer = null;
  final cancellation = c._trackRecoveryCancellation;
  c._trackRecoveryCancellation = null;
  if (cancellation != null && !cancellation.isCompleted) {
    cancellation.complete();
  }
}

void _resetTrackRecovery(_AudioPlaybackController c) {
  _cancelTrackRecovery(c);
  c._subtitlesRecoveryPending = false;
  c._timeTrackRecoveryPending = false;
}

/// 初次重试耗尽后只留下一个低频探测机会。既有 timer 或请求在途时不重置
/// 倒计时，避免 timeline 与 timepoints 完成顺序不同而放大请求频率。
void _scheduleTrackRecovery(_AudioPlaybackController c) {
  if (c._closed || !_hasPendingTrackRecovery(c)) {
    _cancelTrackRecovery(c);
    return;
  }
  if (!_canRecoverTracks(c)) {
    _cancelTrackRecovery(c);
    return;
  }
  if (c._trackRecoveryTimer != null || c._trackRecoveryCancellation != null) {
    return;
  }
  c._trackRecoveryTimer = Timer(
    _AudioPlaybackController._trackRecoveryDelay,
    () {
      c._trackRecoveryTimer = null;
      if (!_hasPendingTrackRecovery(c) || !_canRecoverTracks(c)) return;
      unawaited(_runTrackRecovery(c));
    },
  );
}

Future<void> _runTrackRecovery(_AudioPlaybackController c) async {
  if (c._trackRecoveryCancellation != null || !_canRecoverTracks(c)) return;
  final generation = c._generation;
  final itemId = c._chapters[c._index].itemId;
  final toneId = c._toneId;
  final cancellation = Completer<void>();
  c._trackRecoveryCancellation = cancellation;
  try {
    await Future.wait<void>([
      if (c._subtitlesRecoveryPending)
        _recoverSubtitlesOnce(c, generation, itemId, toneId, cancellation),
      if (c._timeTrackRecoveryPending)
        _recoverTimePointsOnce(c, generation, itemId, toneId, cancellation),
    ]);
  } catch (_) {
    // Recovery is optional; the next eligible playback tick arms another probe.
  } finally {
    if (identical(c._trackRecoveryCancellation, cancellation)) {
      c._trackRecoveryCancellation = null;
    }
    if (!cancellation.isCompleted) cancellation.complete();
  }
  if (c._current(generation)) _scheduleTrackRecovery(c);
}

Future<void> _recoverSubtitlesOnce(
  _AudioPlaybackController c,
  int generation,
  String itemId,
  String toneId,
  Completer<void> cancellation,
) async {
  try {
    final track = await c._loadSubtitles(
      itemId,
      toneId,
      cancel: cancellation.future,
    );
    if (!c._current(generation) || cancellation.isCompleted) return;
    c._subtitlesRecoveryPending = false;
    // A successful empty server response is terminal, but it does not erase a
    // usable local estimate. Only a nonempty server track replaces that
    // fallback and clears the estimated marker.
    if (track.isNotEmpty || !c._subtitlesEstimated) {
      c._subtitles = track;
      c._subtitlesEstimated = false;
      c._detectRepeats();
    }
    c._publishReadAlong();
    c._publishListeningSession(playing: c._player?.playing ?? false);
  } catch (error) {
    if (!c._current(generation) || cancellation.isCompleted) return;
    if (!c._isTransientTrackFailure(error)) {
      c._subtitlesRecoveryPending = false;
    }
  }
}

Future<void> _recoverTimePointsOnce(
  _AudioPlaybackController c,
  int generation,
  String itemId,
  String toneId,
  Completer<void> cancellation,
) async {
  try {
    final track = await c._loadTimePoints(
      itemId,
      toneId,
      cancel: cancellation.future,
    );
    if (!c._current(generation) || cancellation.isCompleted) return;
    // Track, readiness and the chapter alias publish from this one snapshot.
    c._timeTrackRecoveryPending = false;
    c._timeTrack = track;
    c._timeTrackReady = true;
    c._publishReadAlong();
    c._publishListeningSession(playing: c._player?.playing ?? false);
  } catch (error) {
    if (!c._current(generation) || cancellation.isCompleted) return;
    if (!c._isTransientTrackFailure(error)) {
      c._timeTrackRecoveryPending = false;
    }
  }
}

/// 章节播完后的分流：听完本章 → 章末连播 → 其它。
void _onChapterFinished(
  _AudioPlaybackController c, {
  required bool shouldAdvance,
  required NativePlayer player,
  required int generation,
}) {
  if (c._sleepChoice.chapters != null) {
    final next = c._sleepChoice.afterChapter(isLast: c.atLastChapter);
    if (next.isOff) {
      c._visibilityResumeGeneration = null;
      IosAudioSession.cancelInterruption(c._mediaOwner);
      _applySleepTimerChoice(c, next, automatic: true);
      unawaited(c._pause(player, generation).whenComplete(() => _syncFade(c)));
      return;
    }
    // 从两章减到一章时，已预取的下一章仍需播放。
    c._update(() => c._sleepChoice = next);
    c._publishMoreState();
  }
  if (shouldAdvance) {
    unawaited(
      c._switchChapter(
        c._index + 1,
        expectedGeneration: generation,
        automatic: true,
      ),
    );
    return;
  }
  unawaited(c._pause(player, generation));
}

/// 章节播完（自然播完或命中片尾跳过）的统一出口。
///
/// 放在这里而不是控制器里：控制器文件已顶到行数预算，而这个方法是纯编排，
/// 不持有任何自己的状态。
void _handleChapterCompleted(
  _AudioPlaybackController c,
  NativePlayer player,
  int generation, {
  int? outroEvent,
}) {
  if (c._closed || c._completed) return;
  final pending = c._stagedSelection;
  if (pending != null && !pending.installed) {
    if (c._sleepChoice.chapters == null) return;
    // 在新音色就绪前，旧播放器仍持有当前章。它的章末只结算一次，
    // 同时撤销为该章准备的候选，防止迟到的安装或回滚重新起播。
    if (!identical(pending.oldPlayer, player)) return;
    unawaited(c._cancelSourceSelection());
  }
  AppLog.d(
    'audio',
    'event=completed generation=$generation '
        'position_ms=${player.position.inMilliseconds} '
        'duration_ms=${c._duration.inMilliseconds} '
        'skip_outro=${c._skipOutroFired}',
  );
  _cancelTrackRecovery(c);
  final shouldAdvance =
      c._wantPlay &&
      c._autoAdvance &&
      !c._sleepChoice.endOfChapter &&
      !c.atLastChapter;
  c._update(() {
    c._completed = true;
    // 本章照常记为听完。移动端在下一章准备好前仍可暂停。
    c._advancing = (isAndroidPlatform || isIOSPlatform) && shouldAdvance;
    c._wantPlay = c._advancing;
    c._position.value = _AudioPlaybackController._boundedPosition(
      player.position,
      c._duration,
    );
  });
  c._publishReadAlong();
  c._listenTime.stop();
  c._syncForeground();
  unawaited(
    c._persistProgress(
      sleepStop: c._sleepChoice.endOfChapter ? '听完本章' : null,
      outroEvent: outroEvent,
    ),
  );
  // _openChapter resets completion before its source is ready.
  // The next player's playing event will publish the actual start.
  c._publishListeningSession(playing: false);
  // 官方 onPlayCompletion（d.java:92-100）收起播放/同步按钮；阅读页据此
  // 停止显示，下一章起播时由 update(playing:true) 清掉。
  ListeningSession.instance.markCompleted();
  _onChapterFinished(
    c,
    shouldAdvance: shouldAdvance,
    player: player,
    generation: generation,
  );
}

/// 控制器对外的只读查询与跳过配置写入。
///
/// 用 extension 而不是往类里加成员：控制器文件已经顶到行数预算，而这些
/// 都只是对既有私有状态的薄封装。
extension _AudioPlaybackQueries on _AudioPlaybackController {
  /// 当前是否停在本轮目录的最后一章。
  bool get atLastChapter => _index + 1 >= _chapters.length;

  /// 当前字幕轨是否由本地估算生成（服务端没有文稿时的兜底）。
  bool get subtitlesEstimated => _subtitlesEstimated;

  /// 写入跳过片头/片尾（按书持久化）。
  Future<void> setSkipPoints(AudioSkipPoints points) async {
    _skipPoints = points;
    _skipOutroFired = false;
    await AudioPreferences.instance.setSkipIntroSeconds(
      _bookId,
      points.introSeconds,
    );
    await AudioPreferences.instance.setSkipOutroSeconds(
      _bookId,
      points.outroSeconds,
    );
    _publishMoreState();
  }
}

/// 字幕、时长和时间点到达顺序不固定。仅在同一次开章的三项都已
/// 就绪时消费一次缺轨标记，避免从零时长生成空轨或重复读取正文。
void _tryEstimateSubtitles(_AudioPlaybackController c, int generation) {
  final pending = c._missingSubtitles;
  if (pending == null ||
      pending.generation != generation ||
      !c._current(generation) ||
      !c._timeTrackReady ||
      c._duration <= Duration.zero ||
      // Leave the initial decoder and first audio buffer the I/O budget.
      (c.request.offlineTextCache != null && c._wantPlay && !c._hasPlayed) ||
      c._subtitles.isNotEmpty) {
    return;
  }
  c._missingSubtitles = null;
  final itemId = c._chapters[c._index].itemId;
  unawaited(
    _synthesizeSubtitles(
      c,
      itemId,
      generation,
      pending.recognize,
      pending.serverAnswered,
    ),
  );
}

Future<void> _synthesizeSubtitles(
  _AudioPlaybackController c,
  String itemId,
  int generation,
  CachedAudioChapter? recognize,
  bool serverAnswered,
) async {
  final cancel = c._trackCancellation;
  bool current() =>
      c._current(generation) &&
      c._subtitles.isEmpty &&
      cancel?.isCompleted != true;
  final offline = c._offline;
  final sameText =
      c._mode == 'tts' &&
      c._ttsBookId == c._bookId &&
      (!offline ||
          (c._bookId == c.request.bookId &&
              c._toneId != '0' &&
              c._toneId == c.request.sourceLoaderToneId));
  final cache = offline
      ? c.request.offlineTextCache
      : ChapterCacheStore.instance;
  try {
    if (offline && (!sameText || cache == null)) return;
    SubtitleTrack? result;
    if (sameText && cache != null) {
      try {
        final raw = await cache.read(bookId: c._bookId, chapterId: itemId);
        if (!current()) return;
        if (raw != null && raw.trim().isNotEmpty) {
          result = await SubtitleSynthesis.fromChapter(
            ChapterContent.fromCacheText(raw),
            chapterId: itemId,
            duration: c._duration,
            anchors: c._timeTrack,
          );
        }
      } catch (_) {
        // A damaged text cache must never affect audio playback.
      }
    }
    if (!current()) return;
    if (!offline && (result == null || result.isEmpty)) {
      final request = BackendRequest();
      unawaited(cancel?.future.then((_) => request.cancel()));
      final text = await ApiClient.instance.withCancellation(
        request,
        () => ApiClient.instance.contentText(itemId),
      );
      if (!current() || text.trim().isEmpty) return;
      result = await SubtitleSynthesis.buildAsync(
        text: text,
        duration: c._duration,
        anchors: c._timeTrack,
      );
    }
    // A recovered server track or a newer chapter always wins.
    if (!current() || result == null || result.isEmpty) return;
    c._subtitles = result;
    c._subtitlesEstimated = true;
    c._detectRepeats();
    c._publishReadAlong();
    c._publishListeningSession(playing: c._player?.playing ?? false);
  } catch (_) {
    // Optional text is unavailable. The player remains usable.
  } finally {
    // Estimate first. Only enable on-device speech if no subtitle source won.
    if (serverAnswered && current() && OfflineTranscript.isSupported()) {
      c._autoSpeechEligible = recognize == null
          ? c._player?.transcriptPlayerId != null
          : recognize.keyHex.isEmpty;
      if (c._autoSpeechEligible) {
        if (recognize == null) {
          c._scheduleAutoSpeech();
        } else {
          unawaited(c._recognizeLocal(generation, recognize, automatic: true));
        }
      }
    }
  }
}
