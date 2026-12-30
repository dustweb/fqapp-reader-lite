import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_source_probe.dart';
import 'package:fqapp/services/legado_source_store.dart';

const _source = LegadoBookSource(
  bookSourceUrl: 'https://books.example.test',
  bookSourceName: '脚本书源',
  searchUrl: '<js>java.ajax("/lookup?key={{key}}");</js>/search',
  ruleSearch: LegadoSearchRule(bookList: 'a', name: 'text', bookUrl: 'href'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
    await store.upsertAll([_source]);
  });
  tearDown(store.resetForTest);

  for (final method in ['ajax', 'connect']) {
    test('java.$method 传回的网络异常不泄漏请求地址、不参与批量禁用', () async {
      final source = _source.copyWith(
        searchUrl: '<js>java.$method("/lookup?key=private");</js>/search',
      );
      await store.upsertAll([source]);
      final checked = store.sources.single;
      final paths = <String>[];
      final result = await http.runWithClient(
        () => LegadoSourceProbe().run(checked, const LegadoCheckOptions()),
        () => MockClient((request) async {
          paths.add(request.url.path);
          if (method == 'ajax') {
            throw http.ClientException(
              'Connection closed before full header was received',
              request.url,
            );
          }
          throw HttpException('Connection failed', uri: request.url);
        }),
      );
      expect(paths, ['/lookup']);
      expect(result.issue, LegadoCheckIssue.network);
      expect(result.message, '书源脚本请求失败，请检查网络或稍后重试');
      expect(result.canRetry, isTrue);
      expect(result.failedGroups, isEmpty);
      expect(await store.recordCheckResult(result, checked: checked), isTrue);
      expect(await store.disableFailedSources(), 0);
      expect(store.sources.single.enabled, isTrue);
    });
  }

  test('不将普通规则错误中的异常名称当成网络故障', () async {
    final result = await LegadoSourceProbe().run(
      _source.copyWith(
        searchUrl:
            '<js>throw new Error("ClientException: bad rule");</js>/search',
      ),
      const LegadoCheckOptions(),
    );
    expect(result.issue, LegadoCheckIssue.rule);
    expect(result.message, contains('bad rule'));
    expect(result.failedGroups, {'搜索失效'});
  });
}
