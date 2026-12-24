part of '../pages/audio_page.dart';

extension _SkipActions on _AudioPlaybackController {
  AudioSkipPoints _effectiveOutro(bool smart) {
    if (_skipOutroFired) return AudioSkipPoints.none;
    if (_skipPoints.outroSeconds > 0 || !smart) return _skipPoints;
    final seek = _outroSeek;
    if (seek != null &&
        seek.generation == _generation &&
        _detected.atOutro(seek.target, _duration)) {
      return AudioSkipPoints.none;
    }
    return _detected;
  }

  void _scheduleDownloadMatch() {
    if (_closed ||
        _loading ||
        !_smartSkip ||
        _index < 1 ||
        _activeIndex != _index ||
        _index >= _chapters.length ||
        _duration.inSeconds < 60 ||
        _matchingGeneration == _generation ||
        _detectedGeneration == _generation) {
      return;
    }
    _matchingGeneration = _generation;
    unawaited(_matchDownloads(_generation, _chapters[_index].itemId, _toneId));
  }

  Future<void> _matchDownloads(int generation, String item, String tone) async {
    final before = _chapters[_index - 1].itemId;
    final tracks = await Future.wait([
      _downloadedForTranscript(before, tone),
      _downloadedForTranscript(item, tone),
    ]);
    final a = tracks.first, b = tracks.last;
    if (!_current(generation) ||
        a == null ||
        b == null ||
        a.keyHex.isNotEmpty ||
        b.keyHex.isNotEmpty) {
      return;
    }
    final points = await matchLocalAudio(a.filePath, b.filePath, _duration);
    if (!_current(generation) ||
        !_smartSkip ||
        !points.isActive ||
        _index < 1 ||
        _index >= _chapters.length ||
        _chapters[_index - 1].itemId != before ||
        _toneId != tone ||
        _chapters[_index].itemId != item) {
      return;
    }
    if (_detectedGeneration != generation &&
        (_originalSubtitles.isEmpty || _subtitlesEstimated)) {
      _detected = points;
      _detectedGeneration = generation;
    }
  }

  void _notifySkip(Duration from, Duration to, {int? outroEvent}) {
    final outro = outroEvent != null;
    final seconds = (to - from).inSeconds;
    if (seconds <= 0 || !_appActive || _onSkip == null) return;
    final item = _chapters[_index].itemId,
        book = _bookId,
        generation = _generation;
    // The prior chapter's undo takes precedence over a consecutive intro.
    if (!outro &&
        _outroNotice?.isActive == true &&
        _lastAdvanceGeneration == generation &&
        _outroNoticeGeneration == _advanceOrigin) {
      return;
    }
    _outroNotice?.cancel();
    if (outro) {
      _outroNoticeGeneration = generation;
      _outroNotice = Timer(
        const Duration(seconds: 6),
        () => _outroNoticeGeneration = null,
      );
    }
    final seek = _manualSeekRevision;
    final playing = _wantPlay;
    final pause = _pauseRevision;
    final timer = _sleepChoice;
    final revision = _sleepRevision;
    void restoreTimer() {
      if (outro) _undoOutroEvent = outroEvent;
      if (outro && timer.chapters != null && revision == _sleepRevision) {
        _applySleepTimerChoice(this, timer, automatic: true);
      }
    }

    final message = '已跳过${outro ? "片尾" : "片头"} $seconds 秒';
    _onSkip!(message, () async {
      if (_closed || book != _bookId || seek != _manualSeekRevision) return;
      final index = _nullableChapterIndex(item);
      if (index == null) return;
      if (_generation == generation && _index == index && _ready) {
        _skipOutroFired = outro;
        restoreTimer();
        await _seekTo(from);
        if (outro &&
            playing &&
            pause == _pauseRevision &&
            _current(generation) &&
            !_wantPlay &&
            !_completed) {
          await _togglePlayback();
        }
      } else if (outro &&
          _lastAdvanceGeneration == _generation &&
          _index == index + 1 &&
          _advanceOrigin == generation) {
        _outroNotice?.cancel();
        restoreTimer();
        await _openChapter(
          index,
          position: from,
          skipIntro: false,
          autoplay: _wantPlay,
          replayOutro: true,
        );
      }
    });
  }
}

extension _SkipMessage on _AudioPageState {
  void _displaySkip(String text, Future<void> Function() undo) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.removeCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            if (mounted) unawaited(undo());
          },
        ),
      ),
    );
  }
}
