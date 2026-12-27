part of '../pages/audio_page.dart';

// Note: 会话持有播放器，页面只订阅；见
// .agents/notes/implemented/architecture/2026-10-15-persistent-audio-session.md.
class _AudioPlaybackController extends ChangeNotifier
    with WidgetsBindingObserver {
  _AudioPlaybackController(this.request);
  final AudioPage request;
  final _options = ListeningOptions();
  final _review = ListeningReview();
  int? _pausedAt;
  bool _closed = false;
  Future<void>? _closing;
  VoidCallback? onStop;
  void Function(String, Future<void> Function())? _onSkip;

  void _update(VoidCallback action) {
    if (_closed) return;
    action();
    notifyListeners();
  }

  /// 听书语速范围。
  ///
  /// 上限之所以能到 3.0：变速走的是 native/audio_tempo 里移植的 YAE atempo，
  /// 其接受范围是 0.5–100（`sp_atempo.c` 的 YAE_ATEMPO_MIN/MAX），不是 ffmpeg
  /// 原版那种单级 0.5–2。
  static const minRate = 0.5;
  static const maxRate = 3.0;

  /// 偏好里存的、路由里传的倍速是否可用。
  ///
  /// 以前是拿一张固定档位表 `contains` 比对；允许滑条微调后，1.1 / 1.6
  /// 这种值不在表里，会被判为非法而回落到 1.0 —— 所以改成范围判断。
  static bool isSupportedRate(double rate) =>
      rate.isFinite && rate >= minRate && rate <= maxRate;

  static const _defaultVoice = AudioVoice(id: '0', label: '默认音色');

  late String _bookId;
  late String _title;
  late String _cover;
  late List<Chapter> _chapters;
  late List<Chapter> _sourceChapters;
  VoidCallback? _unsubscribeOrder;
  late int _index;
  late final AudioHistory _history;
  int _settingsGeneration = 0;
  Future<void> _settingsReady = Future<void>.value();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _listenTime = Stopwatch();
  Future<void> _releases = Future<void>.value();
  NativePlayer? _player;
  _AudioSelectionTransaction? _stagedSelection;
  String? _workId;
  bool _startupPreferenceFallback = false;
  String? _resolvedInitialTone;
  Duration? _resolvedStartPosition;
  ({int? paraIndex, int ordinal})? _resolvedStartParagraph;
  double? _resolvedStartFraction;
  AudioSource? _resolvedStartSource;
  int? _activeIndex;
  bool _hasPlayed = false;
  // A decoder may briefly report zero while buffering, seeking or stopping.
  // Keep the last confirmed position only for this player and chapter. A
  // deliberate seek (including zero) or replay replaces it immediately.
  Duration _checkpoint = Duration.zero;
  int _generation = 0;
  int _seekGeneration = 0;
  ({NativePlayer player, Future<void> done})? _activeSeek;
  Completer<void>? _trackCancellation;
  static const _trackRetryAttempts = 3;
  static const _trackRetryDelay = Duration(milliseconds: 200);
  static const _trackRequestTimeout = Duration(seconds: 8);
  static const _trackRecoveryDelay = Duration(seconds: 30);
  Timer? _trackRecoveryTimer;
  Completer<void>? _trackRecoveryCancellation;
  bool _subtitlesRecoveryPending = false;
  bool _timeTrackRecoveryPending = false;
  Timer? _saveTimer;
  // 小米公平运行内存 KILL 广播的刷盘注销函数，见 reader_page.dart。
  VoidCallback? _unregisterFairMemoryFlush;
  bool _appActive = true;
  int? _visibilityResumeGeneration;
  Future<void> _visibilityPause = Future<void>.value();
  bool _loading = true;
  bool _playIntent = true;
  bool get _wantPlay => _playIntent;
  set _wantPlay(bool value) {
    _playIntent = value;
    if (!value) {
      _autoSpeechTimer?.cancel();
      if (_transcription.listening) _transcription.cancel();
      _transcription.cancelAutomatic();
    } else {
      _scheduleAutoSpeech();
    }
  }

  bool _completed = false;
  bool _advancing = false;
  bool _autoAdvance = true;
  String? _error;
  String _toneId = '0';
  String _requestedToneId = '0';
  String _excerpt = '';
  int _excerptGeneration = 0;
  double _rate = 1;
  double _bookVolume = 1;
  // Position ticks (~5Hz) rebuild progress/read-along listeners, not the page.
  final ValueNotifier<Duration> _position = ValueNotifier(Duration.zero);
  final ValueNotifier<double?> _seekPreview = ValueNotifier(null);
  Duration _duration = Duration.zero;
  List<AudioVoice> _voices = const [_defaultVoice];
  AudioVoice? _restoredLocalVoice;
  AudioExtras _extras = const AudioExtras();
  VoiceDiscoveryState _voiceDiscoveryState = VoiceDiscoveryState.loading;
  // A selected version's family is known before its decorations arrive.
  bool? _versionHasFixedTone;
  int _subtitleDelay = 0;
  SubtitleTrack _originalSubtitles = SubtitleTrack.empty;
  SubtitleTrack _displaySubtitles = SubtitleTrack.empty;
  SubtitleTrack get _subtitles => _displaySubtitles;
  set _subtitles(SubtitleTrack track) {
    _originalSubtitles = track;
    if (track.isEmpty || _subtitleDelay == 0) {
      _displaySubtitles = track;
      return;
    }
    int shifted(int time) {
      final ms = time + _subtitleDelay;
      return ms < 0 ? 0 : ms;
    }

    final cues = List<SubtitleCue>.unmodifiable(
      track.cues.map((cue) {
        final end = cue.endMs;
        return SubtitleCue(
          startMs: shifted(cue.startMs),
          text: cue.text,
          endMs: end == null ? null : shifted(end),
        );
      }),
    );
    _displaySubtitles = track is RecognizedTranscript
        ? RecognizedTranscript(cues)
        : SubtitleTrack(cues);
  }

  void _calibrate(int delay) {
    if (_closed) return;
    _update(() {
      _subtitleDelay = delay.clamp(-10000, 10000);
      _subtitles = _originalSubtitles;
    });
    _publishReadAlong();
    _publishListeningSession(playing: _player?.playing ?? false);
    unawaited(
      AudioPreferences.instance.saveBookPlayback(
        request.bookId,
        subtitleDelay: _subtitleDelay,
      ),
    );
  }

  final _transcription = OfflineTranscript();
  Timer? _autoSpeechTimer;
  bool _autoSpeechEligible = false;
  bool _transcriptComplete = false;

  /// 当前字幕轨是否由本地估算生成（服务端没有文稿时的兜底）。
  bool _subtitlesEstimated = false;
  ({int generation, CachedAudioChapter? recognize, bool serverAnswered})?
  _missingSubtitles;

  /// 听书 → 正文的同步映射（官方 AudioTimePoint）。驱动阅读页的朗读高亮。
  ///
  /// 没有映射时是空的，此时高亮退回字幕插值那套；两者都没有就不高亮——
  /// 猜一个位置比不高亮更糟。
  AudioTimeTrack _timeTrack = AudioTimeTrack.empty;

  /// 本章的时间点请求是否已经有终态（成功、明确空轨或有限重试耗尽）。
  ///
  /// 页面要区分「还在拉取」和「拉完了但没有时间轴」：前者不该闪烁地露出
  /// 入口，后者该把入口永久藏掉。空轨本身分不出这两种状态，所以单独记。
  bool _timeTrackReady = false;

  // Modal routes rebuild independently of the player page. See
  // .agents/notes/implemented/bug-fix/2026-09-16-cross-review-boundaries.md.
  final _readAlong = ValueNotifier<_ReadAlongSnapshot>((
    chapterTitle: '',
    track: SubtitleTrack.empty,
    position: Duration.zero,
    duration: Duration.zero,
    timeTrackReady: false,
    textItemId: '',
    novelItemId: '',
    novelChapterTitle: '',
  ));
  final _moreState = ValueNotifier<_MoreSnapshot>((
    loading: true,
    autoAdvance: true,
    sleepRemaining: null,
    sleepChoice: const SleepTimerChoice.off(),
    skipPoints: AudioSkipPoints.none,
  ));
  Timer? _sleepTimer;
  int _sleepRevision = 0;
  String? _pendingSleepBook;
  Timer? _outroNotice;
  int? _outroNoticeGeneration;
  int _manualSeekRevision = 0;
  int? _undoOutroEvent;
  StreamSubscription<dynamic>? _shake;
  double _fadeFactor = 1;
  Duration? _sleepRemaining;

  SleepTimerChoice _sleepChoice = const SleepTimerChoice.off();

  /// 跳过片头/片尾（按书，打开章节时读入）。
  AudioSkipPoints _skipPoints = AudioSkipPoints.none;
  final _repeats = AudioRepeatDetector();
  bool _smartSkip = false;
  AudioSkipPoints _detected = AudioSkipPoints.none;
  int? _detectedGeneration;
  int? _matchingGeneration;
  int? _introGeneration;
  ({int generation, Duration target})? _outroSeek;

  void _detectRepeats() {
    if (_subtitlesEstimated ||
        _originalSubtitles.isEmpty ||
        _duration <= Duration.zero ||
        _detectedGeneration == _generation ||
        _activeIndex != _index) {
      return;
    }
    _detectedGeneration = _generation;
    _detected = _repeats.observe(
      book: _bookId,
      tone: _toneId,
      id: _chapters[_index].itemId,
      index: _index,
      duration: _duration,
      track: _originalSubtitles,
    );
  }

  void _setSmartSkip(bool enabled) {
    _update(() => _smartSkip = enabled);
    if (enabled) _scheduleDownloadMatch();
    unawaited(
      AudioPreferences.instance.saveBookPlayback(
        request.bookId,
        smartSkip: enabled,
      ),
    );
  }

  /// 片尾跳过的重入闸：一次播放只允许触发一次完成。
  bool _skipOutroFired = false;

  /// 本章是否因为 NO_THIS_TONE 换过音色（决定错误文案是否带「已为你换用」）。
  bool _toneSwitchedForChapter = false;
  bool _inShelf = false;
  bool _switchingVersion = false;
  _NextAudioChapter? _nextAudio;
  bool _automaticTone = true;
  int? _automaticAdvanceGeneration;
  // Undo remains available after the first position ack ends automatic retries.
  int? _lastAdvanceGeneration;
  int? _advanceOrigin;
  int _pauseRevision = 0;

  void _trackAdvance(int generation, bool advance, bool retry) {
    // A source retry changes the player generation, not the logical turn.
    if (!retry) _advanceOrigin = advance ? generation - 1 : null;
    _lastAdvanceGeneration = _advanceOrigin == null ? null : generation;
  }

  int? _lateToneLookupGeneration;
  Timer? _sleepTimerTick;

  // Prefetch near the end so the age limit doesn't add a second request to
  // every long chapter. The remaining time accounts for playback speed.
  int _stalls = 0;
  Set<String> _toneAttempts = {};
  bool _onWifi = false;
  VoidCallback? _stopNetworkWatch;

  void _watchPreloadNetwork() {
    _stopNetworkWatch?.call();
    _stopNetworkWatch = null;
    _onWifi = false;
    _discardNextAudio();
    if (_closed ||
        !_options.preload ||
        !_options.wifiOnly ||
        request.sourceLoader != null) {
      return;
    }
    _stopNetworkWatch = watchWifiOnly((wifi) {
      if (_closed) return;
      _onWifi = wifi;
      if (!_onWifi) _discardNextAudio();
    });
  }

  static const _nextAudioFreshness = Duration(minutes: 5);

  void _discardNextAudio() {
    final next = _nextAudio;
    _nextAudio = null;
    if (next != null) unawaited(next.dispose());
  }

  void _setAutoAdvance(bool enabled) {
    _update(() => _autoAdvance = enabled);
    unawaited(
      AudioPreferences.instance.saveBookPlayback(
        request.bookId,
        autoAdvance: enabled,
      ),
    );
    if (enabled) {
      _syncListenClock();
    } else {
      _discardNextAudio();
    }
    _publishMoreState();
    unawaited(_persistProgress());
  }

  void _prefetchNextAudioChapter() {
    if (_closed ||
        !_options.preload ||
        (_options.wifiOnly && !_onWifi) ||
        (isIOSPlatform && !_appActive) ||
        request.sourceLoader != null ||
        !_autoAdvance ||
        _position.value < const Duration(seconds: 1) ||
        _sleepChoice.endOfChapter ||
        _index + 1 >= _chapters.length ||
        _nextAudio != null) {
      return;
    }
    if (_duration > Duration.zero &&
        (_duration - _position.value).inMilliseconds / _rate >
            _options.preloadLeadSeconds(_stalls) * 1000) {
      return;
    }
    final itemId = _chapters[_index + 1].itemId;
    final toneId = _automaticTone ? '0' : _requestedToneId;
    final next = _NextAudioChapter(itemId, toneId);
    _nextAudio = next;
    next.ready = _prepareNextAudio(next);
  }

  Future<AudioSource?> _prepareNextAudio(_NextAudioChapter next) async {
    try {
      final source = await _loadSourceWithRetry(
        next.itemId,
        next.toneId,
        prefetch: next,
        attempts: next.attempts,
      );
      if (next.cancelled) return null;
      next.receivedAt = DateTime.now();
      _validateAudioSource(source, next.itemId);
      // iOS 在后台新建 media_kit Player 会卡在音频输出初始化；预取可能在
      // 前台发起、等待音源时退到后台，所以建播放器前还要再确认一次。
      if (isIOSPlatform && !_appActive) {
        if (identical(_nextAudio, next)) {
          _nextAudio = null;
          await next.dispose();
        }
        return null;
      }
      final player = next.player =
          request.playerFactory?.call() ?? NativePlayer(audioOnly: true);
      await player.create(source.url, source.keyHex);
      if (player.lastError case final Object error) throw error;
      if (next.cancelled) {
        await next.dispose();
        return null;
      }
      return source;
    } catch (error) {
      if (!next.cancelled) {
        AppLog.w('audio', 'event=prefetch_failed ${_audioErrorDetails(error)}');
      }
      await next.dispose();
      return null;
    }
  }

  /// Resolves the listening-page decorations. See [AudioExtras].
  Future<AudioExtras> _loadExtras(ValueChanged<AudioToneSet>? onTones) {
    final loader = request.extrasLoader;
    if (loader != null) return loader(_bookId);
    if (request.sourceLoader != null ||
        request.voicesLoader != null ||
        request.playerFactory != null) {
      return Future.value(const AudioExtras());
    }
    return _defaultAudioExtras(_bookId, onTones: onTones);
  }

  /// Resolves 边听边读 subtitles. A book without generated speech text answers
  /// with an empty track; transient API failures still propagate to the retry
  /// owner here.
  Future<SubtitleTrack> _loadSubtitles(
    String itemId,
    String toneId, {
    Future<void>? cancel,
  }) {
    final loader = request.subtitleLoader;
    if (loader != null) return loader(itemId, toneId);
    if (request.sourceLoader != null || request.playerFactory != null) {
      return Future.value(SubtitleTrack.empty);
    }
    return ApiClient.instance.chapterTimeline(
      itemId,
      toneId: toneId,
      cancel: cancel,
      timeout: _trackRequestTimeout,
    );
  }

  /// Resolves the 听书 → 正文 mapping that drives listen-along highlighting.
  ///
  /// Same shape as [_loadSubtitles]: empty means the book has no generated
  /// timeline for this tone, while transient failures propagate.
  Future<AudioTimeTrack> _loadTimePoints(
    String itemId,
    String toneId, {
    Future<void>? cancel,
  }) {
    final loader = request.timePointLoader;
    if (loader != null) return loader(itemId, toneId);
    if (request.sourceLoader != null || request.playerFactory != null) {
      return Future.value(AudioTimeTrack.empty);
    }
    return ApiClient.instance.chapterTimePoints(
      _bookId,
      itemId,
      toneId: toneId,
      // 真人时间点先取 2；明确不支持或缺原著映射由 ApiClient 回落到 3，
      // 瞬态失败交给本控制器有限重试。
      reqType: _mode == 'narrator' ? 2 : 3,
      cancel: cancel,
      timeout: _trackRequestTimeout,
    );
  }

  bool _current(int generation, [NativePlayer? player]) =>
      !_closed &&
      generation == _generation &&
      (player == null || identical(player, _player));

  void _cancelTrackRequests() {
    _autoSpeechTimer?.cancel();
    _autoSpeechEligible = false;
    _transcriptComplete = false;
    _missingSubtitles = null;
    _transcription.cancel();
    _transcription.status.value = '';
    final cancellation = _trackCancellation;
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.complete();
    }
  }

  bool _isTransientTrackFailure(Object error) =>
      error is TimeoutException ||
      error is FormatException ||
      isTransientNetworkFailure(error);

  Future<void> _waitForTrackRetry(Future<void> cancel, int failedAttempt) =>
      Future.any<void>([
        Future<void>.delayed(_trackRetryDelay * (failedAttempt + 1)),
        cancel,
      ]);

  bool get _ready =>
      !_closed && !_loading && _error == null && (_player?.isCreated ?? false);

  final String _mediaOwner = NativePlayer.allocateRemoteOwner();

  void start() {
    WidgetsBinding.instance.addObserver(this);
    if (isLinuxDesktop) {
      DesktopSystemSession.instance.addListener(_systemSessionChanged);
    }
    // 小米公平运行内存：KILL 广播到达时刷一次听书进度，避免被杀丢进度。
    _unregisterFairMemoryFlush = FairMemoryService.instance
        .registerFlushHandler(_persistProgress);
    NativePlayer.setRemoteCommandHandler(
      owner: _mediaOwner,
      onSetting: (property, value) async {
        final player = _player;
        final generation = _generation;
        if (player == null) throw StateError('No player');
        if (property == 'Volume') {
          await player.setVolume(value);
        } else {
          await player.setRate(value);
        }
        if (!_current(generation, player)) throw StateError('Stale player');
        if (isMediaDesktop && property == 'Volume') {
          DesktopListeningVolume.select(value);
        }
        if (property == 'Rate') {
          _update(() => _rate = value);
          unawaited(
            AudioPreferences.instance.saveBookPlayback(
              request.bookId,
              rate: value,
            ),
          );
        }
        return value;
      },
      onSeek: (ms) => unawaited(_seekTo(Duration(milliseconds: ms))),
      onAction: _handleRemoteAction,
      onBecomingNoisy: _handleBecomingNoisy,
    );
    unawaited(AudioPreferences.instance.load());
    AudioPreferences.instance.backgroundPlayback.addListener(
      _preferencesChanged,
    );
    AudioPreferences.instance.defaultVoice.addListener(_defaultVoiceChanged);
    // A paused session has no progress ticks to update pending cover retries.
    if (isAndroidPlatform) {
      BookCoverPreferences.instance.addListener(_coverPreferencesChanged);
    }
    _history = AudioHistory(request.historyStore ?? LibraryStore.instance);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appActive = playbackAppIsActive(lifecycle);
    _bookId = request.bookId;
    _title = request.title;
    _cover = request.cover;
    _sourceChapters = List.unmodifiable(request.chapters);
    _chapters = _sourceChapters;
    _index = _chapters.isEmpty
        ? 0
        : request.startIndex.clamp(0, _chapters.length - 1);
    _resolvedInitialTone = request.initialToneId;
    _resolvedStartPosition = request.startPosition;
    _resolvedStartParagraph = request.startParagraph;
    _resolvedStartFraction = request.startFraction;
    unawaited(_startResolved());
    // 跳过片头/片尾按书存：这里预热一次，绝不放进开章关键路径——
    // 读盘一旦挂住，_loading 会一直为真，转圈动画会让页面永远不收敛。
    unawaited(AudioPreferences.instance.ensureSkipPoints(_bookId));
  }

  int get _canonicalIndex => _chapters.isEmpty || _sourceChapters.isEmpty
      ? 0
      : ReaderChapterOrder.instance.indexOfChapter(
          _sourceChapters,
          _chapters[_index].itemId,
        );

  int? _nullableChapterIndex(String chapterId) {
    final matched = _chapters.indexWhere(
      (chapter) => chapter.itemId == chapterId,
    );
    return matched < 0 ? null : matched;
  }

  Future<void> _startOrdered([Future<Map<String, dynamic>?>? history]) async {
    try {
      // Use the same snapshot for source choice, settings and resume, scoped
      // to this startup only. A fallback to another book takes a new snapshot.
      history ??= _history.load(_bookId).catchError((Object _) => null);
      _settingsReady = _prepareSettings(
        history,
        forceToneId: _resolvedInitialTone,
      );
      if (_chapters.isEmpty) {
        _update(() => _loading = false);
        return;
      }
      await ReaderChapterOrder.instance.load();
      if (_closed) return;
      final chapterId = _chapters[_index].itemId;
      _chapters = ReaderChapterOrder.instance.chapters(
        _bookId,
        _sourceChapters,
      );
      _index = ReaderChapterOrder.instance.indexOfChapter(
        _chapters,
        chapterId,
        fallback: _index,
      );
      _bindChapterOrder();
      await _openChapter(
        _index,
        restoreHistory:
            request.resumeSession &&
            request.startPosition == null &&
            request.startParagraph == null &&
            request.startFraction == null,
        autoplay: request.autoplay,
        initialHistory: history,
        position: _resolvedStartPosition,
        paragraph: _resolvedStartParagraph,
        fraction: _resolvedStartFraction,
        resolvedSource: _resolvedStartSource,
      );
    } catch (error) {
      if (!_closed) _fail(error, _generation);
    }
  }

  void _bindChapterOrder() {
    _unsubscribeOrder?.call();
    _unsubscribeOrder = ReaderChapterOrder.instance.subscribe(
      _bookId,
      _orderChanged,
    );
  }

  Future<void> _orderChanged() async {
    if (_closed || _chapters.isEmpty) return;
    final chapterId = _chapters[_index].itemId;
    final activeId = _activeIndex == null
        ? null
        : _chapters[_activeIndex!].itemId;
    _discardNextAudio();
    _update(() {
      _chapters = ReaderChapterOrder.instance.chapters(
        _bookId,
        _sourceChapters,
      );
      _index = ReaderChapterOrder.instance.indexOfChapter(
        _chapters,
        chapterId,
        fallback: _index,
      );
      _activeIndex = activeId == null ? null : _nullableChapterIndex(activeId);
    });
    // The current player's source is identity based; keeping it alive preserves
    // its exact time and playing state. Only the pending neighbour is discarded.
    _publishReadAlong();
    _publishListeningSession(playing: _player?.playing ?? false);
    _syncForeground();
    await _persistProgress();
    _syncListenClock();
  }

  Future<void> _prepareSettings(
    Future<Map<String, dynamic>?> history, {
    String? forceToneId,
    bool initializeFromHistory = true,
  }) async {
    final generation = ++_settingsGeneration;
    await AudioPreferences.instance.load();
    final voices = () async {
      try {
        return await (request.voicesLoader?.call() ??
                ApiClient.instance.audioVoices(_bookId))
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        return <AudioVoice>[_defaultVoice];
      }
    }();
    final extras = _loadExtrasSafely((tones) {
      if (_closed || generation != _settingsGeneration || tones.isEmpty) return;
      _applyExtras(
        AudioExtras(
          tones: tones,
          related: _extras.related,
          detail: _extras.detail,
        ),
      );
    });
    AudioExtras? readyExtras;
    unawaited(extras.then((value) => readyExtras = value));
    final saved = await history;
    await _options.load(request.bookId);
    if (_closed) return;
    _watchPreloadNetwork();
    final bookSettings = await AudioPreferences.instance.bookPlayback(
      request.bookId,
    );
    // The source was already validated. Late discovery can supply labels
    // without changing the chosen tone or delaying playback.
    final resolvedSource = _resolvedStartSource != null;
    final available = resolvedSource ? const <AudioVoice>[] : await voices;
    if (_closed || generation != _settingsGeneration) return;
    Map<String, AudioVoice> indexVoices(List<AudioVoice> voices) => {
      '0': _defaultVoice,
      for (final voice in voices)
        if (voice.id.trim().isNotEmpty && voice.label.trim().isNotEmpty)
          voice.id: voice,
    };
    final byId = indexVoices(available);
    final savedTone = saved?['requestedToneId'] ?? saved?['toneId'];
    final savedRate = saved?['rate'];
    final initialTone = _resolvedInitialTone?.trim();
    // Downloaded audio proves the saved voice is playable even when voice
    // discovery is offline. Otherwise give decorations a bounded chance to
    // resolve it before falling back to the default voice.
    var savedToneDownloaded = false;
    AudioExtras? resolved;
    if ((initialTone == null || initialTone.isEmpty) &&
        savedTone is String &&
        savedTone.trim().isNotEmpty &&
        !byId.containsKey(savedTone)) {
      if (initializeFromHistory && _chapters.isNotEmpty) {
        savedToneDownloaded =
            await _localSource(
              _chapters[_index].itemId,
              savedTone,
              bookId: _bookId,
            ) !=
            null;
        if (_closed || generation != _settingsGeneration) return;
        if (savedToneDownloaded) {
          byId[savedTone] = AudioVoice(id: savedTone, label: '已保存音色');
        }
      }
      if (!savedToneDownloaded) {
        try {
          resolved = await extras.timeout(const Duration(seconds: 3));
        } catch (_) {
          resolved = null;
        }
        if (_closed || generation != _settingsGeneration) return;
        if (resolved != null) _mergeToneVoices(resolved, byId);
      }
    }
    // Voice metadata that is already available can guide the first chapter.
    // A slow decorations request must not delay a playable default source.
    if (resolved == null && readyExtras != null) {
      resolved = readyExtras;
      _mergeToneVoices(resolved!, byId);
    }
    _update(() {
      final selectedExtras = resolved;
      if (selectedExtras != null) {
        _versionHasFixedTone ??= selectedExtras.tones.hasFixedTone;
        _workId = selectedExtras.tones.relatedNovel?.id ?? _workId;
        _extras = selectedExtras;
      }
      _voices = List.unmodifiable(byId.values);
      _restoredLocalVoice = savedToneDownloaded ? byId[savedTone] : null;
      if (initializeFromHistory) {
        _rate = AudioPreferences.instance.defaultRate.value;
        if (savedTone is String && byId.containsKey(savedTone)) {
          _automaticTone = saved?['automaticTone'] == true || savedTone == '0';
          _toneId = _requestedToneId = savedTone;
        }
        if (initialTone != null && initialTone.isNotEmpty) {
          _toneId = _requestedToneId = initialTone;
          _automaticTone = initialTone == '0';
        }
        if (savedRate is num && isSupportedRate(savedRate.toDouble())) {
          _rate = savedRate.toDouble();
        }
        _rate = bookSettings.rate ?? _rate;
        _bookVolume = bookSettings.volume;
        _subtitleDelay = bookSettings.subtitleDelay;
        _smartSkip = bookSettings.smartSkip;
        final initialRate = request.initialRate;
        if (initialRate != null && isSupportedRate(initialRate)) {
          _rate = initialRate;
        }
      }
      if (forceToneId != null && forceToneId.isNotEmpty) {
        _toneId = _requestedToneId = forceToneId;
        _automaticTone = forceToneId == '0';
      }
      if (bookSettings.autoAdvance ?? saved?['autoAdvance']
          case final bool enabled) {
        _autoAdvance = enabled;
      }
      // 是否已在书架以本地收藏库为准；收藏库不可用时退回历史里的旧字段，
      // 以免没有 Hive 的环境丢掉标记。
      _inShelf = _resolveShelf(saved);
    });
    _publishMoreState();
    if (resolvedSource) {
      unawaited(
        voices.then((available) {
          if (_closed || generation != _settingsGeneration) return;
          final labels = indexVoices(available);
          _mergeToneVoices(_extras, labels);
          _update(() => _voices = List.unmodifiable(labels.values));
          _publishMoreState();
        }),
      );
    }
    unawaited(_publishExtras(extras, generation));
  }

  Future<AudioExtras> _loadExtrasSafely([
    ValueChanged<AudioToneSet>? onTones,
  ]) async {
    final generation = _settingsGeneration;
    _update(() => _voiceDiscoveryState = VoiceDiscoveryState.loading);
    try {
      final loaded = await _loadExtras(
        onTones,
      ).timeout(const Duration(seconds: 10));
      if (!_closed && generation == _settingsGeneration) {
        _update(() => _voiceDiscoveryState = VoiceDiscoveryState.ready);
      }
      return loaded;
    } catch (_) {
      if (!_closed && generation == _settingsGeneration) {
        _update(() => _voiceDiscoveryState = VoiceDiscoveryState.failed);
      }
      return const AudioExtras();
    }
  }

  Future<void> _retryVoiceDiscovery() async {
    if (_closed || _voiceDiscoveryState == VoiceDiscoveryState.loading) return;
    final generation = _settingsGeneration;
    await _publishExtras(_loadExtrasSafely(), generation);
  }

  /// Mirrors the upstream tone list as-is: same names, same order. Two
  /// different tones may share a display name (the official panel shows them
  /// as two cards distinguished by their description); the ids stay distinct.
  List<AudioTone> _uniqueTones(List<AudioTone> tones) {
    final seen = <String>{};
    final out = <AudioTone>[];
    for (final tone in tones) {
      if (!seen.add('${tone.id}\u0000${tone.title}')) continue;
      out.add(tone);
    }
    return out;
  }

  void _mergeToneVoices(AudioExtras loaded, Map<String, AudioVoice> byId) {
    // Real tone names beat the CSV fallback's placeholder labels. 真人讲书
    // narrators only arrive here; their ids were resolved exactly by
    // AudioToneSet.fromPayload, which drops any unresolved narrator.
    // A successful refresh may replace a previously populated tone set with
    // an empty one. Remove narrator book ids from the voice fallback before
    // merging the new intelligent tones so an abook_id can never be offered
    // as an ordinary tone after that replacement.
    final narratorIds = <String>{
      for (final tone in _extras.tones.narratorTones) tone.id.trim(),
      for (final tone in loaded.tones.narratorTones) tone.id.trim(),
    }..removeWhere((id) => id.isEmpty);
    byId.removeWhere((id, _) => narratorIds.contains(id));
    final tones = _uniqueTones([...loaded.tones.ttsTones]);
    final labels = <String, String>{
      for (final voice in byId.values) voice.label: voice.id,
    };
    for (final tone in tones) {
      final id = tone.id.trim();
      final title = tone.title.trim();
      if (id.isEmpty || title.isEmpty) continue;
      var label = title;
      if (labels.containsKey(label) && labels[label] != id) {
        label = '$title（$id）';
        var bump = 2;
        while (labels.containsKey(label) && labels[label] != id) {
          label = '$title（$id·${bump++})';
        }
      }
      labels[label] = id;
      byId[id] = AudioVoice(id: id, label: label);
    }
  }

  Future<void> _publishExtras(
    Future<AudioExtras> extras, [
    int? generation,
  ]) async {
    AudioExtras loaded;
    try {
      loaded = await extras;
    } catch (_) {
      loaded = const AudioExtras();
    }
    if (_closed) return;
    if (generation != null && generation != _settingsGeneration) return;
    // Discovery errors cannot prove a source is absent. Keep every known
    // decoration and voice until a successful response replaces it.
    if (_voiceDiscoveryState == VoiceDiscoveryState.failed) return;
    _applyExtras(
      AudioExtras(
        tones: loaded.tones,
        related: loaded.related,
        detail: loaded.detail,
      ),
    );
  }

  List<String> get _preferredToneIds => _hasFixedTone
      ? const []
      : _extras.tones
            .listeningTones(AudioPreferences.instance.defaultVoice.value)
            .map((tone) => tone.id.trim())
            .where(_selectableTone)
            .toList(growable: false);

  void _defaultVoiceChanged() {
    if (_closed || !_automaticTone) return;
    _discardNextAudio();
    _syncListenClock();
  }

  void _applyExtras(AudioExtras loaded) {
    final previous = _preferredToneIds;
    final byId = <String, AudioVoice>{
      for (final voice in _voices) voice.id: voice,
    };
    _mergeToneVoices(loaded, byId);
    _update(() {
      _versionHasFixedTone ??= loaded.tones.hasFixedTone;
      _workId ??= loaded.tones.relatedNovel?.id;
      _extras = loaded;
      _voices = List.unmodifiable(byId.values);
    });
    if (!listEquals(previous, _preferredToneIds)) {
      _discardNextAudio();
      _syncListenClock();
    }
  }

  Future<void> _applyLateAutomaticTone(NativePlayer player) async {
    final generation = _generation;
    final preferred = _preferredToneIds;
    if (_lateToneLookupGeneration != generation ||
        !_automaticTone ||
        !_appActive ||
        !_wantPlay ||
        _loading ||
        _completed ||
        _activeIndex != _index ||
        !player.playing ||
        preferred.isEmpty) {
      return;
    }
    _lateToneLookupGeneration = null;
    // Already on the best preferred tone (the first one); nothing to change.
    if (_toneId == preferred.first) return;

    final index = _index;
    final itemId = _chapters[index].itemId;
    try {
      final source = await _loadSourceWithRetry(itemId, '0');
      if (!_current(generation, player) ||
          !_automaticTone ||
          !_appActive ||
          !_wantPlay ||
          _completed) {
        return;
      }
      // Resolve first: a preferred tone may have fallen back to the second
      // preferred id (or to automatic 0), so only replace the current audio
      // when the lookup actually resolved to a different preferred voice.
      if (source.toneId == _toneId ||
          !_preferredToneIds.contains(source.toneId)) {
        return;
      }
      _validateAudioSource(source, itemId);
      await _openChapter(
        _chapters.indexWhere((chapter) => chapter.itemId == itemId),
        position: _resumePosition,
        resolvedSource: source,
      );
    } catch (_) {
      // A failed source lookup leaves the current chapter playing; keep the
      // late marker armed so a later clock sync can retry.
      if (_current(generation, player) &&
          _automaticTone &&
          _appActive &&
          _wantPlay &&
          !_completed &&
          _activeIndex == _index &&
          _preferredToneIds.isNotEmpty) {
        _lateToneLookupGeneration = generation;
      }
    }
  }

  void _coverPreferencesChanged() {
    if (_player != null && _cover.isNotEmpty) _syncForeground();
  }

  void _syncForeground({bool seeked = false}) {
    if (_closed || _index < 0 || _index >= _chapters.length) return;
    if (!isLinuxDesktop &&
        !AudioPreferences.instance.backgroundPlayback.value &&
        (!isIOSPlatform || !_appActive)) {
      unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
      return;
    }
    final player = _player;
    final isPlaying =
        (player?.playing ?? false) && _wantPlay && !_completed && !_loading;
    unawaited(
      NativePlayer.startListenForeground(
        owner: _mediaOwner,
        seeked: seeked,
        linuxPlayerId: player?.playerId,
        linuxVolumeFallback: DesktopListeningVolume.level.value,
        title: _title,
        episode: _chapters[_index].title,
        chapterId: _chapters[_index].itemId,
        // 通知大图 / 媒体卡封面用的是当前书籍封面，不是应用图标。
        coverUrl: _cover,
        isBookCover: true,
        playing: isPlaying,
        playWhenReady:
            _wantPlay &&
            (_advancing || (!_completed && (player?.playWhenReady ?? false))),
        seekEnabled: !_advancing,
        hasPrev: _index > 0,
        hasNext: _index < _chapters.length - 1,
        // 位置 + 倍速交给系统外推，媒体卡片的进度条才会动；总时长是两侧时间的来源。
        positionMs: _resumePosition.inMilliseconds,
        durationMs: _duration.inMilliseconds,
        speed: _rate,
      ),
    );
  }

  void _handleRemoteAction(String action) {
    if (_closed) return;
    if (_advancing &&
        (action == 'playPause' ||
            action == 'play' ||
            action == 'interruptionResume')) {
      if (action == 'playPause' && _wantPlay) {
        unawaited(_pauseForOtherMedia());
      } else {
        _update(() => _wantPlay = true);
        _syncForeground();
      }
      return;
    }
    switch (action) {
      case 'interruptionResume':
      case 'play':
        if (!_wantPlay) unawaited(_togglePlayback());
      case 'interruptionPause':
        unawaited(_pauseForOtherMedia(forInterruption: true));
      case 'pause':
        unawaited(_pauseForOtherMedia());
      case 'playPause':
        unawaited(_togglePlayback());
      case 'prev':
        unawaited(_switchChapter(_index - 1));
      case 'next':
        unawaited(_switchChapter(_index + 1));
      case 'stop':
        if (onStop case final stop?) {
          stop();
        } else {
          unawaited(close());
        }
    }
  }

  void _handleBecomingNoisy() {
    unawaited(_pauseForOtherMedia());
  }

  Future<void> _pauseForOtherMedia({bool forInterruption = false}) async {
    if (!forInterruption) IosAudioSession.cancelInterruption(_mediaOwner);
    _visibilityResumeGeneration = null;
    if (_closed) return;
    _cancelTrackRecovery(this);
    ++_pauseRevision;
    final wasWanted = _wantPlay;
    _update(() => _wantPlay = false);
    _stagedSelection?.paused();
    final candidate = _stagedSelection?.player;
    if (candidate != null &&
        !identical(candidate, _player) &&
        candidate.isCreated) {
      await candidate.pause();
    }
    if (!wasWanted) return;
    _listenTime.stop();
    final player = _player;
    if (player != null && player.isCreated) {
      await _pause(player, _generation, forInterruption: forInterruption);
    }
    _syncForeground();
  }

  void _preferencesChanged() {
    if (_closed) return;
    if (!_appActive && !AudioPreferences.instance.backgroundPlayback.value) {
      unawaited(_pauseForOtherMedia());
    }
    _syncForeground();
  }

  void _systemSessionChanged() =>
      didChangeAppLifecycleState(DesktopSystemSession.instance.lifecycle);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_closed) return;
    _appActive = playbackAppIsActive(state);
    _syncShake(this);
    if (!_appActive) {
      _autoSpeechTimer?.cancel();
      _transcription.cancel();
    } else {
      _scheduleAutoSpeech();
    }
    if (isLinuxDesktop && state == AppLifecycleState.detached) {
      _visibilityResumeGeneration = null;
      unawaited(close());
      return;
    }
    if (isLinuxDesktop &&
        !DesktopSystemSession.instance.suspended &&
        (_appActive || AudioPreferences.instance.backgroundPlayback.value)) {
      unawaited(_resumeAfterVisibility());
    }
    if (!_appActive) {
      // 切换到后台或锁屏时立即持久化当前进度，防止后续被系统杀后台导致进度丢失。
      unawaited(_persistProgress());
      // 若后台听书开关关闭，切后台自动暂停播放并移除前台通知。
      if (!AudioPreferences.instance.backgroundPlayback.value ||
          (isLinuxDesktop && DesktopSystemSession.instance.suspended)) {
        if (_wantPlay) {
          final resume = isLinuxDesktop;
          _visibilityPause = _pauseForOtherMedia();
          if (resume) _visibilityResumeGeneration = _generation;
          unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
        }
      }
    }
    _syncListenClock();
    if (!_closed) _update(() {});
  }

  Future<void> _resumeAfterVisibility() async {
    final generation = _visibilityResumeGeneration;
    if (generation == null) return;
    await _visibilityPause;
    if (_closed ||
        (!_appActive && !AudioPreferences.instance.backgroundPlayback.value) ||
        !NativePlayer.ownsRemoteOwner(_mediaOwner) ||
        DesktopSystemSession.instance.suspended ||
        _generation != generation ||
        _visibilityResumeGeneration != generation) {
      return;
    }
    _visibilityResumeGeneration = null;
    _update(() => _wantPlay = true);
    final player = _player;
    if (_ready && player != null) await _play(player, generation);
  }

  /// 换到 [target] 章；后台时不能走 `_openChapter`。
  ///
  /// `_openChapter` 会先 `await` 旧播放器释放再新建 mpv，而 iOS 在后台不允许
  /// 新建播放器（音频输出初始化直接挂住），音频一停进程就被挂起，换章永远走
  /// 不完、锁屏卡片也被系统收回。后台改为复用当前播放器 [NativePlayer.reopen]。
  Future<void> _chapterSwitches = Future<void>.value();

  Future<void> _switchChapter(
    int target, {
    int? expectedGeneration,
    bool automatic = false,
    bool refreshSource = false,
  }) {
    if (_closed || target < 0 || target >= _chapters.length) {
      return Future<void>.value();
    }
    final chapterId = _chapters[target].itemId;
    final operation = _chapterSwitches.then((_) async {
      if (expectedGeneration != null && !_current(expectedGeneration)) return;
      await _switchChapterNow(
        _chapters.indexWhere((chapter) => chapter.itemId == chapterId),
        automatic: automatic,
        refreshSource: refreshSource,
      );
    });
    _chapterSwitches = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _switchChapterNow(
    int target, {
    bool automatic = false,
    bool refreshSource = false,
  }) async {
    if (_closed || target < 0 || target >= _chapters.length) return;
    if (target == _index && !refreshSource) return;
    final chapterId = _chapters[target].itemId;
    final player = _player;
    if (!isIOSPlatform || _appActive || player == null || !player.isCreated) {
      await _openChapter(
        target,
        automaticAdvance: automatic,
        automaticRetry: refreshSource,
        autoplay: refreshSource ? _wantPlay : true,
        refreshSource: refreshSource,
      );
      return;
    }
    if (!IosAudioSession.owns(_mediaOwner)) return;
    if (!automatic && !refreshSource) {
      IosAudioSession.cancelInterruption(_mediaOwner);
      _update(() {
        _wantPlay =
            _appActive || AudioPreferences.instance.backgroundPlayback.value;
      });
    }
    final window = await IosAudioSession.beginBackgroundWindow(
      owner: _mediaOwner,
    );
    try {
      if (_closed ||
          !identical(player, _player) ||
          !IosAudioSession.owns(_mediaOwner)) {
        return;
      }
      await _advanceInBackground(
        _chapters.indexWhere((chapter) => chapter.itemId == chapterId),
        automaticAdvance: automatic,
        refreshSource: refreshSource,
      );
    } finally {
      await IosAudioSession.endBackgroundWindow(window);
    }
  }

  /// 后台复用同一播放器换章（配合 [IosAudioSession.beginBackgroundWindow]）。
  Future<void> _advanceInBackground(
    int target, {
    bool automaticAdvance = false,
    bool refreshSource = false,
  }) async {
    if (_closed || target < 0 || target >= _chapters.length) return;
    final chapterId = _chapters[target].itemId;
    final player = _player;
    if (player == null || !player.isCreated) {
      await _openChapter(
        target,
        automaticAdvance: automaticAdvance,
        autoplay: refreshSource ? _wantPlay : true,
        refreshSource: refreshSource,
      );
      return;
    }
    _discardNextAudio();
    final generation = ++_generation;
    _automaticAdvanceGeneration = automaticAdvance ? generation : null;
    _trackAdvance(generation, automaticAdvance, refreshSource);
    _resetTrackRecovery(this);
    _cancelTrackRequests();
    final trackCancellation = Completer<void>();
    _trackCancellation = trackCancellation;
    final trackCancelled = trackCancellation.future;
    ++_seekGeneration;
    _saveTimer?.cancel();
    _listenTime.stop();
    unawaited(_persistProgress());
    final subscriptions = List.of(_subscriptions);
    _subscriptions.clear();
    await Future.wait([for (final sub in subscriptions) sub.cancel()]);
    if (!_current(generation, player)) return;
    _update(() {
      _index = ReaderChapterOrder.instance.indexOfChapter(
        _chapters,
        chapterId,
        fallback: _index,
      );
      _loading = true;
      _advancing = true;
      _error = null;
      _completed = false;
      _position.value = Duration.zero;
      _duration = Duration.zero;
      _seekPreview.value = null;
      _subtitles = SubtitleTrack.empty;
      _subtitlesEstimated = false;
      _timeTrack = AudioTimeTrack.empty;
      _timeTrackReady = false;
      _skipOutroFired = false;
      _toneSwitchedForChapter = false;
    });
    _syncForeground();
    _publishReadAlong();
    _publishMoreState();
    try {
      final itemId = chapterId;
      final lookupTone = _automaticTone ? '0' : _requestedToneId;
      if (!refreshSource) _toneAttempts = {};
      final source = await _loadSourceWithRetry(
        itemId,
        lookupTone,
        refresh: refreshSource,
        attempts: _toneAttempts,
      );
      if (!_current(generation, player)) return;
      _validateAudioSource(source, itemId);
      _toneAttempts.add(source.toneId);
      _stalls = 0;
      _toneSwitchedForChapter =
          lookupTone != '0' && source.toneId != lookupTone;
      // From this point the reused decoder no longer describes the old
      // chapter. Its reset must not overwrite the checkpoint just saved.
      _activeIndex = null;
      _hasPlayed = false;
      _checkpoint = Duration.zero;
      await player.reopen(source.url, source.keyHex);
      if (!_current(generation, player)) return;
      if (player.lastError case final Object error) throw error;
      _subscribe(player, generation);
      await player.setRate(_rate);
      if (!_current(generation, player)) return;
      final duration = player.duration > Duration.zero
          ? player.duration
          : (source.duration ?? Duration.zero);
      _skipPoints = AudioSkipPoints(
        introSeconds: AudioPreferences.instance.skipIntroSeconds(_bookId),
        outroSeconds: AudioPreferences.instance.skipOutroSeconds(_bookId),
      );
      final intro = _skipPoints.introSeek(duration);
      _introGeneration = intro == null && !refreshSource ? generation : null;
      if (intro != null) {
        await player.seek(intro);
        if (!_current(generation, player)) return;
        _notifySkip(Duration.zero, intro);
      }
      _update(() {
        _activeIndex = _nullableChapterIndex(chapterId);
        _toneId = source.toneId;
        _duration = duration;
        _position.value = _boundedPosition(player.position, duration);
        _checkpoint = _position.value;
        _advancing = false;
        _loading = false;
      });
      _publishReadAlong();
      _publishMoreState();
      _scheduleDownloadMatch();
      unawaited(_loadExcerpt(itemId));
      unawaited(
        _refreshSubtitles(generation, itemId, source.toneId, trackCancelled),
      );
      unawaited(
        _refreshTimePoints(generation, itemId, source.toneId, trackCancelled),
      );
      if (_wantPlay) await _play(player, generation);
      if (!_current(generation, player)) return;
      _syncForeground();
      _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!player.playing) return;
        unawaited(_persistProgress());
        _syncForeground();
      });
      _syncListenClock();
    } catch (error) {
      if (_current(generation, player)) _fail(error, generation);
    }
  }

  Future<void> _openChapter(
    int index, {
    bool restoreHistory = false,
    Future<Map<String, dynamic>?>? initialHistory,
    Duration? position,
    ({int? paraIndex, int ordinal})? paragraph,
    double? fraction,
    String? textChapterId,
    String? toneId,
    bool autoplay = true,
    bool? completed,
    bool persistCurrent = true,
    bool refreshSource = false,
    bool automaticAdvance = false,
    bool automaticRetry = false,
    bool skipIntro = true,
    bool replayOutro = false,
    AudioSource? resolvedSource,
  }) async {
    final generationBeforeCancel = _generation;
    await _cancelSourceSelection();
    if ((automaticAdvance || automaticRetry) &&
        generationBeforeCancel != _generation) {
      return;
    }
    if (!automaticAdvance && !automaticRetry) {
      IosAudioSession.cancelInterruption(_mediaOwner);
    }
    if (_closed || index < 0 || index >= _chapters.length) return;
    final chapterId = _chapters[index].itemId;
    _resetTrackRecovery(this);
    _pausedAt = null;
    final generation = ++_generation;
    if (!skipIntro && position != null) {
      _outroSeek = (generation: generation, target: position);
    }
    _automaticAdvanceGeneration = automaticAdvance ? generation : null;
    _trackAdvance(generation, automaticAdvance, refreshSource);
    _cancelTrackRequests();
    final trackCancellation = Completer<void>();
    _trackCancellation = trackCancellation;
    final trackCancelled = trackCancellation.future;
    ++_seekGeneration;
    _saveTimer?.cancel();
    _listenTime.stop();
    if (persistCurrent) unawaited(_persistProgress());
    // At a native end-of-stream there is no audio left to silence. A warmed
    // Android player can take over while the completed player is released.
    // Manual skips and skip-outro still need the normal pause/release barrier.
    final ended =
        automaticAdvance &&
        isAndroidPlatform &&
        !_skipOutroFired &&
        _player?.completed == true;
    final released = _releasePlayer(
      ended: ended,
      preserveMediaIntent:
          isIOSPlatform && (automaticAdvance || automaticRetry),
    );
    _update(() {
      _index = index;
      _loading = true;
      _error = null;
      _completed = false;
      _position.value = position ?? Duration.zero;
      _duration = Duration.zero;
      _seekPreview.value = null;
      _subtitles = SubtitleTrack.empty;
      _subtitlesEstimated = false;
      _timeTrack = AudioTimeTrack.empty;
      _timeTrackReady = false;
      // 自动换章及失败重试期间，以最新的锁屏/耳机操作为准。
      _advancing =
          (isAndroidPlatform || isIOSPlatform) &&
          (automaticAdvance || automaticRetry);
      _wantPlay =
          (_advancing ? _wantPlay : autoplay) &&
          (_appActive || AudioPreferences.instance.backgroundPlayback.value);
    });
    if (_advancing && isIOSPlatform) _syncForeground();
    _publishReadAlong();
    _publishMoreState();
    unawaited(_loadExcerpt(chapterId));
    NativePlayer? candidate;
    _NextAudioChapter? claimed;
    try {
      await _settingsReady;
      if (!_current(generation)) return;
      if (toneId != null) {
        _toneId = _requestedToneId = toneId;
        _automaticTone = toneId == '0';
      }
      _skipOutroFired = replayOutro;
      _toneSwitchedForChapter = false;
      Map<String, dynamic>? saved;
      if (restoreHistory) {
        try {
          saved = await (initialHistory ?? _history.load(_bookId));
        } catch (_) {
          // Listening can still start when local storage is unavailable.
        }
      }
      if (!_current(generation)) return;
      final savedIndex = resumeAudioChapterIndex(saved, _chapters);
      final sameChapter =
          savedIndex != null &&
          _chapters[savedIndex].itemId == chapterId &&
          (request.sourceLoaderToneId == null ||
              saved?['toneId'] == request.sourceLoaderToneId);
      final previous = sameChapter
          ? _savedDuration(saved?['position'])
          : Duration.zero;
      final resume =
          position ??
          (saved?['completed'] == true ||
                  paragraph != null ||
                  fraction != null ||
                  automaticRetry
              ? previous
              : _options.resume(
                  previous,
                  saved?['time'] is int ? saved!['time'] as int : null,
                  SubtitleTrack.empty,
                ));
      final savedDuration = sameChapter
          ? _savedDuration(saved?['duration'])
          : Duration.zero;
      // A start position handed in from outside is a deliberate new start, not
      // a resume: a chapter saved as "played to the end" must not turn it into
      // a replay-from-zero on the next play tap, nor skip to the next chapter.
      final wasCompleted =
          completed ??
          (position == null && sameChapter && saved?['completed'] == true);
      final itemId = chapterId;
      final lookupTone = _automaticTone ? '0' : _requestedToneId;
      if (lookupTone == '0' && !_hasFixedTone && _preferredToneIds.isEmpty) {
        _lateToneLookupGeneration = generation;
      }
      final next = _nextAudio;
      if (resolvedSource == null &&
          !refreshSource &&
          next != null &&
          next.itemId == itemId &&
          next.toneId == lookupTone &&
          next.isFresh) {
        claimed = next;
        _nextAudio = null;
      } else if (resolvedSource == null) {
        _discardNextAudio();
      }
      final prepared = await claimed?.ready;
      if (!_current(generation)) return;
      final warmedPlayer = claimed?.player;
      if (!refreshSource) _toneAttempts = {...?claimed?.attempts};
      final reuse =
          prepared != null &&
          warmedPlayer != null &&
          warmedPlayer.lastError == null &&
          claimed!.isFresh;
      if (!reuse) {
        await claimed?.dispose();
        claimed = null;
      }
      final source =
          resolvedSource ??
          (reuse
              ? prepared
              : await _loadSourceWithRetry(
                  itemId,
                  lookupTone,
                  refresh: refreshSource,
                  attempts: _toneAttempts,
                ));
      _validateAudioSource(source, itemId);
      if (!_current(generation)) return;
      _toneAttempts.add(source.toneId);
      _stalls = 0;
      _toneSwitchedForChapter =
          lookupTone != '0' && source.toneId != lookupTone;
      if (!reuse || !ended) await released;
      if (!_current(generation)) return;
      final player = candidate = reuse
          ? warmedPlayer
          : request.playerFactory?.call() ?? NativePlayer(audioOnly: true);
      if (reuse) claimed = null;
      player.iosMediaOwner = _mediaOwner;
      _player = player;
      if (!reuse) {
        // Media3 can prepare the correct range directly. Other backends and
        // unresolved paragraph anchors still use the normal seek below.
        final initial =
            isAndroidPlatform &&
                paragraph == null &&
                fraction == null &&
                !wasCompleted &&
                resume > Duration.zero
            ? _boundedPosition(
                resume,
                source.duration ?? Duration.zero,
              ).inMilliseconds
            : null;
        await player.create(source.url, source.keyHex, startMs: initial);
      }
      if (!_current(generation, player)) {
        await player.dispose();
        return;
      }
      if (player.lastError case final Object error) throw error;
      _subscribe(player, generation);
      await player.setRate(_rate);
      if (!_current(generation, player)) return;
      final duration = player.duration > Duration.zero
          ? player.duration
          : (source.duration ?? Duration.zero) > Duration.zero
          ? source.duration!
          : savedDuration;
      // 跳过片头只对「从头开始」生效：带进来的 resume 位置是用户的真实进度，
      // 不能再被片头跳点覆盖。这里同步读缓存，不 await 读盘。
      _skipPoints = AudioSkipPoints(
        introSeconds: AudioPreferences.instance.skipIntroSeconds(_bookId),
        outroSeconds: AudioPreferences.instance.skipOutroSeconds(_bookId),
      );
      final rewoundToStart =
          position == null &&
          previous > Duration.zero &&
          resume == Duration.zero;
      final introSeek = skipIntro && !rewoundToStart && resume <= Duration.zero
          ? _skipPoints.introSeek(duration)
          : null;
      // 段落锚定（从本段听/从本页播放，正文没有 `<span start_time>` 的章）：
      // 阅读页算不出毫秒，把段落交给这里，用本章 /timepoints 换算起播点。
      // 拉到的轨直接喂给朗读高亮，下面的高亮刷新就不必重复请求。换算失败
      // 保持外部传入的位置（阅读页会传 Duration.zero = 从章首开始），绝不
      // 回退到历史进度——锚定请求要的正是"这一段"，不是"上次听到的地方"。
      var timeTrackReady = false;
      Duration? anchorPosition;
      if (paragraph != null && paragraph.ordinal >= 0) {
        final anchorCancellation = Completer<void>();
        final anchorTimer = Timer(
          const Duration(seconds: 8),
          anchorCancellation.complete,
        );
        try {
          final track = await _loadTimePoints(
            itemId,
            source.toneId,
            cancel: Future.any<void>([
              trackCancelled,
              anchorCancellation.future,
            ]),
          ).timeout(const Duration(seconds: 8));
          if (!_current(generation)) return;
          _timeTrack = track;
          _timeTrackReady = true;
          timeTrackReady = true;
          final ms = startMsForParagraph(
            track,
            paraIndex: paragraph.paraIndex,
            ordinal: paragraph.ordinal,
            novelChapterId: textChapterId,
          );
          if (ms != null) anchorPosition = Duration(milliseconds: ms);
        } catch (_) {
          // 没有映射不是错误：这本书没生成过时间轴，或请求超时。
        } finally {
          anchorTimer.cancel();
          if (!anchorCancellation.isCompleted) anchorCancellation.complete();
        }
      }
      final restoredPosition =
          anchorPosition ??
          _estimatedFromFraction(fraction, duration) ??
          introSeek ??
          _boundedPosition(resume, duration);
      _introGeneration =
          skipIntro &&
              !rewoundToStart &&
              position == null &&
              paragraph == null &&
              fraction == null &&
              restoredPosition == Duration.zero &&
              !refreshSource
          ? generation
          : null;
      if (restoredPosition > Duration.zero &&
          player.position != restoredPosition) {
        AppLog.d(
          'audio',
          'event=seek generation=$generation '
              'position_ms=${restoredPosition.inMilliseconds}',
        );
        await player.seek(restoredPosition);
        if (!_current(generation, player)) return;
        if (introSeek == restoredPosition &&
            paragraph == null &&
            fraction == null) {
          _notifySkip(Duration.zero, restoredPosition);
        }
      }
      _update(() {
        _activeIndex = _nullableChapterIndex(chapterId);
        _toneId = source.toneId;
        _duration = duration;
        _checkpoint = _boundedPosition(
          player.position > Duration.zero ? player.position : restoredPosition,
          duration,
        );
        _position.value = _checkpoint;
        _completed = wasCompleted;
        _advancing = false;
        if (wasCompleted) _wantPlay = false;
        _loading = false;
      });
      _publishReadAlong();
      _publishMoreState();
      _scheduleDownloadMatch();
      // Subtitles are decoration: they arrive whenever the book has generated
      // speech text and are ignored otherwise.
      unawaited(
        _refreshSubtitles(
          generation,
          itemId,
          source.toneId,
          trackCancelled,
          resumeAnchor:
              position == null &&
                  resume < previous &&
                  resume == restoredPosition &&
                  _options.snap
              ? (target: resume, seek: _seekGeneration)
              : null,
        ),
      );
      // 同步映射决定阅读页的朗读高亮；与字幕同时拉取，两个请求互不依赖。
      // 段落锚定已经拉过并且命中时跳过，避免同一章重复请求。
      if (!timeTrackReady) {
        unawaited(
          _refreshTimePoints(generation, itemId, source.toneId, trackCancelled),
        );
      } else {
        _publishListeningSession(playing: _player?.playing ?? false);
      }
      if (_wantPlay) await _play(player, generation);
      if (!_current(generation, player)) return;
      _syncForeground();
      _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!player.playing) return;
        unawaited(_persistProgress());
        // 每 5 秒回一次真实位置：系统进度条靠外推前进，缓冲/卡顿时会跑偏。
        _syncForeground();
      });
      _syncListenClock();
    } catch (error) {
      if (_current(generation)) {
        _fail(error, generation);
      } else {
        await candidate?.dispose();
      }
    } finally {
      await claimed?.dispose();
    }
  }

  static void _validateAudioSource(AudioSource source, String itemId) {
    final uri = Uri.tryParse(source.url);
    if (source.itemId != itemId ||
        uri == null ||
        (uri.scheme != 'file' &&
            (!const ['https', 'http'].contains(uri.scheme) ||
                uri.host.isEmpty))) {
      throw const FormatException('Invalid audio source');
    }
  }

  Future<AudioSource> _loadSourceWithRetry(
    String itemId,
    String toneId, {
    bool refresh = false,
    _NextAudioChapter? prefetch,
    Set<String>? attempts,
  }) async {
    final bookId = _bookId;
    final preferred = _preferredToneIds;
    // Automatic playback requests "0", but downloads are saved under the
    // resolved voice. Keep this a local lookup only: a miss must still let
    // the server choose a voice, and explicit preferences keep priority.
    if (!refresh &&
        toneId == '0' &&
        _automaticTone &&
        _toneId != '0' &&
        preferred.isEmpty) {
      final cached = await _localSource(itemId, _toneId, bookId: bookId);
      if (cached != null) return cached;
    }
    final fallback = _hasFixedTone
        ? _extras.tones.narratorTones.firstOrNull?.id
        : _firstSelectableTone();
    final alternatives = refresh && toneId == '0'
        ? _options.alternatives(
            [...preferred, ..._voices.map((v) => v.id).where(_selectableTone)],
            attempts ?? const {},
            automatic: _automaticTone,
            fixed: _hasFixedTone,
          )
        : const <String>{};
    final candidates = <String>{
      if (toneId != '0') toneId,
      ...preferred,
      if (toneId == '0') '0',
      ?fallback,
    };
    if (alternatives.isNotEmpty) {
      final untried = candidates
          .where((id) => !(attempts?.contains(id) ?? false))
          .toList();
      candidates
        ..clear()
        ..addAll(alternatives)
        ..addAll(untried);
    }
    ApiException? unavailable;
    for (final tone in candidates) {
      final previouslyTried = refresh && (attempts?.contains(tone) ?? false);
      attempts?.add(tone);
      final local = previouslyTried
          ? null
          : await _localSource(itemId, tone, bookId: bookId);
      if (prefetch?.cancelled == true) throw StateError('预加载已取消');
      if (local != null) {
        AppLog.d('audio', 'event=source origin=local');
        return local;
      }
      try {
        final loader = request.sourceLoader;
        final fixedToneId = request.sourceLoaderToneId;
        if (loader != null &&
            fixedToneId != null &&
            (bookId != request.bookId || tone != fixedToneId)) {
          throw StateError('该章节未缓存');
        }
        if (loader == null) {
          AppLog.d('audio', 'event=source origin=network refresh=$refresh');
        }
        final source = await (loader == null
            ? _fetchSource(bookId, itemId, tone, prefetch: prefetch)
            : loader(
                itemId,
                toneId: tone,
              ).timeout(const Duration(seconds: 30)));
        if (tone != '0' && source.toneId != tone) {
          throw StateError('声音源返回了不同音色');
        }
        return source;
      } on ApiException catch (error) {
        if (!error.message.contains('NO_THIS_TONE')) rethrow;
        unavailable = error;
      }
    }
    throw unavailable!;
  }

  /// 默认音色与换音色回退共用同一套重试策略。每次尝试最多等 30 秒；超时、
  /// 404/403 和业务错误码（NO_THIS_TONE、审核失败）再试也是同一个结果，
  /// 只有网络中断、HTTP 408/429/5xx 值得再来一次——否则一次失败最坏要拖
  /// 近三分钟才告诉用户。
  Future<AudioSource> _fetchSource(
    String bookId,
    String itemId,
    String toneId, {
    _NextAudioChapter? prefetch,
  }) => retryTransient(() {
    if (prefetch?.cancelled == true) throw StateError('预加载已取消');
    return ApiClient.instance
        .audioSource(itemId, bookId: bookId, toneId: toneId)
        .timeout(const Duration(seconds: 30));
  }, shouldRetry: isTransientNetworkFailure);

  /// 离线命中：当前音色下这一章已下载完成时直接用本地文件。
  ///
  /// 记录箱没就绪、记录不存在，或文件被外部删掉，都只意味着「这次不能
  /// 离线」，一律返回 null 让调用方继续走在线取流。
  Future<AudioSource?> _localSource(
    String itemId,
    String toneId, {
    required String bookId,
  }) async {
    final cached = await _validDownload(itemId, toneId, bookId: bookId);
    return cached?.toSource();
  }

  Future<CachedAudioChapter?> _validDownload(
    String itemId,
    String toneId, {
    required String bookId,
  }) async {
    final store = request.downloadStore ?? HiveAudioDownloadStore.instance;
    if (!store.isReady) return null;
    try {
      final cached = await store.chapter(itemId, toneId: toneId);
      if (cached == null ||
          cached.bookId != bookId ||
          cached.itemId != itemId ||
          cached.toneId != toneId) {
        return null;
      }
      final stat = await File(cached.filePath).stat();
      if (stat.type != FileSystemEntityType.file || stat.size != cached.bytes) {
        return null;
      }
      return cached;
    } catch (_) {
      return null;
    }
  }

  /// First non-default voice the page knows, for books without a default one.
  String? _firstSelectableTone() {
    for (final tone in _extras.tones.ttsTones) {
      if (tone.id.trim().isNotEmpty) return tone.id;
    }
    for (final tone in _extras.tones.narratorTones) {
      if (tone.id.trim().isNotEmpty) return tone.id;
    }
    for (final voice in _voices) {
      if (voice.id != '0' && voice.id.trim().isNotEmpty) return voice.id;
    }
    return null;
  }

  /// Loads the 边听边读 track for a chapter and publishes it if the chapter is
  /// still the active one.
  Future<void> _refreshSubtitles(
    int generation,
    String itemId,
    String toneId,
    Future<void> cancel, {
    ({Duration target, int seek})? resumeAnchor,
    Future<SubtitleTrack>? firstAttempt,
  }) async {
    var track = SubtitleTrack.empty;
    var serverAnswered = false;
    var recoverableFailure = false;
    for (var attempt = 0; attempt < _trackRetryAttempts; attempt++) {
      if (!_current(generation)) return;
      try {
        track = await (attempt == 0 && firstAttempt != null
            ? firstAttempt
            : _loadSubtitles(itemId, toneId, cancel: cancel));
        serverAnswered = true;
        break;
      } catch (error) {
        if (!_current(generation)) return;
        if (!_isTransientTrackFailure(error)) break;
        if (attempt + 1 == _trackRetryAttempts) {
          recoverableFailure = true;
          break;
        }
        await _waitForTrackRetry(cancel, attempt);
      }
    }
    if (!_current(generation)) return;
    var estimated = false;
    CachedAudioChapter? local;
    if (track.isEmpty && OfflineTranscript.isSupported()) {
      local = await _downloadedForTranscript(itemId, toneId);
      if (!_current(generation)) return;
      if (local != null && local.keyHex.isEmpty) {
        track = await _transcription.read(local, cached: true);
        if (!_current(generation)) return;
        estimated = track.isNotEmpty;
        _transcriptComplete = estimated;
      }
    }
    _subtitlesRecoveryPending = recoverableFailure;
    if (track.isNotEmpty && !estimated) {
      _autoSpeechEligible = false;
      _autoSpeechTimer?.cancel();
      _transcription.cancelRecognition();
    }
    if (_subtitles is RecognizedTranscript && (estimated || track.isEmpty)) {
      _scheduleTrackRecovery(this);
      return;
    }
    _subtitles = track;
    _subtitlesEstimated = estimated;
    // Never pull the listener back after a manual seek or a slow response.
    if (resumeAnchor != null &&
        !estimated &&
        !_completed &&
        _seekGeneration == resumeAnchor.seek &&
        _seekPreview.value == null &&
        (_position.value - resumeAnchor.target).abs() <=
            const Duration(seconds: 2)) {
      final start = _options.sentenceStart(resumeAnchor.target, _subtitles);
      if (start < resumeAnchor.target) {
        await _seekTo(start);
        if (!_current(generation)) return;
      }
    }
    _detectRepeats();
    _missingSubtitles = track.isEmpty
        ? (
            generation: generation,
            recognize: local,
            serverAnswered: serverAnswered,
          )
        : null;
    _tryEstimateSubtitles(this, generation);
    _publishReadAlong();
    _publishListeningSession(playing: _player?.playing ?? false);
    _scheduleTrackRecovery(this);
  }

  /// Loads the 听书 → 正文 mapping for a chapter and publishes it if the
  /// chapter is still the active one.
  Future<void> _refreshTimePoints(
    int generation,
    String itemId,
    String toneId,
    Future<void> cancel,
  ) async {
    var track = AudioTimeTrack.empty;
    var recoverableFailure = false;
    for (var attempt = 0; attempt < _trackRetryAttempts; attempt++) {
      if (!_current(generation)) return;
      try {
        track = await _loadTimePoints(itemId, toneId, cancel: cancel);
        break;
      } catch (error) {
        if (!_current(generation)) return;
        if (!_isTransientTrackFailure(error)) break;
        if (attempt + 1 == _trackRetryAttempts) {
          recoverableFailure = true;
          break;
        }
        await _waitForTrackRetry(cancel, attempt);
      }
    }
    if (!_current(generation)) return;
    // Publish track, readiness and the novel chapter alias as one snapshot only
    // after success or the finite retry budget is exhausted.
    _timeTrackRecoveryPending = recoverableFailure;
    _timeTrack = track;
    _timeTrackReady = true;
    _tryEstimateSubtitles(this, generation);
    _publishReadAlong();
    _publishListeningSession(playing: _player?.playing ?? false);
    _scheduleTrackRecovery(this);
  }

  void _publishReadAlong() {
    if (_closed || _index < 0 || _index >= _chapters.length) return;
    final preview = _seekPreview.value;
    final position = preview == null
        ? _position.value
        : Duration(milliseconds: preview.round());
    final novelChapter = _novelChapterAt(position);
    _readAlong.value = (
      chapterTitle: _chapters[_index].title,
      track: _subtitles,
      duration: _duration,
      position: position,
      // 章节时间轴：订阅者据此把音频位置映射到原著正文。没有时间轴时
      // `timeTrackReady` 仍会变成 true，好让页面区分「还没拉到」和「没有」。
      timeTrackReady: _timeTrackReady,
      textItemId: _timeTrack.textItemId,
      novelItemId: novelChapter.novelItemId,
      novelChapterTitle: novelChapter.novelChapterTitle,
    );
  }

  void _publishMoreState() {
    if (_closed) return;
    _moreState.value = (
      loading: _loading,
      autoAdvance: _autoAdvance,
      sleepRemaining: _sleepRemaining,
      sleepChoice: _sleepChoice,
      skipPoints: _skipPoints,
    );
  }

  static Duration _savedDuration(Object? value) {
    if (value is! num || !value.isFinite || value <= 0) return Duration.zero;
    final milliseconds = value * 1000;
    if (!milliseconds.isFinite || milliseconds >= 0x7fffffffffffffff) {
      return Duration.zero;
    }
    return Duration(milliseconds: milliseconds.round());
  }

  /// Publishes the current narration state so an open reader can follow the
  /// playback (听书跟随翻页).
  void _publishListeningSession({bool playing = true, Duration? seekTarget}) {
    if (_index < 0 || _index >= _chapters.length) return;
    final chapter = _chapters[_index];
    final position = _boundedPosition(seekTarget ?? _resumePosition, _duration);
    final novelChapter = _novelChapterAt(position);
    final cueIndex = _subtitles.indexAt(position);
    ListeningSession.instance.update(
      bookId: _bookId,
      chapterId: chapter.itemId,
      chapterTitle: chapter.title,
      position: position,
      duration: _duration,
      playing: playing && !_completed,
      // 当前音色：阅读页「从本页播放」要沿用它重新起播。
      toneId: _toneId,
      // 音频朗读没有 TTS 那种字符范围回调，只能把字幕里当前这句报上去，
      // 由阅读页自己到正文里找位置（见 reader_page 的 _locateCue）。
      cue: cueIndex < 0 ? null : _subtitles.cues[cueIndex].text,
      // 这句读到什么时候结束：下一句的起点。阅读页据此决定翻不翻页。
      cueEndsAtMs: cueIndex < 0 ? null : _subtitles.endMsAt(cueIndex),
      // 整条字幕轨换个引用就行，阅读页据此建索引；同一个对象不会触发通知。
      subtitles: _subtitles,
      // 官方通道：当前毫秒正在读的「第几段第几个字」。有它时高亮不用猜。
      audioParaRange: _paraRangeAt(position),
      // 真人讲书的阅读页别名：音频书/章节 id → 原著书/章节 id。阅读页据此
      // 继续匹配会话；没有时间轴映射时章节别名为空，阅读页退回不匹配。
      novelBookId: _linkedNovelBookId,
      novelChapterId: novelChapter.novelItemId.isEmpty
          ? null
          : novelChapter.novelItemId,
    );
  }

  /// The novel chapter covered at [position]. Timeline points can span several
  /// novel chapters, so use the current point's alias and fall back to the
  /// track-level alias only when that point does not carry one.
  ({String novelItemId, String novelChapterTitle}) _novelChapterAt(
    Duration position,
  ) {
    final point = _timeTrack.pointAt(position);
    final pointItemId = point?.novelItemId.trim() ?? '';
    final pointItemTitle = point?.itemTitle.trim() ?? '';
    return (
      novelItemId: pointItemId.isEmpty ? _timeTrack.novelItemId : pointItemId,
      novelChapterTitle: pointItemTitle.isEmpty
          ? _timeTrack.novelChapterTitle
          : pointItemTitle,
    );
  }

  /// The text range the backend says is spoken at [position], or null.
  ///
  /// Title points are dropped: the reader's title block is not a paragraph the
  /// backend numbers, so a title range would land on the wrong text.
  ({
    int startPara,
    int startOff,
    int endPara,
    int endOff,
    int? elemIndex,
    int? elemOff,
  })?
  _paraRangeAt(Duration position) {
    final point = _timeTrack.pointAt(position);
    if (point == null || !point.isBody) return null;
    // positionV2 narrows the start to one inline `<blk>`; it is optional, and
    // the reader falls back to the paragraph offset when the chapter did not
    // record element boundaries.
    final hasElement = point.hasElementCoordinate;
    return (
      startPara: point.startPara,
      startOff: point.startParaOff,
      endPara: point.endPara,
      endOff: point.endParaOff,
      elemIndex: hasElement ? point.startElementIndex : null,
      elemOff: hasElement ? point.startElementOffset : null,
    );
  }

  // Only the active decoder owns the checkpoint. Never carry it into a
  // new chapter while a source is being prepared in the background.
  Duration get _resumePosition {
    if (_activeIndex != _index) return _position.value;
    final reported = _player?.position ?? _position.value;
    return _boundedPosition(
      reported <= Duration.zero ? _checkpoint : reported,
      _duration,
    );
  }

  // A seek already in flight, including one to the start, always wins.
  bool _lostPosition(NativePlayer player) =>
      !_completed &&
      _activeIndex == _index &&
      _checkpoint > Duration.zero &&
      player.position <= Duration.zero &&
      _seekPreview.value == null;

  static Duration _boundedPosition(Duration position, Duration duration) {
    if (position < Duration.zero) return Duration.zero;
    return duration > Duration.zero && position > duration
        ? duration
        : position;
  }

  /// 段落锚点查不到时间轴时，按正文读进度折算起播位置。
  ///
  /// [fraction] 是阅读页给的比例（该段在本章正文里的字符位置 / 全章字数）。
  /// 折算假设音频平均语速，误差随章节长度增长；它的价值不在精度，而在
  /// **不落到章首** —— 精确时间轴拿不到时，「差几十秒」远好于「整章重播」。
  /// 时长未知（源没报 duration）或比例无效时返回 null，交给原有回落链。
  static Duration? _estimatedFromFraction(double? fraction, Duration duration) {
    if (fraction == null || !fraction.isFinite) return null;
    if (duration <= Duration.zero) return null;
    final clamped = fraction <= 0 ? 0.0 : (fraction >= 1 ? 1.0 : fraction);
    if (clamped <= 0) return null;
    return _boundedPosition(
      Duration(milliseconds: (duration.inMilliseconds * clamped).round()),
      duration,
    );
  }

  void _subscribe(NativePlayer player, int generation) {
    player.onAudioFocusLost = () {
      if (_current(generation, player) && !_completed && !_advancing) {
        unawaited(_pauseForOtherMedia());
      }
    };
    _subscriptions.addAll([
      player.positionStream.listen((position) {
        if (!_current(generation, player)) return;
        // Ignore a decoder reset for the slider, relative seeks and text
        // anchors too. An acknowledged seek or replay sets zero explicitly.
        if (position <= Duration.zero &&
            _checkpoint > Duration.zero &&
            _activeIndex == _index &&
            _seekPreview.value == null) {
          return;
        }
        if (player.playing &&
            !player.buffering &&
            _wantPlay &&
            position > _position.value) {
          _startupPreferenceFallback = false;
        }
        // A playing acknowledgement can precede a delayed native prepare
        // error. Finish the handoff only once playback actually advances.
        if (_automaticAdvanceGeneration == generation &&
            player.playing &&
            !player.buffering &&
            _wantPlay &&
            !_loading &&
            position > _position.value) {
          _automaticAdvanceGeneration = null;
        }
        final selection = _stagedSelection;
        if (selection != null &&
            selection.installed &&
            identical(player, selection.player) &&
            player.playing &&
            !player.buffering &&
            _wantPlay &&
            position > selection.baseline) {
          unawaited(_finishSourceSelection(selection));
        }
        // Notifier-only: the 5Hz tick rebuilds the progress row, not the page.
        _position.value = _boundedPosition(position, _duration);
        if (_position.value > Duration.zero) _checkpoint = _position.value;
        if (!_loading &&
            player.playing &&
            _wantPlay &&
            !player.buffering &&
            _seekPreview.value == null &&
            !_subtitlesEstimated &&
            _subtitles.isNotEmpty &&
            _activeIndex == _index &&
            _index >= 0 &&
            _index < _chapters.length) {
          _review.observe(
            _bookId,
            _chapters[_index].itemId,
            _originalSubtitles,
            _position.value,
          );
        } else {
          _review.interrupt();
        }
        if (_sleepChoice.endOfChapter) _syncFade(this);
        final smart =
            _smartSkip &&
            _detectedGeneration == generation &&
            _wantPlay &&
            player.playing &&
            !_loading &&
            !_completed &&
            !player.buffering;
        if (smart &&
            _introGeneration == generation &&
            _skipPoints.introSeconds == 0 &&
            position <= const Duration(seconds: 2) &&
            _detected.introSeconds > 0) {
          _introGeneration = null;
          final target = Duration(seconds: _detected.introSeconds);
          unawaited(_seekTo(target, skippedFrom: position));
          return;
        }
        if (player.playing && !player.buffering && _wantPlay && !_loading) {
          _prefetchNextAudioChapter();
        }
        _publishReadAlong();
        // 片尾跳过：进入尾部区间就按「本章播完」处理，复用同一条完成路径，
        // 用 _skipOutroFired 挡住重复触发。
        // The latest seek may have preceded the asynchronous subtitle track.
        // Evaluate it against this generation's detected outro on every tick.
        if (!_completed &&
            !_skipOutroFired &&
            _effectiveOutro(smart).atOutro(_position.value, _duration)) {
          _skipOutroFired = true;
          final event = DateTime.now().microsecondsSinceEpoch;
          _notifySkip(_position.value, _duration, outroEvent: event);
          _handleChapterCompleted(this, player, generation, outroEvent: event);
        }
        // Publish the REAL playing state: a paused seek also fires this
        // stream, and publishing playing=true would yank the reader back to
        // the narrated page while paused.
        _publishListeningSession(playing: player.playing);
      }),
      player.durationStream.listen((duration) {
        if (!_current(generation, player) || duration <= Duration.zero) return;
        _update(() {
          _duration = duration;
          _position.value = _boundedPosition(_position.value, duration);
        });
        _tryEstimateSubtitles(this, generation);
        _publishReadAlong();
        // 总时长是系统媒体卡片两侧时间的来源，一拿到就得同步一次。
        _detectRepeats();
        _scheduleDownloadMatch();
        _syncForeground();
      }),
      player.playingStream.listen((playing) {
        if (!_current(generation, player)) return;
        // Creation acknowledges prepare(), and API duration can be known
        // before the CDN is readable. Keep the last successful chapter until
        // this candidate actually starts foreground playback.
        if (playing && !_hasPlayed && _activeIndex == _index && _wantPlay) {
          _hasPlayed = true;
          AppLog.d(
            'audio',
            'event=started generation=$generation '
                'position_ms=${player.position.inMilliseconds} '
                'duration_ms=${_duration.inMilliseconds} rate=$_rate',
          );
          unawaited(_persistProgress());
        }
        _syncListenClock();
        _syncForeground();
        _publishListeningSession(playing: playing && _wantPlay);
        _update(() {});
      }),
      player.bufferingStream.listen((buffering) {
        if (!_current(generation, player)) return;
        if (buffering && _hasPlayed && _wantPlay && _stalls < 2) _stalls++;
        _syncListenClock();
        _update(() {});
      }),
      player.completedStream.listen((completed) {
        if (!_current(generation, player) ||
            _activeIndex != _index ||
            !completed) {
          return;
        }
        _handleChapterCompleted(this, player, generation);
      }),
      player.errorStream.listen((error) {
        if (!_current(generation, player)) return;
        final selection = _stagedSelection;
        if (selection != null &&
            selection.installed &&
            identical(selection.player, player)) {
          unawaited(_rollbackSourceSelection(selection));
          return;
        }
        _fail(error, generation);
      }),
    ]);
  }

  void _syncListenClock() {
    if (_missingSubtitles?.generation == _generation) {
      _tryEstimateSubtitles(this, _generation);
    }
    final player = _player;
    if (_wantPlay &&
        !_completed &&
        !_loading &&
        _error == null &&
        player != null &&
        player.playing &&
        !player.buffering) {
      _listenTime.start();
      // Media3 can leave buffering without another play() call.
      if (_hasPlayed && _lostPosition(player)) {
        unawaited(_seekTo(_resumePosition, recovery: true));
      }
      unawaited(_applyLateAutomaticTone(player));
      _prefetchNextAudioChapter();
      _scheduleTrackRecovery(this);
    } else {
      _listenTime.stop();
      _cancelTrackRecovery(this);
    }
  }

  Future<void> _persistProgress({
    String? sleepStop,
    bool pausedHere = false,
    Duration? seekFrom,
    int? outroEvent,
  }) {
    final player = _player;
    final index = _activeIndex;
    if (player == null || index == null || !_hasPlayed) {
      return Future<void>.value();
    }
    final sleepStart = _pendingSleepBook == _bookId && !_sleepChoice.isOff;
    final undo = _undoOutroEvent;
    _undoOutroEvent = null;
    _pendingSleepBook = null;
    final duration = player.duration > Duration.zero
        ? player.duration
        : _duration;
    final reported = _boundedPosition(player.position, duration);
    if (reported > Duration.zero) _checkpoint = reported;
    final position = _boundedPosition(_checkpoint, duration);
    final seconds =
        _listenTime.elapsedMicroseconds / Duration.microsecondsPerSecond;
    _listenTime.reset();
    final now = DateTime.now().millisecondsSinceEpoch;
    final spoken = _paraRangeAt(position);
    return _history.save({
      'id': _bookId,
      'bookId': _bookId,
      'kind': 'audio',
      'title': _title,
      'cover': _cover,
      'chapterId': _chapters[index].itemId,
      'chapterTitle': _chapters[index].title,
      'sleepStop': ?sleepStop,
      'outroEvent': ?outroEvent,
      'undoOutroEvent': ?undo,
      if (sleepStart) 'sleepStartTime': now,
      if (pausedHere) 'pausedHere': true,
      if (seekFrom != null) 'seekFrom': seekFrom.inMilliseconds / 1000,
      if (sleepStop != null) 'sleepStopTime': now,
      'episodeId': _chapters[index].itemId,
      'episode': index,
      // Lets the cold-start capsule show whole-book progress.
      'chapterCount': _chapters.length,
      'position': position.inMilliseconds / 1000,
      'duration': duration.inMilliseconds / 1000,
      if (spoken != null) ...{
        'listeningParagraph': spoken.startPara,
        'listeningOffset': spoken.startOff,
      },
      'maxScroll': duration.inMilliseconds / 1000,
      'progress': duration > Duration.zero
          ? position.inMilliseconds / duration.inMilliseconds
          : 0.0,
      'toneId': _toneId,
      if (!_automaticTone) 'requestedToneId': _requestedToneId,
      'automaticTone': _automaticTone,
      'rate': _rate,
      'autoAdvance': _autoAdvance,
      'inShelf': _inShelf,
      'completed': _completed,
      'time': now,
      ...?request.pluginMedia?.historyFields(_chapters[index].itemId),
    }, listenedSeconds: seconds);
  }

  Future<void> _releasePlayer({
    bool preserveMediaIntent = false,
    bool ended = false,
  }) {
    final player = _player;
    _player = null;
    _activeIndex = null;
    _hasPlayed = false;
    _checkpoint = Duration.zero;
    final cancellations = [
      for (final sub in _subscriptions) sub.cancel().catchError((Object _) {}),
    ];
    _subscriptions.clear();
    if (ended && player != null) {
      // Retire the finished player synchronously before starting its successor.
      // Native EOS needs no pause. Keep teardown in the close barrier so a
      // later manual switch or session close still waits for all releases.
      _releases = Future.wait<void>([
        _releases,
        ...cancellations,
        Future<void>.sync(player.dispose).catchError((Object _) {}),
      ]).then((_) {});
      return _releases;
    }
    _releases = _releases.then((_) async {
      await Future.wait(cancellations);
      if (player == null) return;
      try {
        if (player.isCreated) {
          if (preserveMediaIntent) {
            await player.pauseForHandoff();
          } else {
            await player.pause();
          }
        }
      } catch (_) {
        // Release still has to run if the platform cannot acknowledge pause.
      }
      try {
        await player.dispose();
      } catch (_) {
        // The Flutter engine may already be shutting down.
      }
    });
    return _releases;
  }

  void _fail(Object error, int generation) {
    if (!_current(generation)) return;
    if (_startupPreferenceFallback) {
      unawaited(_restoreOriginalStartup());
      return;
    }
    final selection = _stagedSelection;
    if (selection != null && selection.installed) {
      unawaited(_rollbackSourceSelection(selection));
      return;
    }
    if (_retryAutomaticChapter(generation, error)) return;
    AppLog.w(
      'audio',
      'event=failed generation=$generation loading=$_loading '
          'position_ms=${_position.value.inMilliseconds} '
          'duration_ms=${_duration.inMilliseconds} '
          '${_audioErrorDetails(error)}',
    );
    _automaticAdvanceGeneration = null;
    _discardNextAudio();
    _resetTrackRecovery(this);
    _cancelTrackRequests();
    ListeningSession.instance.clear();
    unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    ++_generation;
    _saveTimer?.cancel();
    _listenTime.stop();
    unawaited(_persistProgress());
    unawaited(_releasePlayer());
    _update(() {
      _loading = false;
      _advancing = false;
      _wantPlay = false;
      // Signed URLs and backend response bodies must not appear in the UI.
      // 官方对「音色下架 / 章节审核中」有专门文案（ug / uj），能识别就用它，
      // 识别不到才回落到通用提示。
      _error =
          audioPlayErrorMessage(error, switchedTone: _toneSwitchedForChapter) ??
          // 官方 `f4` = 「播放出错，请稍后重试」。
          '播放出错，请稍后重试';
    });
    _publishMoreState();
  }

  static String _audioErrorDetails(Object error) {
    final httpStatus = switch (error) {
      NativePlaybackException(:final httpStatusCode) => httpStatusCode,
      ApiException(:final statusCode) => statusCode,
      _ => null,
    };
    return 'error_type=${error.runtimeType} http_status=${httpStatus ?? 'none'}'
        '${error is NativePlaybackException ? ' native=${error.errorCode}' : ''}'
        '${error is ApiException ? ' upstream=${error.upstreamCode}' : ''}'
        '${error is BackendRequestAborted ? ' timed_out=${error.timedOut}' : ''}';
  }

  /// Invalidate the failing attempt before queuing one fresh-source retry, so
  /// duplicate native errors cannot loop or report a premature failure.
  bool _retryAutomaticChapter(int generation, Object error) {
    if (_automaticAdvanceGeneration != generation) return false;
    _automaticAdvanceGeneration = null;
    _discardNextAudio();
    _resetTrackRecovery(this);
    _cancelTrackRequests();
    _saveTimer?.cancel();
    _listenTime.stop();
    final retryGeneration = ++_generation;
    AppLog.w(
      'audio',
      'event=autonext_retry generation=$generation target=$_index '
          '${_audioErrorDetails(error)}',
    );
    unawaited(
      _switchChapter(
        _index,
        expectedGeneration: retryGeneration,
        refreshSource: true,
      ),
    );
    return true;
  }

  Future<void> _applyBookVolume(NativePlayer player) async {
    if (isMediaDesktop) return DesktopListeningVolume.apply(player);
    if (_bookVolume == 1 && _fadeFactor == 1) return;
    await player.setVolume(_bookVolume * _fadeFactor);
  }

  Future<void> _changeBookVolume(double level) async {
    _bookVolume = level;
    final player = _player;
    final candidate = _stagedSelection?.player;
    for (final target in {player, candidate}) {
      if (target == null || !target.isCreated) continue;
      try {
        await target.setVolume(_bookVolume * _fadeFactor);
      } catch (_) {
        // 切章可能刚好释放了播放器，新播放器会在起播前重新应用。
      }
    }
  }

  // A voice change can play its candidate before it replaces the old player.
  Future<void> _applyListeningVolume() async {
    final player = _player;
    final candidate = _stagedSelection?.player;
    await Future.wait([
      DesktopListeningVolume.apply(player),
      if (candidate != null && candidate != _player)
        DesktopListeningVolume.apply(candidate),
    ]);
    if (isLinuxDesktop && player != null && identical(player, _player)) {
      _syncForeground();
    }
  }

  Future<void> _play(NativePlayer player, int generation) async {
    if (!_current(generation, player) || !_wantPlay) return;
    if (isMediaDesktop || isIOSPlatform) {
      NativePlayer.claimRemoteOwner(_mediaOwner);
    }
    if (isLinuxDesktop && DesktopSystemSession.instance.suspended) return;
    if (!_appActive && !AudioPreferences.instance.backgroundPlayback.value) {
      await _pauseForOtherMedia();
      return;
    }
    if (isAndroidPlatform) NativePlayer.claimRemoteOwner(_mediaOwner);
    if (isMediaDesktop || _bookVolume != 1 || _fadeFactor != 1) {
      await _applyBookVolume(player);
      if (!_current(generation, player) || !_wantPlay) return;
    }
    // A paused decoder can have lost its position while the saved history
    // is still intact. This also runs on visibility and voice rollback.
    if (_lostPosition(player)) {
      await _seekTo(_resumePosition, recovery: true);
      if (!_current(generation, player) || !_wantPlay) return;
    }
    await player.play();
    if (!_current(generation, player)) return;
    if (!player.playWhenReady) {
      await _pauseForOtherMedia();
      return;
    }
    if (!_wantPlay) await player.pause();
    if (!_current(generation, player)) return;
    _syncListenClock();
    _syncForeground();
    _update(() {});
  }

  Future<void> _pause(
    NativePlayer player,
    int generation, {
    bool forInterruption = false,
  }) async {
    _cancelTrackRecovery(this);
    _publishListeningSession(playing: false);
    try {
      await (forInterruption ? player.pauseForInterruption() : player.pause());
      if (_current(generation, player)) {
        if (!forInterruption && !_completed && !_wantPlay) {
          _pausedAt = DateTime.now().millisecondsSinceEpoch;
        }
        await _persistProgress(pausedHere: _pausedAt != null);
        _syncForeground();
      }
    } catch (error) {
      _fail(error, generation);
    }
  }

  Future<void> _togglePlayback() async {
    IosAudioSession.cancelInterruption(_mediaOwner);
    _visibilityResumeGeneration = null;
    final player = _player;
    if (!_ready || player == null) return;
    final generation = _generation;
    if (_wantPlay) {
      ++_pauseRevision;
      _update(() => _wantPlay = false);
      _stagedSelection?.paused();
      final candidate = _stagedSelection?.player;
      if (candidate != null &&
          !identical(candidate, player) &&
          candidate.isCreated) {
        await candidate.pause();
      }
      _listenTime.stop();
      await _pause(player, generation);
      _syncForeground();
      return;
    }
    // A replay seek must remain cancellable by backgrounding or pausing.
    _update(() => _wantPlay = true);
    try {
      final previous = _resumePosition;
      final target = _options.resume(previous, _pausedAt, _subtitles);
      _pausedAt = null;
      if (!_completed && target < previous) {
        await _seekTo(target);
        if (!_current(generation, player) || !_wantPlay) return;
      }
      if (_completed) {
        await player.seek(Duration.zero);
        if (!_current(generation, player)) return;
        _update(() {
          _position.value = Duration.zero;
          _checkpoint = Duration.zero;
          _completed = false;
        });
        _publishReadAlong();
      }
      await _play(player, generation);
      if (_current(generation, player)) {
        await _persistProgress();
        _syncForeground();
      }
    } catch (error) {
      _fail(error, generation);
    }
  }

  void _previewSeek(double position) {
    _seekPreview.value = position;
  }

  Future<void> _seekTo(
    Duration position, {
    Duration? skippedFrom,
    bool startPlayback = false,
    bool recovery = false,
  }) async {
    if (!recovery && skippedFrom == null) {
      ++_manualSeekRevision;
      _outroNotice?.cancel();
    }
    _review.interrupt();
    _pausedAt = null;
    _introGeneration = null;
    final player = _player;
    if (!_ready || player == null) return;
    final resume = startPlayback && !_wantPlay;
    if (resume) _update(() => _wantPlay = true);
    final generation = _generation;
    final seekGeneration = ++_seekGeneration;
    final target = _boundedPosition(position, _duration);
    // 用户可能在本章字幕返回前就拖到片尾。保留目标，等检测完成再判断。
    final beforeSeek = _resumePosition;
    if (!recovery) _outroSeek = (generation: generation, target: target);
    _seekPreview.value = target.inMilliseconds.toDouble();
    _publishReadAlong();
    try {
      // While a native seek is in flight only the most recent queued target
      // matters. A different player must never wait for the retired one.
      final running = _activeSeek;
      if (running != null && identical(running.player, player)) {
        await running.done;
        if (seekGeneration != _seekGeneration ||
            !_current(generation, player)) {
          return;
        }
      }
      final operation = player.seek(target);
      final done = operation.catchError((Object _) {});
      _activeSeek = (player: player, done: done);
      try {
        await operation;
      } finally {
        if (identical(_activeSeek?.done, done)) _activeSeek = null;
      }
      if (!_current(generation, player) || seekGeneration != _seekGeneration) {
        return;
      }
      _update(() {
        _completed = false;
      });
      _seekPreview.value = null;
      _position.value = target;
      _checkpoint = target;
      _transcription.prioritize(position: target);
      if (skippedFrom != null) _notifySkip(skippedFrom, target);
      _publishReadAlong();
      _publishListeningSession(
        playing: _wantPlay && player.playing,
        seekTarget: target,
      );
      if (resume && _wantPlay) {
        await _play(player, generation);
        if (!_current(generation, player) ||
            seekGeneration != _seekGeneration) {
          return;
        }
      }
      if (!recovery) {
        await _persistProgress(
          seekFrom: skippedFrom == null ? beforeSeek : null,
        );
      }
      _syncForeground(seeked: true);
    } catch (error) {
      if (seekGeneration != _seekGeneration || !_current(generation, player)) {
        return;
      }
      _fail(error, generation);
    }
  }

  Future<void> _setRate(double rate) async {
    final player = _player;
    if (!_ready || player == null) return;
    final generation = _generation;
    // Carry the selected speed into a chapter opened before this reply.
    _update(() => _rate = rate);
    unawaited(
      AudioPreferences.instance.saveBookPlayback(request.bookId, rate: rate),
    );
    try {
      await player.setRate(rate);
      if (!_current(generation, player)) return;
      await _persistProgress();
      _syncForeground();
    } catch (error) {
      _fail(error, generation);
    }
  }

  /// Whether a voice can be selected for playback at all.
  ///
  /// A fixed recording needs an exact associated novel before its TTS voices
  /// can be offered. `0` is synthetic; narrator and offline IDs use other paths.
  bool _selectableTone(String toneId) {
    if (_ttsBookId == null) return false;
    final id = toneId.trim();
    if (id.isEmpty || id == '0') return false;
    if (_narratorTones.any((tone) => tone.id == id)) return false;
    if (_extras.tones.offlineTones.any((tone) => tone.id == id)) return false;
    return true;
  }

  /// TTS plays on the ebook's chapter IDs, even when the panel was opened
  /// from a fixed recording. Never send its tone to the recording's chapters.
  String? get _ttsBookId {
    if (!_hasFixedTone) return _bookId;
    final id = _extras.tones.relatedNovel?.id ?? _workId;
    return id != null && id.isNotEmpty && id != _bookId ? id : null;
  }

  List<AudioTone> get _ttsTones =>
      _ttsBookId == null ? const [] : _extras.tones.ttsTones;

  /// 这部剧/录音关联的原著书 id；书本身就是文本（智能朗读）时为 null。
  ///
  /// 「边听边读」打开的是这本原著，阅读页用的书 id 与章节 id 都和音频不是
  /// 一套。会话把它作为别名发布，阅读页才能继续匹配播放状态。
  String? get _linkedNovelBookId {
    final novel = _extras.tones.relatedNovel;
    final id = (novel?.id ?? _workId ?? '').trim();
    return id.isEmpty || id == _bookId ? null : id;
  }

  List<AudioTone> get _narratorTones => _extras.tones.narratorTones;

  bool get _hasFixedTone => _versionHasFixedTone ?? _extras.tones.hasFixedTone;

  /// Current family, derived from the selected tone so the voice card always
  /// describe what is actually playing: `tts` (智能朗读) or `narrator` (真人讲书).
  ///
  /// A fixed recording starts on its narrator. Selecting intelligent reading
  /// opens the associated novel instead of relabeling the current recording.
  String get _mode =>
      _hasFixedTone || _narratorTones.any((tone) => tone.id == _toneId)
      ? 'narrator'
      : 'tts';

  Future<void> _loadExcerpt(String itemId) async {
    final generation = ++_excerptGeneration;
    String? text;
    if (request.excerptLoader != null) {
      try {
        text = await request.excerptLoader!(itemId);
      } catch (_) {
        text = null;
      }
    } else if (!_offline) {
      try {
        final summary = await ApiClient.instance.chapterSummaries(_bookId, [
          itemId,
        ]);
        text = summary.forItem(itemId);
      } catch (_) {
        text = null;
      }
    }
    if (_closed || generation != _excerptGeneration) return;
    _update(() => _excerpt = text?.trim() ?? '');
  }

  bool get _offline =>
      request.sourceLoader != null ||
      request.voicesLoader != null ||
      request.playerFactory != null ||
      request.extrasLoader != null;

  /// 听书条目的归一化模型：本地收藏库同时服务书架页与这一页。
  MediaItem get _shelfItem => MediaItem(
    id: request.pluginMedia?.book ?? _bookId,
    source: request.pluginMedia?.plugin.id ?? 'fanqie',
    title: _title,
    cover: _cover,
    author: '',
    badge: '',
    ep: _chapters.isEmpty ? '' : '${_chapters.length}',
    kind: 'audio',
  );

  /// 以 [ShelfStore] 为准；收藏库没起来时（例如纯离线测试环境）退回历史里的
  /// 旧 `inShelf` 字段。
  bool _resolveShelf(Map<String, dynamic>? saved) {
    final store = ShelfStore.instance;
    if (store.isReady) return store.containsItem(_shelfItem);
    return saved?['inShelf'] == true;
  }

  /// Stop playback before a route can open another native player. The restored
  /// route stays paused at its own position until the user explicitly plays.
  /// Note: .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md
  Future<_RoutePlayback?> _suspendForRoute(int generation) async {
    await _persistProgress();
    if (!_current(generation)) return null;
    final snapshot = (
      chapterId: _chapters[_index].itemId,
      position: _resumePosition,
      completed: _completed,
      autoplay: _wantPlay,
    );
    _cancelTrackRecovery(this);
    _update(() => _wantPlay = false);
    _publishListeningSession(playing: false);
    _discardNextAudio();
    final suspendedGeneration = ++_generation;
    _cancelTrackRequests();
    ++_seekGeneration;
    _saveTimer?.cancel();
    _listenTime.stop();
    await _releasePlayer();
    return _current(suspendedGeneration) ? snapshot : null;
  }

  Future<void> _restoreAfterRoute(_RoutePlayback? snapshot) async {
    if (_closed || snapshot == null) return;
    await _openChapter(
      _chapters.indexWhere((chapter) => chapter.itemId == snapshot.chapterId),
      position: snapshot.position,
      autoplay: false,
      completed: snapshot.completed,
    );
  }

  Future<void> _switchBookVersion(
    String targetId, {
    required String title,
    required String cover,
    required String toneId,
  }) async {
    await _selectSource(
      AudioSourceChoice(
        workId: _sourceWorkId,
        kind: _narratorTones.any((tone) => tone.id == targetId)
            ? AudioSourceKind.narrator
            : AudioSourceKind.intelligent,
        bookId: targetId,
        toneId: toneId,
        title: title,
        cover: cover,
      ),
    );
  }

  /// `/api/directory` answers per volume, and the listening page wants one
  /// flat chapter list.
  Future<List<Chapter>> _defaultDirectory(String bookId) async {
    final volumes = await ApiClient.instance.directoryChapters(
      bookId,
      tab: '听书',
    );
    return [for (final volume in volumes) ...volume];
  }

  /// Index in [chapters] holding the same content as the chapter playing here.
  ///
  /// The two versions number the same text their own way (`第一章合着…` vs
  /// `001 合着…`), so the ordinal prefix is stripped before comparing; a
  /// version whose titles do not line up falls back to the same position.
  int _narratorChapterIndex(List<Chapter> chapters) {
    final want = _chapterCore(_chapters[_index].title);
    if (want.isNotEmpty) {
      for (var i = 0; i < chapters.length; i++) {
        if (_chapterCore(chapters[i].title) == want) return i;
      }
    }
    // Some versions drop the chapter title and only number the installments
    // (`麻衣风水师01` for `第1章 八鬼抬轿`), often with an extra teaser in
    // front (`麻衣风水师00片花`). A positional fallback would land on the
    // teaser there, so match the ordinal number first.
    final ordinal = _chapterOrdinal(_chapters[_index].title);
    if (ordinal != null) {
      for (var i = 0; i < chapters.length; i++) {
        if (_chapterOrdinal(chapters[i].title) == ordinal) return i;
      }
    }
    final sourceIndex = _sourceChapters.indexWhere(
      (chapter) => chapter.itemId == _chapters[_index].itemId,
    );
    return sourceIndex >= 0 && sourceIndex < chapters.length ? sourceIndex : 0;
  }

  /// First number a chapter title carries: `第1章 …`, `001 …` and
  /// `麻衣风水师01` all yield `1`; a title without any number yields `null`.
  static int? _chapterOrdinal(String title) {
    final match = RegExp(r'\d+').firstMatch(title);
    return match == null ? null : int.tryParse(match.group(0)!);
  }

  /// `第一章合着，我是出生头子！？` / `001 合着，我是出生头子！？`
  /// both reduce to `合着，我是出生头子！？`.
  static String _chapterCore(String title) => title
      .trim()
      .replaceFirst(
        RegExp(
          r'^(?:第\s*[0-9零一二三四五六七八九十百千]+\s*[章节集回话]?|\d+)'
          r'\s*[、.，,：:·\-]?\s*',
        ),
        '',
      )
      .trim();

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    _outroNotice?.cancel();
    _stopNetworkWatch?.call();
    _syncShake(this);
    await _cancelSourceSelection();
    _unsubscribeOrder?.call();
    _unsubscribeOrder = null;
    AudioPreferences.instance.defaultVoice.removeListener(_defaultVoiceChanged);
    BookCoverPreferences.instance.removeListener(_coverPreferencesChanged);
    _discardNextAudio();
    _resetTrackRecovery(this);
    _unregisterFairMemoryFlush?.call();
    _unregisterFairMemoryFlush = null;
    ++_generation;
    _cancelTrackRequests();
    ++_seekGeneration;
    ++_settingsGeneration;
    _saveTimer?.cancel();
    _sleepTimer?.cancel();
    _sleepTimerTick?.cancel();
    _listenTime.stop();
    DesktopSystemSession.instance.removeListener(_systemSessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    AudioPreferences.instance.backgroundPlayback.removeListener(
      _preferencesChanged,
    );
    NativePlayer.clearRemoteCommandHandler(owner: _mediaOwner);
    ListeningSession.instance.clear();
    final saved = _persistProgress().catchError((Object _) {});
    final released = _releasePlayer();
    notifyListeners();
    // The foreground-service stop is best-effort: every other call site
    // fire-and-forgets it, and awaiting the platform reply here would block
    // session teardown forever if the platform never answers (engine
    // shutdown, or a widget test with no channel mock), which in turn
    // stalls the acquire queue waiting on close().
    unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    await Future.wait([saved, released]);
    // Views/sheets may still be detaching during close; their listenables
    // remain readable until they release this controller for collection.
  }
}

class _NextAudioChapter {
  _NextAudioChapter(this.itemId, this.toneId);
  final Set<String> attempts = {};

  final String itemId;
  final String toneId;
  late Future<AudioSource?> ready;
  NativePlayer? player;
  bool cancelled = false;
  DateTime? receivedAt;

  bool get isFresh =>
      receivedAt == null ||
      DateTime.now().difference(receivedAt!) <=
          _AudioPlaybackController._nextAudioFreshness;

  Future<void> dispose() async {
    cancelled = true;
    final unused = player;
    player = null;
    try {
      await unused?.dispose();
    } catch (_) {
      // The native player may already have released a failed allocation.
    }
  }
}
