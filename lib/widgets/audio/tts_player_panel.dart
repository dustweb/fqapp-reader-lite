part of '../../pages/tts_player_page.dart';

enum _Panel { chapters, timer, engine, roles }

/// A compact popover above the transport. Keep the active session and its
/// controls accessible while previewing the chapter list or cast.
class _PlayerPanel extends StatelessWidget {
  const _PlayerPanel({
    super.key,
    required this.panel,
    required this.tts,
    required this.dismiss,
    required this.directory,
    required this.timer,
    required this.switchEngine,
    required this.openRoles,
  });

  final _Panel panel;
  final SystemTtsPlayback tts;
  final VoidCallback dismiss, directory, timer;
  final VoidCallback? switchEngine;
  final ValueChanged<String?> openRoles;

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final roles = tts.roles;
    final names = panel == _Panel.roles && roles != null
        ? [NarrationRoles.narrator, ...roles.cast]
        : const <String>[];
    final duration = MediaQuery.disableAnimationsOf(context) || p.eink
        ? Duration.zero
        : const Duration(milliseconds: 240);

    Widget action(
      String title,
      VoidCallback? callback, {
      bool selected = false,
      IconData? icon,
      String? note,
    }) {
      final color = selected ? p.onAccent : p.ink;
      return Semantics(
        selected: selected,
        child: TextButton(
          style: TextButton.styleFrom(
            backgroundColor: selected ? _accent(p) : p.soft,
            foregroundColor: color,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: p.eink ? BorderSide(color: p.ink) : BorderSide.none,
            ),
          ),
          onPressed: callback == null
              ? null
              : () {
                  dismiss();
                  if (!tts.closed) callback();
                },
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16),
                const SizedBox(width: 8),
              ],
              Flexible(
                fit: note == null ? FlexFit.loose : FlexFit.tight,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              if (note != null) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 11,
                      color: color.withValues(alpha: .76),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    Widget group(List<Widget> children) => Row(
      spacing: 8,
      children: [for (final child in children) Expanded(child: child)],
    );

    Widget list(int count, IndexedWidgetBuilder itemBuilder) => ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 188),
      child: ListView.separated(
        primary: false,
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: count,
        itemBuilder: itemBuilder,
        separatorBuilder: (_, _) => const SizedBox(height: 6),
      ),
    );

    void open(int index) {
      if (index != tts.directoryIndex &&
          index >= 0 &&
          index < tts.directory.length) {
        tts.openDirectoryEntry(index);
      }
    }

    final start = math.max(
      0,
      math.min(tts.directoryIndex - 1, tts.directory.length - 4),
    );
    const presets = [0, 5, 10, 15, 30, 60, 90, 180];
    Widget minute(int n) {
      final choice = n == 0
          ? const SleepTimerChoice.off()
          : SleepTimerChoice.minutes(n);
      return action(
        n == 0 ? '关闭' : '$n 分钟',
        () => tts.setSleepTimer(choice),
        selected: choice == tts.sleepChoice,
      );
    }

    final (title, detail) = switch (panel) {
      _Panel.chapters => (
        '章节目录',
        '${tts.directoryIndex + 1}/${tts.directory.length}',
      ),
      _Panel.timer => (
        '定时关闭',
        sleepTimerLabel(
          chapters: tts.sleepChoice.chapters,
          remaining: tts.sleepRemaining,
        ),
      ),
      _Panel.engine => ('朗读引擎', '${tts.rate.toStringAsFixed(1)}×'),
      _Panel.roles => (
        '本章角色',
        roles?.enabled == true ? '${roles!.lines.length} 句对话' : '未启用',
      ),
    };

    return TweenAnimationBuilder<double>(
      duration: duration,
      tween: Tween(begin: 0, end: 1),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Transform.translate(
        offset: Offset(0, 18 * (1 - t)),
        child: Opacity(opacity: t, child: child),
      ),
      child: Material(
        color: p.surface.withValues(alpha: p.eink ? 1 : .98),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.line),
        ),
        clipBehavior: Clip.antiAlias,
        elevation: p.eink ? 0 : 12,
        shadowColor: Colors.black26,
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        color: p.ink,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(detail, style: TextStyle(fontSize: 12, color: p.muted)),
                ],
              ),
              if (panel == _Panel.chapters) ...[
                list(math.min(4, tts.directory.length), (context, j) {
                  final i = j + start;
                  return action(
                    tts.directory[i].title,
                    tts.loading ? null : () => open(i),
                    selected: i == tts.directoryIndex,
                    icon: i == tts.directoryIndex
                        ? LucideIcons.audio_lines
                        : LucideIcons.book_open,
                  );
                }),
                group([
                  action(
                    '上一章',
                    tts.directoryIndex > 0 && !tts.loading
                        ? () => open(tts.directoryIndex - 1)
                        : null,
                  ),
                  action('完整目录', directory),
                  action(
                    '下一章',
                    tts.directoryIndex + 1 < tts.directory.length &&
                            !tts.loading
                        ? () => open(tts.directoryIndex + 1)
                        : null,
                  ),
                ]),
              ],
              if (panel == _Panel.timer) ...[
                for (final row in [0, 4])
                  group([for (final n in presets.skip(row).take(4)) minute(n)]),
                group([
                  action(
                    '听完本章',
                    () => tts.setSleepTimer(
                      const SleepTimerChoice.endOfChapter(),
                    ),
                    selected: tts.sleepAtChapterEnd,
                  ),
                  action('自定义', timer),
                ]),
              ],
              if (panel == _Panel.engine) ...[
                action(
                  tts.isHttpTts ? tts.httpRule!.name : tts.engine ?? '系统朗读',
                  () => showTtsLiveControlSheet(context, tts),
                  icon: LucideIcons.audio_lines,
                  note: '当前',
                  selected: true,
                ),
                if (switchEngine != null)
                  action('切换播放引擎', switchEngine, icon: LucideIcons.repeat),
                action(
                  '引擎设置',
                  () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => tts.isHttpTts
                          ? const LegadoHttpTtsPage()
                          : const SystemTtsSettingsPage(),
                    ),
                  ),
                  icon: LucideIcons.settings,
                ),
              ],
              if (panel == _Panel.roles && roles != null) ...[
                list(names.length, (_, i) {
                  final name = names[i];
                  return action(
                    name,
                    () => openRoles(name),
                    icon: LucideIcons.user,
                    note:
                        roles.voices[name] ?? NarrationRoles.inheritLabel(name),
                  );
                }),
                action('完整角色页', () => openRoles(null), icon: LucideIcons.users),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
