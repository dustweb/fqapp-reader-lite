import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/related_series.dart';
import 'package:fqapp/services/drama_calendar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/widgets/home/home_sheet.dart';
import 'package:fqapp/widgets/player/related_series_sheet.dart';

void main() {
  test('explicit release schedule applies only to announced titles', () {
    final rows = RelatedSeries.fromPayload({
      'data': [
        {
          'video_data': [
            {
              'series_id': '2',
              'title': '甲',
              'content_type': 1007,
              'schedule_publish_time': 0,
              'expected_publish_time': 2000000000,
            },
            {
              'series_id': '3',
              'title': '乙',
              'content_type': 1,
              'disable_play': 1,
              'schedule_publish_time': 2000000000,
            },
            {'series_id': '4', 'title': '丙', 'content_type': 1002},
          ],
        },
      ],
    }, currentSeriesId: '1');
    expect(rows.first.scheduledAt?.millisecondsSinceEpoch, 2000000000000);
    expect(rows.first.kind, 'manju');
    expect(rows.skip(1).every((row) => row.scheduledAt == null), isTrue);
  });

  test('only unambiguous season ordinals change server order', () {
    List<RelatedSeries> parse(Object? n) => RelatedSeries.fromPayload({
      'data': [
        {
          'video_data': [
            {'series_id': '33', 'title': '同名', 'season_number': 3},
            {
              'series_id': '22',
              'title': '同名',
              'season_number': n,
              'disable_play': true,
            },
          ],
        },
      ],
    }, currentSeriesId: '11');
    expect(parse(2).first.id, '22');
    expect(parse(2).first.unavailable, isTrue);
    expect(parse(null).first.id, '33');
    expect(parse(3).first.id, '33');
  });
  test(
    'official plan cell preserves series IDs and excludes unrelated videos',
    () {
      final fixture =
          jsonDecode(
                File('test/fixtures/series_related.json').readAsStringSync(),
              )
              as Map<String, dynamic>;
      final entries = RelatedSeries.fromPayload(
        fixture['response'] as Map<String, dynamic>,
        currentSeriesId: fixture['series_id'] as String,
      );
      expect(entries.map((entry) => entry.id), [
        '7612345678901234568',
        '7612345678901234569',
        '7612345678901234570',
      ]);
      expect(entries.first.episodeCount, 36);
      expect(entries[1].unavailable, isTrue);
      expect(entries[2].kind, 'manju');
    },
  );

  test(
    'same-series availability is driven by the album relation, not recommendations',
    () {
      SeriesDetail detail(dynamic relation) => SeriesDetail.fromPayload({
        'code': 0,
        'data': {
          'video_data': {'related_album_id': relation},
        },
      });
      expect(detail('7612345678901234567').hasRelatedSeries, isTrue);
      for (final relation in [null, '', 'bad', 0, -1]) {
        expect(detail(relation).hasRelatedSeries, isFalse);
      }
    },
  );

  testWidgets(
    'unavailable seasons cannot be selected and retry keeps exact target',
    (tester) async {
      var attempts = 0;
      RelatedSeries? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showModalBottomSheet<RelatedSeries>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => RelatedSeriesSheet(
                    seriesId: '1',
                    loader: (_) async {
                      if (++attempts == 1) {
                        throw const FormatException('bad response');
                      }
                      return const [
                        RelatedSeries(id: '2', title: '下一季'),
                        RelatedSeries(id: '3', title: '待上线', unavailable: true),
                      ];
                    },
                  ),
                );
              },
              child: const Text('选系列'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('选系列'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('待上线'));
      await tester.pumpAndSettle();
      expect(selected, isNull);
      await tester.tap(find.text('下一季'));
      await tester.pumpAndSettle();
      expect(selected?.id, '2');
    },
  );

  testWidgets('closing while loading ignores a late response', (tester) async {
    final pending = Completer<List<RelatedSeries>>();
    await tester.pumpWidget(
      MaterialApp(
        home: RelatedSeriesSheet(seriesId: '1', loader: (_) => pending.future),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete(const [RelatedSeries(id: '2', title: '下一季')]);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'scheduled entry asks before reserving and never starts playback',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final future = DateTime.now().add(const Duration(days: 2));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RelatedSeriesBlock(
              seriesId: '1',
              onSelected: (_) => fail('scheduled titles are not playable'),
              loader: (_) async => [
                RelatedSeries(
                  id: '2',
                  title: '新剧',
                  scheduledAt: future,
                  unavailable: true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('预约上线提醒'));
      await tester.pumpAndSettle();
      expect(DramaCalendar.instance.entries, isEmpty);
      await tester.tap(find.text('预约提醒'));
      await tester.pumpAndSettle();
      expect(DramaCalendar.instance.entries.single.remind, isTrue);
      expect(DramaCalendar.instance.entries.single.id, '2');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('related seasons render as a two-column grid', (tester) async {
    // 官方 `catalogdialog/view/s` 的双列形态（`enableDoubleRow`）：前三项应有
    // 两个落在同一行，且卡片带「共 N 集」。
    await tester.pumpWidget(
      MaterialApp(
        home: RelatedSeriesSheet(
          seriesId: '1',
          loader: (_) async => const [
            RelatedSeries(id: '2', title: '第二季', episodeCount: 96),
            RelatedSeries(id: '3', title: '第三季', episodeCount: 96),
            RelatedSeries(id: '4', title: '第四季', episodeCount: 96),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 独立弹层统一走 HomeSheetFrame：标题、Lucide 关闭键都由 frame 提供。
    expect(find.byType(HomeSheetFrame), findsOneWidget);
    expect(find.text('同系列剧'), findsOneWidget);
    expect(find.byIcon(LucideIcons.x), findsOneWidget);

    final first = tester.getTopLeft(
      find.byKey(const ValueKey('related-series-2')),
    );
    final second = tester.getTopLeft(
      find.byKey(const ValueKey('related-series-3')),
    );
    expect(second.dy, closeTo(first.dy, 0.5), reason: '前两张卡应在同一行');
    expect(second.dx, greaterThan(first.dx), reason: '第二张卡应在其右侧');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the player side panel matches the episode drawer geometry', (
    tester,
  ) async {
    // 横屏的「同系列」和选集抽屉/视频设置同一块矩形：贴右缘、宽 1/3 屏、
    // 全高；深色底上是白字卡片，不再是一张白弹层。
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    RelatedSeries? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                picked = await RelatedSeriesSheet.showSidePanel(
                  context,
                  '1',
                  loader: (_) async => const [
                    RelatedSeries(id: '2', title: '第二季', episodeCount: 96),
                    RelatedSeries(id: '3', title: '第三季', episodeCount: 96),
                  ],
                ),
            child: const Text('同系列'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('同系列'));
    // 先起一帧让路由动画开始，再走满 200ms 滑入（否则量到的是入场位移）。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();

    final panel = tester.getRect(
      find.byKey(const ValueKey('player-side-panel')),
    );
    expect(panel.right, closeTo(800, .5));
    expect(panel.width, closeTo(800 / 3, .5));
    expect(panel.height, closeTo(600, .5));
    expect(find.text('同系列剧'), findsOneWidget);
    final title = tester.widget<Text>(find.text('第二季'));
    expect(title.style?.color, Colors.white);
    await tester.tap(find.byKey(const ValueKey('related-series-2')));
    await tester.pumpAndSettle();
    expect(picked?.id, '2');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'embedded block reports the pick to its host instead of popping',
    (tester) async {
      // 选集弹层内嵌形态（官方 catalogdialog/view/s）：区块不自己开/关弹层，
      // 选中就把条目交给宿主的 onSelected。
      RelatedSeries? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RelatedSeriesBlock(
              seriesId: '1',
              loader: (_) async => const [
                RelatedSeries(id: '2', title: '第二季', episodeCount: 96),
              ],
              onSelected: (entry) => picked = entry,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('related-series-block')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('related-series-2')));
      await tester.pumpAndSettle();
      expect(picked?.id, '2');
      expect(
        find.byKey(const ValueKey('related-series-block')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
