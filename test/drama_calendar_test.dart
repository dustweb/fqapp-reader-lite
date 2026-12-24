import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/pages/drama_calendar_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/drama_calendar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  String page(int time) => jsonEncode({
    'data': {
      'subscribe_items': [
        {
          'item_id': '1234567890123456789',
          'name': '剧名',
          'schedule_publish_time': time,
          'remind': true,
        },
        {'item_id': '0', 'name': '占位', 'expected_publish_time': time},
        {'item_id': '90', 'name': '日期未知'},
      ],
    },
  });

  test('日历回退至预期时间', () {
    final entries = DramaRelease.parse(
      '{"data":{"subscribe_items":[{"item_id":"123","name":"未上线","schedule_publish_time":0,"expected_publish_time":2000000000,"content_type":1007}]}}',
    );
    expect(entries.single.kind, "manju");
    expect(entries.single.date.millisecondsSinceEpoch, 2000000000000);
  });
  test('排期变更保留已有的漫剧类型', () async {
    SharedPreferences.setMockInitialValues({});
    final calendar = DramaCalendar();
    await calendar.reserve(
      DramaRelease(
        '123',
        '未上线',
        DateTime.now().add(const Duration(days: 1)),
        kind: 'manju',
      ),
    );
    await calendar.merge(
      '[{"series_id":"123","title":"未上线","publish_at":2000000000}]',
    );
    expect(calendar.entries.single.kind, 'manju');
  });

  test('announcement IDs, explicit schedules, no imported consent', () {
    final item = DramaRelease.parse(page(1800000000)).single;
    expect(item.id, '1234567890123456789');
    expect(item.remind, isFalse);
    expect(item.date.millisecondsSinceEpoch, 1800000000000);
    expect(DramaRelease.parse(page(1800000000000)).single.date, item.date);
  });
  test('persist, reschedule, acknowledge once, delete', () async {
    final calendar = DramaCalendar();
    await calendar.merge(page(1800000000));
    final entry = calendar.entries.single;
    await calendar.toggle(entry.id);
    final restored = DramaCalendar();
    await restored.load();
    final due = restored.due(entry.date);
    expect(due, hasLength(1));
    await restored.merge(page(1800000120));
    await restored.acknowledge(due);
    expect(restored.due(entry.date), isEmpty);
    final later = restored.due(entry.date.add(const Duration(minutes: 2)));
    expect(later, hasLength(1));
    await restored.acknowledge(later);
    expect(restored.entries.single.remind, isFalse);
    await restored.remove(entry.id);
    expect(restored.entries, isEmpty);
  });
  test(
    'invalid imports do not wipe previous data or poison subsequent writes',
    () async {
      final store = DramaCalendar();
      await store.merge(page(1800000000));
      await expectLater(store.merge('[]'), throwsFormatException);
      expect(store.entries, hasLength(1));
      await store.toggle(store.entries.first.id);
      expect(store.entries.first.remind, isTrue);
    },
  );

  test('same-series reminder keeps its channel and is idempotent', () async {
    final store = DramaCalendar();
    final date = DateTime.now().add(const Duration(days: 3));
    final release = DramaRelease('123', '第二季', date, kind: 'manju');
    await Future.wait([store.reserve(release), store.reserve(release)]);
    final restored = DramaCalendar();
    await restored.load();
    expect(restored.entries.single.remind, isTrue);
    expect(restored.entries.single.kind, 'manju');
  });
  testWidgets('due reminder waits for resume and is consumed once', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('home'))),
    );
    final calendar = DramaCalendar.instance;
    await calendar.merge(page(1500000000));
    await calendar.toggle(calendar.entries.single.id);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final reminder = DramaReminder(tester.element(find.text('home')));
    try {
      await tester.pump();
      expect(find.textContaining('预计上线时间'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('预计上线时间'), findsOneWidget);
      expect(calendar.entries.single.remind, isFalse);
    } finally {
      reminder.dispose();
    }
  });
}
