import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/plugin_store_page.dart';
import 'package:fqapp/services/plugin_store_client.dart';

void main() {
  test('PluginStoreClient compares semantic versions accurately', () {
    expect(PluginStoreClient.isNewerVersion('1.1.0', '1.0.0'), isTrue);
    expect(PluginStoreClient.isNewerVersion('1.0.1', '1.0.0'), isTrue);
    expect(PluginStoreClient.isNewerVersion('1.0.0', '1.0.0'), isFalse);
    expect(PluginStoreClient.isNewerVersion('0.9.9', '1.0.0'), isFalse);
  });

  test(
    'PluginStoreClient rejects downloaded ZIP when SHA-256 mismatches',
    () async {
      final mock = MockClient(
        (req) async => http.Response('tampered-bytes', 200),
      );
      final client = PluginStoreClient(
        client: mock,
        baseUrl: 'https://example.invalid',
      );
      const entry = StorePluginEntry(
        id: 'org.fqapp.short_drama_discover',
        name: '短剧题材发现',
        author: 'fqapp',
        version: '1.0.0',
        description: 'desc',
        apiVersion: '1.0',
        tier: 'official',
        capabilities: ['discover'],
        httpHosts: [],
        signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
        downloadUrl: 'https://example.invalid/dist/demo.zip',
        sha256:
            '0000000000000000000000000000000000000000000000000000000000000000',
        size: 14,
      );
      await expectLater(
        () => client.downloadAndVerifyZip(entry),
        throwsA(isA<StateError>()),
      );
    },
  );

  testWidgets(
    'PluginStorePage shows error and retry button on network failure',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final mock = MockClient((req) async => http.Response('err', 503));
      final client = PluginStoreClient(
        client: mock,
        baseUrl: 'https://example.invalid',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PluginStorePage(client: client, onInstallZip: (_) async {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('无法加载插件商店索引'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    },
  );

  testWidgets('PluginStorePage renders official badge and revoked banner', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final mock = MockClient((req) async {
      if (req.url.path.endsWith('index.json')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'schemaVersion': 1,
              'plugins': [
                {
                  'id': 'org.fqapp.short_drama_discover',
                  'name': '短剧题材发现',
                  'author': 'fqapp',
                  'version': '1.0.0',
                  'description': '真实题材目录',
                  'apiVersion': '1.0',
                  'tier': 'official',
                  'capabilities': ['discover'],
                  'permissions': {
                    'httpHosts': [],
                    'signedRequestHosts': [
                      'api5-normal-sinfonlineb.fqnovel.com',
                    ],
                  },
                  'downloadUrl': 'https://example.invalid/a.zip',
                  'sha256': 'abc',
                  'size': 100,
                },
              ],
            }),
          ),
          200,
        );
      }
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'schemaVersion': 1,
            'revoked': [
              {
                'id': 'org.fqapp.short_drama_discover',
                'reason': '测试吊销条目',
                'revokedAt': '2026-12-11T00:00:00Z',
              },
            ],
          }),
        ),
        200,
      );
    });
    final client = PluginStoreClient(
      client: mock,
      baseUrl: 'https://example.invalid',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: PluginStorePage(client: client, onInstallZip: (_) async {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('官方'), findsOneWidget);
    expect(find.textContaining('已吊销：测试吊销条目'), findsOneWidget);
  });
}
