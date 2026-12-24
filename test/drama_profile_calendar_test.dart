import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/drama_cast_index.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/pages/drama_calendar_page.dart';
import 'package:fqapp/pages/drama_cast_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/drama_calendar.dart';
import 'package:fqapp/widgets/home/home_back_button.dart';
import 'package:fqapp/widgets/drama_artwork.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> narrow(WidgetTester tester, Widget page) async {
    await tester.binding.setSurfaceSize(const Size(320, 880));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.8)),
          child: child!,
        ),
        home: page,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'filter by day and reminder together, unreserve, reset and remove',
    (tester) async {
      final cal = DramaCalendar.instance;
      await cal.reserve(DramaRelease('21', '南城来信', DateTime(2090, 3, 8, 12)));
      await cal.reserve(DramaRelease('22', '春天', DateTime(2090, 3, 9, 20)));
      await cal.toggle('22');
      await tester.pumpWidget(const MaterialApp(home: DramaCalendarPage()));
      await tester.pumpAndSettle();
      expect(find.text('南城来信'), findsOneWidget);
      expect(find.byType(HomeBackButton), findsOneWidget);
      final cover = tester.getRect(find.byType(DramaArtwork).first);
      final titleX = tester.getTopLeft(find.text('南城来信')).dx;
      await tester.tap(find.text('09'));
      await tester.pumpAndSettle();
      expect(find.text('南城来信'), findsNothing);
      expect(find.text('春天'), findsOneWidget);
      await tester.tap(find.text('已预约 1'));
      await tester.pumpAndSettle();
      expect(find.text('春天'), findsNothing);
      await tester.tap(find.text('查看全部'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('预约'));
      await tester.pumpAndSettle();
      expect(find.text('已预约 2'), findsOneWidget);
      await tester.tap(find.text('已预约').first);
      await tester.pumpAndSettle();
      expect(cal.entries.first.remind, isFalse);
      await tester.tap(find.byTooltip('更多排期操作').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除排期'));
      await tester.pumpAndSettle();
      expect(cal.entries.single.id, '22');
      await cal.remove('22');
      await tester.pumpAndSettle();
      expect(find.text('暂无排期'), findsOneWidget);
      await cal.reserve(
        DramaRelease('42', '很长的剧名需要自动换行', DateTime(2090, 11, 18, 12)),
      );
      await cal.reserve(DramaRelease('43', '冬天', DateTime(2090, 12, 19, 20)));
      await narrow(tester, const DramaCalendarPage());
      expect(find.text('11/18'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await cal.remove('42');
      await cal.remove('43');

      const person = CastMember(id: '58', actor: '林小夏');
      DramaCastIndex.session.record(
        '21',
        const SeriesDetail(title: '南城来信', cast: [person]),
      );
      await tester.binding.setSurfaceSize(null);
      await tester.pumpWidget(
        const MaterialApp(home: DramaCastPage(person: person)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeBackButton), findsOneWidget);
      final castCover = tester.getRect(find.byType(DramaArtwork));
      expect(castCover.size, cover.size);
      expect(castCover.left, cover.left);
      expect(tester.getTopLeft(find.text('南城来信')).dx, titleX);
    },
  );

  testWidgets('long actor names and missing posters on a narrow dark screen', (
    tester,
  ) async {
    const person = CastMember(
      id: '1234',
      actor: '一位名字很长的演员',
      role: '一位名字很长的角色',
    );
    DramaCastIndex.session.record(
      '309',
      const SeriesDetail(title: '没有图片的作品', cast: [person]),
    );
    await narrow(tester, const DramaCastPage(person: person));
    await tester.scrollUntilVisible(find.text('没有图片的作品'), 150);
    expect(find.byType(DramaPortrait), findsOneWidget);
    expect(find.byType(DramaArtwork), findsWidgets);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'e-ink keeps portrait and poster monochrome and a single readable title',
    (tester) async {
      final previous = einkModeNotifier.value;
      addTearDown(() => einkModeNotifier.value = previous);
      einkModeNotifier.value = true;
      const person = CastMember(id: '59', actor: '书友');
      DramaCastIndex.session.record(
        '59',
        const SeriesDetail(title: '甲', cast: [person]),
      );
      await tester.pumpWidget(
        const MaterialApp(home: DramaCastPage(person: person)),
      );
      await tester.pumpAndSettle();
      for (final face in [
        find.byType(DramaPortrait),
        find.byType(DramaArtwork),
      ]) {
        expect(
          find.descendant(of: face, matching: find.byType(ColorFiltered)),
          findsWidgets,
        );
      }
      // InkWell combines the title and role into one accessible row.
      final label = tester.getSemantics(find.text('甲')).label;
      expect('甲'.allMatches(label), hasLength(1));
      expect(label, contains('参演'));
    },
  );

  test(
    'imported artwork cannot replace trusted posters or add remote images',
    () async {
      final calendar = DramaCalendar();
      await calendar.reserve(
        DramaRelease('22', '春天', DateTime(2090, 3, 9, 20), cover: 'poster.jpg'),
      );
      await calendar.merge(
        jsonEncode([
          for (final id in ['22', '23'])
            {
              'item_id': id,
              'title': '春天',
              'publish_at': '2090-05-01',
              'cover': 'https://example.invalid/image',
            },
        ]),
      );
      final restored = DramaCalendar();
      await restored.load();
      expect(
        {for (final item in restored.entries) item.id: item.cover},
        {'22': 'poster.jpg', '23': ''},
      );
    },
  );

  test('oversized artwork never prevents restoring reminders', () async {
    await DramaCalendar().reserve(
      DramaRelease('22', '春天', DateTime(2090, 3, 9, 20), cover: 'p' * 512000),
    );
    final restored = DramaCalendar();
    await restored.load();
    expect(restored.entries.single.remind, isTrue);
    expect(restored.entries.single.cover, isEmpty);
  });
}
