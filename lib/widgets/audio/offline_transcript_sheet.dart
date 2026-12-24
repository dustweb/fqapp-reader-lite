part of '../../pages/audio_page.dart';

extension _LocalTranscriptPlayback on _AudioPlaybackController {
  Future<CachedAudioChapter?> _downloadedForTranscript(
    String item,
    String tone,
  ) async {
    final store = request.downloadStore ?? HiveAudioDownloadStore.instance;
    if (!store.isReady) return null;
    try {
      final local = await store.chapter(item, toneId: tone);
      if (local == null ||
          local.bookId != _bookId ||
          local.itemId != item ||
          local.toneId != tone) {
        return null;
      }
      return local;
    } catch (_) {
      return null;
    }
  }

  Future<void> _recognizeLocal(
    int generation,
    CachedAudioChapter chapter, {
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
    final result = await _transcription.read(
      chapter,
      cached: false,
      automatic: automatic,
    );
    if (!_current(generation) ||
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
            _ when session._subtitles is RecognizedTranscript => '本章已生成离线字幕',
            _
                when session._subtitles.isNotEmpty &&
                    !session._subtitlesEstimated =>
              '本章已有官方字幕',
            _ when local == null => '请先下载当前章节和音色的音频',
            _ when local.keyHex.isNotEmpty => '暂不支持加密音频',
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
                '使用 Vosk 中文小模型，在本机处理已下载的非加密音频。音频不会上传，识别结果缓存在本机。切章或离开前台会停止任务。',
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
                  onChanged: task.setAutomatic,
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
                  onPressed: unavailable != null || local == null
                      ? null
                      : () => session._recognizeLocal(generation, local),
                  child: const Text('识别本章'),
                ),
            ],
          );
        },
      ),
    );
  }
}
