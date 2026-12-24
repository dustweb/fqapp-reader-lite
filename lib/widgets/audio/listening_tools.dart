part of '../../pages/audio_page.dart';

extension _ListeningTools on _AudioPageState {
  Future<void> _showNetworkOptions() async {
    final session = c;
    final o = session._options;
    await showHomeSheet<void>(
      context: context,
      title: '预加载与备用音色',
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
      children: [
        StatefulBuilder(
          builder: (ctx, refresh) {
            void change(VoidCallback action) {
              refresh(action);
              session._watchPreloadNetwork();
              unawaited(
                o.save(session.request.bookId).then((ok) {
                  if (!ok && mounted) _bookmarkMessage('未能保存本书设置');
                }),
              );
            }

            return AudioSettingsCard(
              child: Column(
                children: [
                  SettingsRow(
                    icon: LucideIcons.download,
                    title: '预加载下一章',
                    subtitle: '提前 2 分钟准备，频繁缓冲时提前 4 分钟。切章后释放旧缓存，保留手动下载。',
                    trailing: SettingsSwitch(
                      value: o.preload,
                      semanticLabel: '预加载下一章',
                      onChanged: (v) => change(() => o.preload = v),
                    ),
                  ),
                  if (o.preload)
                    SettingsRow(
                      icon: LucideIcons.wifi,
                      title: '仅在 Wi-Fi 下预加载',
                      subtitle: '不限制正在播放的章节',
                      trailing: SettingsSwitch(
                        value: o.wifiOnly,
                        semanticLabel: '仅在 Wi-Fi 下预加载',
                        onChanged: (v) => change(() => o.wifiOnly = v),
                      ),
                    ),
                  SettingsRow(
                    icon: LucideIcons.volume_2,
                    title: '连播失败时尝试备用音色',
                    subtitle: '仅限自动选声，保留手动指定的音色',
                    trailing: SettingsSwitch(
                      value: o.backupTone,
                      semanticLabel: '连播失败时尝试备用音色',
                      onChanged: (v) => change(() => o.backupTone = v),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _bedtimeOptions(_AudioPlaybackController session) => StatefulBuilder(
    builder: (ctx, refresh) {
      final o = session._options;
      void change(VoidCallback action) {
        refresh(action);
        _syncFade(session);
        _syncShake(session);
        unawaited(
          o.save(session.request.bookId).then((ok) {
            if (!ok && mounted) _bookmarkMessage('未能保存睡前预设');
          }),
        );
      }

      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: AudioSettingsCard(
          child: Column(
            children: [
              SettingsRow(
                icon: LucideIcons.moon,
                title: '启动睡前模式',
                subtitle: '可在「续听与回溯」找回起点',
                value: '${o.bedtime} 分钟',
                onTap: () =>
                    Navigator.pop(ctx, SleepTimerChoice.minutes(o.bedtime)),
              ),
              Slider(
                min: 5,
                max: 120,
                divisions: 23,
                value: o.bedtime.toDouble(),
                onChanged: (n) => refresh(() => o.bedtime = n.round()),
                onChangeEnd: (n) => change(() => o.bedtime = n.round()),
              ),
              if (!isMediaDesktop)
                SettingsRow(
                  icon: LucideIcons.volume_2,
                  title: '最后 30 秒渐弱',
                  trailing: SettingsSwitch(
                    value: o.fade,
                    semanticLabel: '最后 30 秒渐弱',
                    onChanged: (v) => change(() => o.fade = v),
                  ),
                ),
              if (isAndroidPlatform)
                SettingsRow(
                  icon: LucideIcons.timer,
                  title: '摇一摇延长 5 分钟',
                  subtitle: '仅前台按分钟定时时生效',
                  trailing: SettingsSwitch(
                    value: o.shake,
                    semanticLabel: '摇一摇延长 5 分钟',
                    onChanged: (v) => change(() => o.shake = v),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );

  Future<void> _showListeningTools() async {
    final session = c;
    final id = session._bookId;
    final prefs = session._options;
    final history = await session._history
        .load(id)
        .catchError((Object _) => null);
    if (!mounted ||
        _session != session ||
        session._closed ||
        id != session._bookId) {
      return;
    }
    final marks = <AudioBookmark>[];
    final points = history?['listeningPoints'];
    final start = history?['lastSleepStart'];
    final raw = [
      if (start is Map) start,
      if (points is List) ...points.whereType<Map>(),
    ];
    for (final p in raw) {
      if (p['chapterId'] is! String ||
          p['toneId'] is! String ||
          p['position'] is! num ||
          p['time'] is! int) {
        continue;
      }
      final value = p['position'] as num;
      if (!value.isFinite || value < 0 || value > 864000) continue;
      marks.add(
        AudioBookmark(
          bookId: id,
          chapterId: p['chapterId'],
          title: p['chapterTitle']?.toString() ?? '未命名章节',
          toneId: p['toneId'],
          position: Duration(milliseconds: (value * 1000).round()),
          createdAt: p['time'],
          note: identical(p, start)
              ? '上次睡前起点'
              : p['label']?.toString() ?? '上次收听',
        ),
      );
    }
    final selected = await showHomeSheet<AudioBookmark>(
      context: context,
      title: '续听与回溯',
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
      children: [
        StatefulBuilder(
          builder: (ctx, refresh) {
            void change(VoidCallback action) {
              refresh(action);
              unawaited(
                prefs.save(session.request.bookId).then((ok) {
                  if (!ok && mounted) _bookmarkMessage('未能保存本书设置');
                }),
              );
            }

            return AudioSettingsCard(
              child: Column(
                children: [
                  SettingsRow(
                    icon: LucideIcons.rewind,
                    title: '暂停 5 分钟后回退',
                    subtitle: '仅本书，下次开始听时生效',
                    value: prefs.rewind == 0 ? '关闭' : '${prefs.rewind} 秒',
                  ),
                  Slider(
                    min: 0,
                    max: 60,
                    divisions: 60,
                    value: prefs.rewind.toDouble(),
                    onChanged: (n) => refresh(() => prefs.rewind = n.round()),
                    onChangeEnd: (n) => change(() => prefs.rewind = n.round()),
                  ),
                  SettingsRow(
                    icon: LucideIcons.captions,
                    title: '回到句首',
                    subtitle: '有同步字幕时最多再回退 8 秒',
                    trailing: SettingsSwitch(
                      value: prefs.snap,
                      semanticLabel: '回到句首',
                      onChanged: (v) => change(() => prefs.snap = v),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 16, 4, 8),
          child: Text('最近听点'),
        ),
        if (marks.isEmpty) const Text('暂停、切章或大幅跳转后会保留最近 10 个位置。'),
        for (final mark in marks)
          SettingsRow(
            icon: LucideIcons.rewind,
            title: mark.title,
            subtitle: '${mark.note} · ${formatAudioTime(mark.position)}',
            onTap: () => Navigator.pop(context, mark),
          ),
      ],
    );
    if (selected != null && mounted && _session == session) {
      await _goToMark(session, selected);
    }
  }
}
