part of '../../pages/audio_page.dart';

extension _AudioBookmarks on _AudioPageState {
  Widget _bookmarkButton(Color color) => IconButton(
    key: const ValueKey('audio_add_bookmark'),
    tooltip: '添加听书书签',
    icon: Icon(LucideIcons.bookmark_plus, size: 20, color: color),
    onPressed: c._ready && !c._advancing && c._stagedSelection == null
        ? _addBookmark
        : null,
  );

  Future<void> _addBookmark() async {
    final session = c;
    final player = session._player;
    if (!session._ready ||
        player == null ||
        session._activeIndex != session._index ||
        session._advancing ||
        session._stagedSelection != null) {
      return;
    }
    // 在任何异步读写之前，固定点击瞬间的音轨、位置和字幕。
    final chapter = session._chapters[session._index];
    final time = _AudioPlaybackController._boundedPosition(
      player.position,
      session._duration,
    );
    final mark = AudioBookmark(
      bookId: session._bookId,
      chapterId: chapter.itemId,
      title: chapter.title,
      toneId: session._toneId,
      position: time,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      excerpt: session._subtitles.cueAt(time)?.text.trim() ?? '',
    );
    try {
      final added = await AudioBookmarkStore.add(mark);
      if (!mounted || _session?._bookId != mark.bookId) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '${added ? '已添加书签' : '已有书签'} · ${formatAudioTime(time)}',
            ),
            action: SnackBarAction(
              label: '查看',
              onPressed: () {
                if (mounted && _session?._bookId == mark.bookId) {
                  unawaited(_showBookmarks());
                }
              },
            ),
          ),
        );
    } catch (_) {
      if (mounted) _bookmarkMessage('书签保存失败，请重试');
    }
  }

  void _bookmarkMessage(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _showBookmarks() async {
    final session = c;
    final bookId = session._bookId;
    final mark = await _showHomeStyleSheet<AudioBookmark>(
      (_) => _AudioBookmarksSheet(bookId: bookId),
    );
    if (mark != null) await _goToMark(session, mark);
  }

  Future<void> _goToMark(
    _AudioPlaybackController session,
    AudioBookmark mark,
  ) async {
    final bookId = mark.bookId;
    if (!mounted ||
        !identical(_session, session) ||
        session._closed ||
        session._bookId != bookId) {
      return;
    }
    final index = session._nullableChapterIndex(mark.chapterId);
    if (index == null) {
      _bookmarkMessage('当前目录中找不到这一章');
      return;
    }
    if (session._stagedSelection != null || session._switchingVersion) {
      _bookmarkMessage('正在切换声音，请稍后重试');
      return;
    }
    if (index == session._index &&
        session._ready &&
        session._toneId == mark.toneId) {
      await session._seekTo(mark.position);
      return;
    }
    // 不同音色的时间轴不可互换。先确认原音轨仍可用，再释放当前播放器。
    final generation = session._generation;
    final seekGeneration = session._seekGeneration;
    final AudioSource source;
    try {
      source = await session._selectionSource(
        AudioSourceChoice(
          workId: session._sourceWorkId,
          kind: session._mode == 'narrator'
              ? AudioSourceKind.narrator
              : AudioSourceKind.intelligent,
          bookId: bookId,
          toneId: mark.toneId,
        ),
        mark.chapterId,
      );
      _AudioPlaybackController._validateAudioSource(source, mark.chapterId);
      if (source.toneId != mark.toneId) throw StateError('声音已变更');
    } catch (_) {
      if (mounted && session._current(generation)) {
        _bookmarkMessage('暂时无法获取书签对应的声音');
      }
      return;
    }
    if (!mounted ||
        !identical(_session, session) ||
        !session._current(generation) ||
        session._seekGeneration != seekGeneration ||
        session._stagedSelection != null ||
        session._bookId != bookId) {
      return;
    }
    final target = session._nullableChapterIndex(mark.chapterId);
    if (target == null) return;
    await session._openChapter(
      target,
      position: mark.position,
      resolvedSource: source,
      toneId: mark.toneId == session._toneId ? null : mark.toneId,
      autoplay: session._wantPlay,
      skipIntro: false,
    );
  }
}

class _AudioBookmarksSheet extends StatefulWidget {
  const _AudioBookmarksSheet({required this.bookId});
  final String bookId;

  @override
  State<_AudioBookmarksSheet> createState() => _AudioBookmarksSheetState();
}

class _AudioBookmarksSheetState extends State<_AudioBookmarksSheet> {
  late Future<List<AudioBookmark>> _marks = AudioBookmarkStore.load(
    widget.bookId,
  );
  String? _error;

  Future<void> _change(AudioBookmark mark, {required bool delete}) async {
    if (delete) {
      final confirmed = await confirmArchiveAction(
        context,
        title: '删除听书书签？',
        message: '${mark.title} · ${formatAudioTime(mark.position)}',
        confirmLabel: '删除书签',
      );
      if (!confirmed || !mounted) return;
    }
    var note = mark.note;
    if (!delete) {
      final saved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text('书签备注 · ${formatAudioTime(mark.position)}'),
          content: TextFormField(
            autofocus: true,
            initialValue: note,
            maxLength: 300,
            maxLines: 3,
            decoration: const InputDecoration(hintText: '写下想记住的内容'),
            onChanged: (value) => note = value,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (saved != true || !mounted) return;
    }
    try {
      if (delete) {
        await AudioBookmarkStore.remove(mark);
      } else {
        await AudioBookmarkStore.updateNote(mark, note);
      }
      if (mounted) _reload();
    } catch (_) {
      if (mounted) setState(() => _error = '书签更新失败，请重试');
    }
  }

  void _reload() => setState(() {
    _error = null;
    _marks = AudioBookmarkStore.load(widget.bookId);
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return FutureBuilder<List<AudioBookmark>>(
      future: _marks,
      builder: (context, snapshot) => HomeSheetFrame(
        title: '听书书签',
        children: [
          if (_error != null) Text(_error!),
          if (snapshot.hasError)
            TextButton(onPressed: _reload, child: const Text('读取失败，点此重试'))
          else if (!snapshot.hasData)
            const LinearProgressIndicator()
          else if (snapshot.requireData.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                '点击听书页右上角的书签按钮，记下当前播放位置',
                style: TextStyle(color: palette.muted),
              ),
            )
          else
            for (final mark in snapshot.requireData)
              ListTile(
                contentPadding: EdgeInsets.zero,
                onTap: () => Navigator.pop(context, mark),
                title: Text(
                  mark.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: palette.ink),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      formatAudioTime(mark.position),
                      style: TextStyle(color: palette.accentText),
                    ),
                    if (mark.note.isNotEmpty || mark.excerpt.isNotEmpty)
                      Text(
                        mark.note.isEmpty ? mark.excerpt : mark.note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.muted),
                      ),
                  ],
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '编辑备注',
                      icon: Icon(
                        LucideIcons.pencil,
                        size: 18,
                        color: palette.muted,
                      ),
                      onPressed: () => _change(mark, delete: false),
                    ),
                    IconButton(
                      tooltip: '删除书签',
                      icon: Icon(
                        LucideIcons.trash,
                        size: 18,
                        color: palette.muted,
                      ),
                      onPressed: () => _change(mark, delete: true),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
