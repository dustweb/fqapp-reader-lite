import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/plugin_manager_page.dart';
import 'package:fqapp/services/plugin_manager.dart';

void main() {
  test('PluginInspection parses signedRequestHosts and trustLevel', () {
    final info = PluginInspection.fromNative({
      'ok': true,
      'wasmSize': 102400,
      'trustLevel': 'unsigned_third_party',
      'manifest': {
        'id': 'org.fqapp.short_drama_discover',
        'name': '短剧题材发现',
        'version': '1.0.0',
        'author': 'fqapp',
        'description': 'desc',
        'apiVersion': '1.0',
        'capabilities': ['discover'],
        'permissions': {
          'httpHosts': ['api.example.com'],
          'signedRequestHosts': ['signed.example.com'],
          'storage': true,
        },
      },
    });
    expect(info.isOfficial, isFalse);
    expect(info.usesSignedRequests, isTrue);
    expect(info.signedRequestHosts, ['signed.example.com']);
    expect(info.capabilities, ['discover']);
  });

  testWidgets('PluginManagerPage renders empty state and import button', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MaterialApp(home: PluginManagerPage()));
    await tester.pumpAndSettle();

    expect(find.text('书源插件'), findsOneWidget);
    expect(find.text('导入 ZIP'), findsOneWidget);
    expect(find.textContaining('尚未安装书源插件'), findsOneWidget);
  });
}
