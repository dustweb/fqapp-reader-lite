import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/app_lock_service.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/widgets/app_lock_gate.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('captures disabled and enabled app-lock storage failures', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'fqapp_app_lock_enabled_v1': false,
    });
    final disabledStorage = _FailingSecureStorage();
    final disabledService = _service(disabledStorage);
    await disabledService.load();
    expect(disabledService.status, AppLockStatus.disabled);

    await tester.pumpWidget(_host(disabledService));
    await tester.pumpAndSettle();
    expect(find.text('验收场景：未启用应用锁 + 安全存储读取失败'), findsOneWidget);
    expect(find.text('应用内容可访问'), findsOneWidget);
    expect(find.text('安全存储暂时不可用，应用内容已锁定。'), findsNothing);

    await binding.convertFlutterSurfaceToImage();
    await tester.pumpAndSettle();
    await binding.takeScreenshot('app-lock-disabled-storage-failure');

    final enabledStorage = _FailingSecureStorage()..failReads = false;
    final enrolledService = _service(enabledStorage);
    await enrolledService.load();
    expect(
      await enrolledService.enable(passcode: '123456', confirmation: '123456'),
      AppLockOperationResult.success,
    );
    enabledStorage.failReads = true;
    final enabledService = _service(enabledStorage);
    await enabledService.load();
    expect(enabledService.status, AppLockStatus.unavailable);

    await tester.pumpWidget(
      _host(enabledService, key: const ValueKey('enabled')),
    );
    await tester.pumpAndSettle();
    expect(find.text('安全存储暂时不可用，应用内容已锁定。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('应用内容可访问'), findsNothing);

    await binding.takeScreenshot('app-lock-enabled-storage-failure');

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('安全存储暂时不可用，应用内容已锁定。'), findsOneWidget);

    enabledStorage.failReads = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('应用已锁定'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('app-lock-pin-input')),
      '123456',
    );
    await tester.tap(find.byKey(const ValueKey('app-lock-unlock')));
    await tester.pumpAndSettle();
    expect(find.text('应用内容可访问'), findsOneWidget);
  });
}

Widget _host(AppLockService service, {Key? key}) => MaterialApp(
  key: key,
  debugShowCheckedModeBanner: false,
  theme: ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2E6F5E)),
  ),
  home: AppLockGate(
    service: service,
    child: Column(
      children: [
        Material(
          color: const Color(0xFFE7F3EF),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.verified_user_outlined, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '验收场景：未启用应用锁 + 安全存储读取失败',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: Builder(
            builder: (context) => MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: _ContentPage(),
            ),
          ),
        ),
      ],
    ),
  ),
);

class _ContentPage extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('什锦铺')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Icon(
          Icons.check_circle,
          size: 56,
          color: Theme.of(context).colorScheme.primary,
        ),
        const SizedBox(height: 12),
        Text(
          '应用内容可访问',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        const Text(
          '系统安全存储读取失败，但本机没有启用应用锁，应用锁门禁未拦截内容。',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('书库与阅读内容', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                const Text('第 42 章　夜航'),
                const SizedBox(height: 8),
                const Text('窗外雨声渐密，远处灯塔的光穿过雾气，落在翻开的书页上。'),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

AppLockService _service(SecureKeyStorage storage) => AppLockService(
  storage: storage,
  verifierForTesting: (passcode, salt) async =>
      crypto.sha256.convert([...utf8.encode(passcode), ...salt]).bytes,
);

class _FailingSecureStorage implements SecureKeyStorage {
  final values = <String, String>{};
  bool failReads = true;

  @override
  Future<String?> read(String key) async {
    if (failReads) {
      throw PlatformException(
        code: 'KEYSTORE',
        message: 'Injected secure storage failure for app-lock acceptance',
      );
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}
