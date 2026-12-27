part of '../../pages/audio_page.dart';

extension _LocalTranscriptPlayback on _AudioPlaybackController {
  Future<CachedAudioChapter?> _downloadedForTranscript(
    String item,
    String tone,
  ) => _validDownload(item, tone, bookId: _bookId);

  // Delay speculative model startup across rapid skips and lifecycle changes.
  void _scheduleAutoSpeech() {
    _autoSpeechTimer?.cancel();
    if (!_appActive ||
        !_wantPlay ||
        !_autoSpeechEligible ||
        _transcriptComplete ||
        _transcription.busy) {
      return;
    }
    final generation = _generation;
    _autoSpeechTimer = Timer(const Duration(milliseconds: 1000), () async {
      if (!_current(generation) || !_autoSpeechEligible) return;
      final local = await _downloadedForTranscript(
        _chapters[_index].itemId,
        _toneId,
      );
      if (!_current(generation)) return;
      await _recognizeLocal(generation, local, automatic: true);
    });
  }

  Future<void> _recognizeLocal(
    int generation,
    CachedAudioChapter? chapter, {
    bool automatic = false,
  }) async {
    if (automatic) await _transcription.refresh();
    if (!_current(generation) ||
        !_appActive ||
        _transcription.busy ||
        !_transcription.installed.value ||
        (automatic && (!_transcription.automatic.value || !_wantPlay))) {
      return;
    }
    if (_subtitles.isNotEmpty && !_subtitlesEstimated) {
      _transcription.status.value = '本章已有官方字幕';
      return;
    }
    final player = _player;
    final live = player?.transcriptPlayerId;
    if (chapter == null && (live == null || !_wantPlay)) {
      _transcription.status.value = '请播放支持识别的非加密音频';
      return;
    }
    void display(SubtitleTrack result) {
      if (!_current(generation, player) ||
          !_appActive ||
          result.isEmpty ||
          (_subtitles.isNotEmpty && !_subtitlesEstimated)) {
        return;
      }
      _subtitles = result;
      _subtitlesEstimated = true;
      _publishReadAlong();
      _publishListeningSession(playing: _player?.playing ?? false);
      _update(() {});
    }

    final result = chapter == null
        ? await _transcription.follow(
            playerId: live!,
            book: _bookId,
            item: _chapters[_index].itemId,
            tone: _toneId,
            position: _position.value,
            automatic: automatic,
            onPartial: display,
          )
        : await _transcription.read(
            chapter,
            cached: false,
            automatic: automatic,
            position: _position.value,
            onPartial: display,
          );
    if (_current(generation, player) && chapter != null && result.isNotEmpty) {
      _transcriptComplete = true;
    }
    display(result);
  }
}

extension _OfflineTranscriptOptions on _AudioPageState {
  Future<void> _showTranscriptOptions() async {
    final session = c;
    final task = session._transcription;
    final generation = session._generation;
    final chapter = session._chapters[session._index];
    final local = await session._downloadedForTranscript(
      chapter.itemId,
      session._toneId,
    );
    await task.refresh();
    if (!mounted ||
        !identical(session, _session) ||
        !session._current(generation)) {
      return;
    }
    await _showHomeStyleSheet<void>(
      (context) => ListenableBuilder(
        listenable: Listenable.merge([
          task.status,
          task.installed,
          task.automatic,
          session,
        ]),
        builder: (context, _) {
          final palette = HomePalette.of(context);
          final unavailable = switch (true) {
            _ when !session._current(generation) => '播放章节已变更，请重新打开',
            _ when session._loading => '正在载入本章，请稍后重试',
            _ when session._transcriptComplete => '本章已生成离线字幕',
            _
                when session._subtitles.isNotEmpty &&
                    !session._subtitlesEstimated =>
              '本章已有官方字幕',
            _
                when local == null &&
                    session._player?.transcriptPlayerId == null =>
              '当前来源不支持识别，请使用非加密音频',
            _ when local != null && local.keyHex.isNotEmpty => '暂不支持加密音频',
            _ => null,
          };
          return HomeSheetFrame(
            title: '离线识别字幕',
            children: [
              Text(
                chapter.title,
                style: TextStyle(
                  color: palette.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '在本机识别非加密音频，不上传音频。在线播放时跟随播放识别，已下载的章节优先识别当前位置。切章或离开前台时停止，保留已完成的片段。',
                style: TextStyle(color: palette.muted),
              ),
              if (unavailable != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(unavailable),
                ),
              if (task.installed.value)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自动识别无字幕章节'),
                  subtitle: const Text('仅在前台播放时运行，可能增加耗电'),
                  value: task.automatic.value,
                  onChanged: (value) async {
                    await task.setAutomatic(value);
                    if (value && session._current(generation)) {
                      session._scheduleAutoSpeech();
                    }
                  },
                ),
              if (task.status.value.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    task.status.value,
                    style: TextStyle(color: palette.accentText),
                  ),
                ),
              const SizedBox(height: 16),
              if (session._current(generation) && session._subtitles.isNotEmpty)
                TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    if (mounted && identical(session, _session)) {
                      unawaited(_showSubtitleSheet());
                    }
                  },
                  child: const Text('查看同步字幕'),
                ),
              if (task.busy)
                OutlinedButton(
                  onPressed: task.cancel,
                  child: const Text('停止任务'),
                )
              else if (!task.installed.value)
                FilledButton(
                  onPressed: unavailable == null ? task.install : null,
                  child: const Text('下载中文模型（约 42 MB）'),
                )
              else
                FilledButton(
                  onPressed: unavailable != null
                      ? null
                      : () => session._recognizeLocal(generation, local),
                  child: Text(local == null ? '边听边识别' : '识别本章'),
                ),
            ],
          );
        },
      ),
    );
  }
}
