import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/reading_stats.dart';
import '../wenku/reading_charts.dart';

/// One bar per calendar day, including days with no measured time.
class ExpressiveReadingBars extends StatelessWidget {
  const ExpressiveReadingBars({
    super.key,
    required this.dates,
    required this.minutes,
    required this.selected,
    required this.onSelected,
  });
  final List<DateTime> dates;
  final List<double> minutes;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final days = minutes.length;
    final active = minutes.where((m) => m > 0).length;
    final total = minutes.fold(0.0, (sum, m) => sum + m);
    final peak = minutes.fold(1.0, (n, m) => m > n ? m : n);
    String label(int i) => '${dates[i].month}/${dates[i].day}';
    String spoken(int i) => '${label(i)} ${formatReadingDuration(minutes[i])}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.25,
              child: ReadingActivityRing(ratio: active / days, size: 54),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '近 $days 天读了 $active 天',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    '共 ${formatReadingDuration(total)}',
                    style: TextStyle(color: c.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 132,
          child: LayoutBuilder(
            builder: (context, box) {
              final unit = box.maxWidth / days;
              void select(int i) {
                if (i != selected) onSelected(i);
              }

              return Semantics(
                label: '每日阅读时长',
                value: spoken(selected),
                increasedValue: selected + 1 < days
                    ? spoken(selected + 1)
                    : null,
                decreasedValue: selected > 0 ? spoken(selected - 1) : null,
                onIncrease: selected + 1 < days
                    ? () => select(selected + 1)
                    : null,
                onDecrease: selected > 0 ? () => select(selected - 1) : null,
                child: BarChart(
                  BarChartData(
                    minY: 0,
                    maxY: peak,
                    alignment: BarChartAlignment.spaceAround,
                    borderData: FlBorderData(show: false),
                    titlesData: const FlTitlesData(show: false),
                    gridData: const FlGridData(show: false),
                    barTouchData: BarTouchData(
                      handleBuiltInTouches: false,
                      allowTouchBarBackDraw: true,
                      touchExtraThreshold: EdgeInsets.symmetric(
                        horizontal: unit * .19,
                      ),
                      touchCallback: (event, response) {
                        final i = response?.spot?.touchedBarGroupIndex;
                        if (event is FlTapUpEvent && i != null && i < days) {
                          select(i);
                        }
                      },
                    ),
                    barGroups: [
                      for (var i = 0; i < days; i++)
                        BarChartGroupData(
                          x: i,
                          barRods: [
                            BarChartRodData(
                              toY: minutes[i],
                              width: unit * .64,
                              color: i == selected ? c.primary : c.secondary,
                              backDrawRodData: BackgroundBarChartRodData(
                                show: true,
                                toY: peak,
                                color: i == selected
                                    ? c.primaryContainer
                                    : c.surfaceContainerHighest,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                  duration: const Duration(milliseconds: 220),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [Text(label(0)), Text(label(days ~/ 2)), const Text('今天')],
        ),
      ],
    );
  }
}
