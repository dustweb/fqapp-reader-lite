import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/listening_stats.dart';
import '../../services/audio_time_format.dart';
import '../../services/library_store.dart';
import '../home/home_design.dart';
import '../home/home_sheet.dart';
import '../settings/settings_widgets.dart';
import 'audio_quick_rows.dart';

Future<void> showListeningStats(BuildContext context) {
  final store = LibraryStore.instance;
  final stats = ListeningStats(
    history: store.historySnapshot(),
    times: store.readTimeSnapshot(),
    kinds: store.readTimeKindSnapshot(),
    today: DateTime.now(),
  );
  return showHomeSheet<void>(
    context: context,
    title: '听书统计',
    contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
    children: [ListeningStatsBody(stats: stats)],
  );
}

class ListeningStatsBody extends StatelessWidget {
  const ListeningStatsBody({super.key, required this.stats});
  final ListeningStats stats;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final peak = stats.week.fold<int>(
      1,
      (best, day) => day.seconds > best ? day.seconds : best,
    );
    String duration(int value) => formatAudioTime(Duration(seconds: value));
    String two(int n) => n.toString().padLeft(2, '0');
    String date(DateTime d) => '${d.month}/${d.day}';
    Widget heading(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 10),
      child: Text(
        label,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 15,
          color: palette.ink,
        ),
      ),
    );
    Widget detail(String text) =>
        Text(text, style: TextStyle(fontSize: 13, color: palette.muted));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AudioSettingsCard(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                detail('今日听书'),
                Text(
                  duration(stats.week.last.seconds),
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    color: palette.accentText,
                  ),
                ),
                const SizedBox(height: 6),
                detail(
                  '累计 ${duration(stats.total)}  ·  听完 ${stats.completed} 章',
                ),
                const SizedBox(height: 14),
                for (final day in stats.week)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 58,
                          child: detail(
                            day == stats.week.last ? '今天' : date(day.date),
                          ),
                        ),
                        Expanded(
                          child: LinearProgressIndicator(
                            value: day.seconds / peak,
                            minHeight: 7,
                            borderRadius: BorderRadius.circular(4),
                            color: palette.accentText,
                            backgroundColor: palette.line,
                          ),
                        ),
                        const SizedBox(width: 10),
                        detail(duration(day.seconds)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        heading('最近收听'),
        if (stats.recent.isEmpty)
          detail('听书后会在这里显示最近收听的书籍。')
        else
          AudioSettingsCard(
            child: Column(
              children: [
                for (final book in stats.recent)
                  SettingsRow(
                    icon: LucideIcons.headphones,
                    title: book.title,
                    subtitle: [
                      if (book.chapter.isNotEmpty) book.chapter,
                      '听完 ${book.count} 章',
                    ].join(' · '),
                  ),
              ],
            ),
          ),
        heading('睡眠定时记录'),
        if (stats.stops.isEmpty)
          detail('定时自动停止播放后会在这里留下记录。')
        else
          AudioSettingsCard(
            child: Column(
              children: [
                for (final stop in stats.stops.take(10))
                  SettingsRow(
                    icon: LucideIcons.timer,
                    title: stop.title,
                    subtitle:
                        '${date(stop.at)} ${two(stop.at.hour)}:${two(stop.at.minute)} · ${stop.label}\n${stop.chapter}  ${duration(stop.seconds)}',
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
