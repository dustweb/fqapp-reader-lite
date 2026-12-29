import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/services/text_replacement_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'failed write preserves published rules and does not notify listeners',
    () async {
      SharedPreferencesStorePlatform.instance = _FailingPreferences();
      final store = TextReplacementStore();
      await store.load();
      var notifications = 0;
      store.changes.addListener(() => notifications++);
      await expectLater(
        store.save(
          enabled: true,
          rules: [
            const TextReplacementRule(id: 'a', pattern: 'a', replacement: 'b'),
          ],
        ),
        throwsStateError,
      );
      expect(store.snapshot.enabled, isFalse);
      expect(store.snapshot.rules, isEmpty);
      expect(notifications, 0);
    },
  );
  test('missing preferences leave replacement disabled', () async {
    final store = TextReplacementStore();
    await store.load();
    expect(store.snapshot.enabled, isFalse);
    expect(store.snapshot.rules, isEmpty);
  });
  test('unchanged reloads keep the published snapshot throughout', () async {
    final store = TextReplacementStore();
    await store.load();
    var notifications = 0;
    store.changes.addListener(() => notifications++);
    final empty = store.snapshot;
    await store.reload();
    expect(store.snapshot, same(empty));
    expect(notifications, 0);

    const rules = [
      TextReplacementRule(id: 'a', pattern: '甲', replacement: '乙'),
      TextReplacementRule(id: 'b', pattern: '乙', replacement: '丙'),
    ];
    await store.save(enabled: true, rules: rules);
    final saved = store.snapshot;
    final pending = store.reload();
    expect(store.snapshot, same(saved));
    await pending;
    expect(store.snapshot, same(saved));
    await store.save(enabled: true, rules: rules);
    expect(store.snapshot, same(saved));
    expect(notifications, 1);
  });
  test('reload tracks content, order, enablement and removal', () async {
    const a = TextReplacementRule(id: 'a', pattern: '甲', replacement: '乙');
    const b = TextReplacementRule(id: 'b', pattern: '乙', replacement: '丙');
    final writer = TextReplacementStore();
    await writer.save(enabled: true, rules: [a, b]);
    final store = TextReplacementStore();
    await store.load();
    final start = store.snapshot.revision;
    final revisions = <int>[];
    store.changes.addListener(() => revisions.add(store.snapshot.revision));

    final edited = a.copyWith(replacement: '丁');
    await writer.save(enabled: true, rules: [edited, b]);
    await store.reload();
    expect(store.snapshot.rules.first.replacement, '丁');
    await writer.save(enabled: true, rules: [b, edited]);
    await store.reload();
    expect(store.snapshot.rules.map((r) => r.id), ['b', 'a']);
    await writer.save(enabled: false, rules: [b, edited]);
    await store.reload();
    expect(store.snapshot.enabled, isFalse);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(TextReplacementStore.preferenceKey);
    await store.reload();
    expect(store.snapshot.rules, isEmpty);
    await store.reload();
    expect(revisions, [start + 1, start + 2, start + 3, start + 4]);
  });
  test('read warnings update without revising unchanged rules', () async {
    final store = TextReplacementStore();
    await store.load();
    final empty = store.snapshot;
    final failures = <bool>[];
    store.changes.addListener(() => failures.add(store.loadFailed));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(TextReplacementStore.preferenceKey, '{');
    await store.reload();
    expect(store.warning, isNotNull);
    await prefs.remove(TextReplacementStore.preferenceKey);
    await store.reload();
    expect(store.warning, isNull);
    expect(store.snapshot, same(empty));
    expect(failures, [true, false]);
  });
  test('saves rule order and publishes only after persistence', () async {
    final store = TextReplacementStore();
    await store.load();
    final rules = [
      const TextReplacementRule(id: 'b', pattern: '漂亮国', replacement: '美国'),
      const TextReplacementRule(
        id: 'a',
        pattern: '美国',
        replacement: 'US',
        enabled: false,
      ),
    ];
    await store.save(enabled: true, rules: rules);
    final restored = TextReplacementStore();
    await restored.load();
    expect(restored.snapshot.enabled, isTrue);
    expect(restored.snapshot.rules.map((r) => r.id), ['b', 'a']);
    expect(restored.snapshot.rules.last.enabled, isFalse);
    expect(store.snapshot.revision, 1);
  });
  test('skips malformed records without rewriting saved content', () async {
    final raw = jsonEncode({
      'schemaVersion': 1,
      'enabled': true,
      'rules': [
        {'id': 'bad', 'pattern': 42},
        {
          'id': 'good',
          'pattern': 'a',
          'replacement': 'b',
          'enabled': true,
          'isRegex': false,
        },
      ],
    });
    SharedPreferences.setMockInitialValues({'reader_text_replacement_v1': raw});
    final store = TextReplacementStore();
    await store.load();
    expect(store.snapshot.rules.single.id, 'good');
    expect(store.warning, isNotNull);
    expect(
      (await SharedPreferences.getInstance()).getString(
        'reader_text_replacement_v1',
      ),
      raw,
    );
  });
  test(
    'rejects empty patterns, duplicate ids, line breaks and oversized rules',
    () async {
      final store = TextReplacementStore();
      await store.load();
      for (final rule in [
        const TextReplacementRule(id: 'a', pattern: '', replacement: ''),
        const TextReplacementRule(id: 'a', pattern: 'a', replacement: 'b\nc'),
        TextReplacementRule(id: 'a', pattern: 'a' * 2049, replacement: ''),
      ]) {
        await expectLater(
          store.save(enabled: true, rules: [rule]),
          throwsFormatException,
        );
      }
      const rule = TextReplacementRule(id: 'a', pattern: 'a', replacement: '');
      await expectLater(
        store.save(enabled: true, rules: [rule, rule]),
        throwsFormatException,
      );
      expect(store.snapshot.rules, isEmpty);
      expect(store.snapshot.revision, 0);
    },
  );
}

class _FailingPreferences extends InMemorySharedPreferencesStore {
  _FailingPreferences() : super.empty();
  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}
