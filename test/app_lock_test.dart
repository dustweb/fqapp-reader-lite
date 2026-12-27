import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/app_lock_settings_page.dart';
import 'package:fqapp/services/app_lock_service.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/widgets/app_lock_gate.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';

import 'support/app_ui_host.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AppLockService', () {
    test(
      'requires confirmation and keeps passcodes in the secure store',
      () async {
        final storage = _MemorySecureStorage();
        final service = _service(storage);
        await service.load();

        expect(service.status, AppLockStatus.disabled);
        expect(
          await service.enable(passcode: '123456', confirmation: '12345'),
          AppLockOperationResult.confirmationMismatch,
        );
        expect(storage.values, isEmpty);
        expect(
          await service.enable(passcode: '12345', confirmation: '12345'),
          AppLockOperationResult.invalidPasscode,
        );
        expect(storage.values, isEmpty);

        storage.failWrites = true;
        expect(
          await service.enable(passcode: '123456', confirmation: '123456'),
          AppLockOperationResult.unavailable,
        );
        expect(service.status, AppLockStatus.disabled);
        expect(storage.values, isEmpty);
        storage.failWrites = false;

        expect(
          await service.enable(passcode: '123456', confirmation: '123456'),
          AppLockOperationResult.success,
        );
        expect(service.status, AppLockStatus.enabled);
        expect(storage.values, hasLength(1));
        expect(storage.values.values.single, isNot(contains('123456')));
        final preferences = await SharedPreferences.getInstance();
        expect(preferences.getBool('fqapp_app_lock_enabled_v1'), isTrue);
        for (final value in preferences.getKeys().map(preferences.get)) {
          expect('$value', isNot(contains('123456')));
        }
        final restored = _service(storage);
        await restored.load();
        expect(restored.status, AppLockStatus.enabled);
        expect(await restored.verify('123456'), isTrue);

        expect(
          await restored.disable('000000'),
          AppLockOperationResult.invalidPasscode,
        );
        expect(restored.status, AppLockStatus.enabled);
        expect(
          await restored.disable('123456'),
          AppLockOperationResult.success,
        );
        expect(restored.status, AppLockStatus.disabled);
        expect(storage.values, isEmpty);
        expect(preferences.getBool('fqapp_app_lock_enabled_v1'), isFalse);
      },
    );

    test(
      'disabled installs stay disabled when secure storage is unavailable',
      () async {
        final storage = _MemorySecureStorage()..failReads = true;
        final service = _service(storage);

        await service.load();
        expect(service.status, AppLockStatus.disabled);
        expect(await service.verify('123456'), isFalse);

        storage.failReads = false;
        await service.load(retry: true);
        expect(service.status, AppLockStatus.disabled);
      },
    );

    test(
      'enabled installs remain unavailable while storage fails and can retry',
      () async {
        final storage = _MemorySecureStorage();
        final enrolled = _service(storage);
        await enrolled.load();
        expect(
          await enrolled.enable(passcode: '123456', confirmation: '123456'),
          AppLockOperationResult.success,
        );

        storage.failReads = true;
        final restored = _service(storage);
        await restored.load();
        expect(restored.status, AppLockStatus.unavailable);
        expect(await restored.verify('123456'), isFalse);

        storage.failReads = false;
        await restored.load(retry: true);
        expect(restored.status, AppLockStatus.enabled);
        expect(await restored.verify('123456'), isTrue);
      },
    );

    test('enable rolls back credential if the marker cannot persist', () async {
      final storage = _MemorySecureStorage();
      final service = AppLockService(
        storage: storage,
        preferences: () async => throw StateError('preferences unavailable'),
        verifierForTesting: (passcode, salt) async =>
            crypto.sha256.convert([...utf8.encode(passcode), ...salt]).bytes,
      );
      await service.load();

      expect(
        await service.enable(passcode: '123456', confirmation: '123456'),
        AppLockOperationResult.unavailable,
      );
      expect(service.status, AppLockStatus.disabled);
      expect(storage.values, isEmpty);
    });

    test(
      'failed enable does not lock an install when storage stays unavailable',
      () async {
        final storage = _MemorySecureStorage();
        final service = _service(storage);
        await service.load();

        storage.failWrites = true;
        storage.failReads = true;
        expect(
          await service.enable(passcode: '123456', confirmation: '123456'),
          AppLockOperationResult.unavailable,
        );
        expect(service.status, AppLockStatus.disabled);

        final restored = _service(storage);
        await restored.load();
        expect(restored.status, AppLockStatus.disabled);
      },
    );

    test(
      'credential stays unavailable if its enabled marker cannot persist',
      () async {
        final storage = _MemorySecureStorage();
        final enrolled = _service(storage);
        await enrolled.load();
        expect(
          await enrolled.enable(passcode: '123456', confirmation: '123456'),
          AppLockOperationResult.success,
        );

        final service = AppLockService(
          storage: storage,
          preferences: () async => throw StateError('preferences unavailable'),
          verifierForTesting: (passcode, salt) async =>
              crypto.sha256.convert([...utf8.encode(passcode), ...salt]).bytes,
        );
        await service.load();

        expect(service.status, AppLockStatus.unavailable);
        expect(await service.verify('123456'), isFalse);
      },
    );

    test(
      'storage errors degrade to disabled before enrollment and stay closed after enrollment',
      () async {
        final missingStorage = _MemorySecureStorage()
          ..readError = MissingPluginException('no channel');
        final missingService = _service(missingStorage);
        await missingService.load();
        expect(missingService.status, AppLockStatus.disabled);

        final simulatorStorage = _MemorySecureStorage()
          ..readError = PlatformException(
            code: 'KEYCHAIN',
            message: 'A required entitlement is not present.',
            details: -34018,
          );
        final simulatorService = _service(simulatorStorage);
        await simulatorService.load();
        expect(simulatorService.status, AppLockStatus.disabled);

        final lockedKeychainStorage = _MemorySecureStorage()
          ..readError = PlatformException(
            code: 'KEYCHAIN',
            message: 'User interaction is not allowed.',
            details: -25308,
          );
        final lockedKeychainService = _service(lockedKeychainStorage);
        await lockedKeychainService.load();
        expect(lockedKeychainService.status, AppLockStatus.disabled);

        SharedPreferences.setMockInitialValues({
          'fqapp_app_lock_enabled_v1': true,
        });
        final enrolledLockedStorage = _MemorySecureStorage()
          ..readError = PlatformException(
            code: 'KEYCHAIN',
            message: 'User interaction is not allowed.',
            details: -25308,
          );
        final enrolledLockedService = _service(enrolledLockedStorage);
        await enrolledLockedService.load();
        expect(enrolledLockedService.status, AppLockStatus.unavailable);
      },
    );
  });

  testWidgets('cold start locks; inactive is ignored; background relocks', (
    tester,
  ) async {
    final storage = _MemorySecureStorage();
    final service = _service(storage);
    await service.load();
    await service.enable(passcode: '123456', confirmation: '123456');

    await tester.pumpWidget(
      MaterialApp(
        home: AppLockGate(
          service: service,
          child: const Text('private page', key: ValueKey('private-page')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('应用已锁定'), findsOneWidget);
    expect(find.text('private page'), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('应用已锁定'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('app-lock-pin-input')),
      '123456',
    );
    await tester.tap(find.byKey(const ValueKey('app-lock-unlock')));
    await tester.pumpAndSettle();
    expect(find.text('private page'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('private page'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('应用已锁定'), findsOneWidget);
    expect(find.text('private page'), findsNothing);
  });

  testWidgets(
    'narrow lock remains scrollable with the keyboard open and large text',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(300, 520));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final service = _service(_MemorySecureStorage());
      await service.load();
      await service.enable(passcode: '123456', confirmation: '123456');
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(300, 520),
              textScaler: TextScaler.linear(1.8),
              viewInsets: EdgeInsets.only(bottom: 250),
              disableAnimations: true,
            ),
            child: AppLockGate(
              service: service,
              child: const Text('private page'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('private page'), findsNothing);
      final input = find.byKey(const ValueKey('app-lock-pin-input'));
      final unlock = find.byKey(const ValueKey('app-lock-unlock'));
      await tester.enterText(input, '000000');
      await tester.ensureVisible(unlock);
      await tester.pumpAndSettle();
      await tester.tap(unlock);
      await tester.pumpAndSettle();
      expect(find.text('密码错误，请重试'), findsOneWidget);
      expect(find.text('private page'), findsNothing);
      await tester.enterText(input, '123456');
      await tester.ensureVisible(unlock);
      await tester.pumpAndSettle();
      await tester.tap(unlock);
      await tester.pumpAndSettle();
      expect(find.text('private page'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'disabled gate keeps content accessible when secure storage fails',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'fqapp_app_lock_enabled_v1': false,
      });
      final storage = _MemorySecureStorage()..failReads = true;
      final service = _service(storage);
      await service.load();
      expect(service.status, AppLockStatus.disabled);

      await tester.pumpWidget(
        MaterialApp(
          home: AppLockGate(
            service: service,
            child: const Text('private page', key: ValueKey('private-page')),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('private-page')), findsOneWidget);
      expect(find.text('安全存储暂时不可用，应用内容已锁定。'), findsNothing);
      expect(find.text('重试'), findsNothing);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byKey(const ValueKey('private-page')), findsOneWidget);
      expect(find.text('应用已锁定'), findsNothing);
    },
  );

  testWidgets(
    'Android back protects lock checks and storage failure before navigation',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final storage = _MemorySecureStorage();
      final enrolled = _service(storage);
      await enrolled.load();
      expect(
        await enrolled.enable(passcode: '123456', confirmation: '123456'),
        AppLockOperationResult.success,
      );
      storage.failReads = true;
      final pending = Completer<void>();
      storage.readBarrier = pending.future;
      final service = _service(storage);
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      int exits() =>
          calls.where((call) => call.method == 'SystemNavigator.pop').length;
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => AppLockGate(service: service, child: child!),
          home: const Scaffold(body: Text('private page')),
        ),
      );
      expect(find.text('正在检查应用锁…'), findsOneWidget);
      expect(
        calls.any(
          (call) =>
              call.method == 'SystemNavigator.setFrameworkHandlesBack' &&
              call.arguments == true,
        ),
        isTrue,
      );

      Future<void> firstBack() async {
        expect(find.byType(Navigator, skipOffstage: false), findsNothing);
        expect(find.text('再按一次退出应用'), findsNothing);
        expect(await tester.binding.handlePopRoute(), isTrue);
        await tester.pump();
        expect(find.text('再按一次退出应用'), findsOneWidget);
        expect(exits(), 0);
      }

      await firstBack();
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsOneWidget);
      await firstBack();
      final retry = Completer<void>();
      storage.readBarrier = retry.future;
      storage.failReads = false;
      await tester.tap(find.text('重试'));
      await tester.pump();
      await firstBack();
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pump();
      expect(exits(), 1);
      retry.complete();
      await tester.pumpAndSettle();
      expect(find.text('应用已锁定'), findsOneWidget);
      expect(find.text('private page'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('app-lock-pin-input')),
        '123456',
      );
      await tester.tap(find.byKey(const ValueKey('app-lock-unlock')));
      await tester.pumpAndSettle();
      expect(find.text('private page'), findsOneWidget);
      expect(find.text('再按一次退出应用'), findsNothing);
    },
  );

  testWidgets(
    'enabled gate stays locked while storage fails and retry restores PIN unlock',
    (tester) async {
      final storage = _MemorySecureStorage();
      final enrolled = _service(storage);
      await enrolled.load();
      expect(
        await enrolled.enable(passcode: '123456', confirmation: '123456'),
        AppLockOperationResult.success,
      );

      storage.failReads = true;
      final service = _service(storage);
      await service.load();
      expect(service.status, AppLockStatus.unavailable);

      await tester.pumpWidget(
        MaterialApp(
          home: AppLockGate(
            service: service,
            child: const Text('private page', key: ValueKey('private-page')),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('安全存储暂时不可用，应用内容已锁定。'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.byKey(const ValueKey('private-page')), findsNothing);

      storage.failReads = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('应用已锁定'), findsOneWidget);
      expect(find.byKey(const ValueKey('private-page')), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('app-lock-pin-input')),
        '123456',
      );
      await tester.tap(find.byKey(const ValueKey('app-lock-unlock')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('private-page')), findsOneWidget);
    },
  );

  testWidgets(
    'setup cancellation saves nothing; verified disable removes lock',
    (tester) async {
      final storage = _MemorySecureStorage();
      final service = _service(storage);

      await tester.pumpWidget(
        MaterialApp(home: AppLockSettingsPage(service: service)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('app-lock-enable-action')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('app-lock-setup-pin')),
        '123456',
      );
      await tester.enterText(
        find.byKey(const ValueKey('app-lock-setup-confirmation')),
        '654321',
      );
      await tester.tap(find.byKey(const ValueKey('app-lock-enable-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('两次输入不一致，请再次确认'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(service.status, AppLockStatus.disabled);
      expect(storage.values, isEmpty);

      await tester.tap(find.byKey(const ValueKey('app-lock-enable-action')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('app-lock-setup-pin')),
        '123456',
      );
      await tester.enterText(
        find.byKey(const ValueKey('app-lock-setup-confirmation')),
        '123456',
      );
      await tester.tap(find.byKey(const ValueKey('app-lock-enable-confirm')));
      await tester.pumpAndSettle();
      expect(service.status, AppLockStatus.enabled);
      expect(storage.values.values.single, isNot(contains('123456')));

      await tester.tap(find.byKey(const ValueKey('app-lock-disable-action')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('app-lock-disable-pin')),
        '000000',
      );
      await tester.tap(find.byKey(const ValueKey('app-lock-disable-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('密码错误，请重试'), findsOneWidget);
      expect(service.status, AppLockStatus.enabled);

      await tester.enterText(
        find.byKey(const ValueKey('app-lock-disable-pin')),
        '123456',
      );
      await tester.tap(find.byKey(const ValueKey('app-lock-disable-confirm')));
      await tester.pumpAndSettle();
      expect(service.status, AppLockStatus.disabled);
      expect(storage.values, isEmpty);
    },
  );

  testWidgets(
    'AppLockSettingsPage clears the header without clipping the first card',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = _MemorySecureStorage();
      final service = _service(storage);
      await service.load();

      for (final style in [AppThemeStyle.classic, AppThemeStyle.archive]) {
        final store = AppThemeStyleStore()..value = style;
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              padding: EdgeInsets.only(top: 32, bottom: 24),
            ),
            child: AppUiHost(
              store: store,
              home: AppLockSettingsPage(service: service),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final cardRect = tester.getRect(find.byType(SettingsGroupCard));
        final enableRect = tester.getRect(find.text('启用应用锁'));
        final titleRect = tester.getRect(find.text('应用锁'));

        expect(
          cardRect.top,
          greaterThan(titleRect.bottom),
          reason: '$style: first card must sit completely below the header',
        );
        expect(
          enableRect.top,
          greaterThan(cardRect.top),
          reason: '$style: 启用应用锁 row must not be clipped at top of card',
        );
        if (style == AppThemeStyle.classic) {
          final appBarRect = tester.getRect(find.byType(AppBar));
          expect(
            cardRect.top,
            greaterThanOrEqualTo(appBarRect.bottom),
            reason: 'classic: first card must sit below the opaque AppBar',
          );
        }
        expect(tester.takeException(), isNull);
      }
    },
  );
}

class _MemorySecureStorage implements SecureKeyStorage {
  final values = <String, String>{};
  bool failReads = false;
  bool failWrites = false;
  Object? readError;
  Future<void>? readBarrier;

  @override
  Future<String?> read(String key) async {
    if (readBarrier != null) await readBarrier;
    if (readError != null) throw readError!;
    if (failReads) throw StateError('secure storage unavailable');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('secure storage unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

AppLockService _service(SecureKeyStorage storage) => AppLockService(
  storage: storage,
  verifierForTesting: (passcode, salt) async =>
      crypto.sha256.convert([...utf8.encode(passcode), ...salt]).bytes,
);
