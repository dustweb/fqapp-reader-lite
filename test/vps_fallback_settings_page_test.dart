import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/vps_fallback_settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/failover_backend_transport.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/services/vps_backend_transport.dart';
import 'package:fqapp/services/vps_fallback_preferences.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/settings/settings_adaptive.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_ui_host.dart';

class _StubLocalTransport implements BackendTransport {
  @override
  String get baseUrl => 'http://127.0.0.1:18921';

  @override
  String get capability => '';

  @override
  int get routeEpoch => 0;

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async => BackendResponse(200, Uint8List(0), 'application/json');

  @override
  Future<void> close() async {}
}

class _BlockingReadSecureKeyStorage implements SecureKeyStorage {
  _BlockingReadSecureKeyStorage(this._initial);

  final Map<String, String> _initial;
  final Map<String, String> _values = {};
  final Completer<void> _release = Completer<void>();
  final List<String> writes = [];

  void releaseRead() {
    if (!_release.isCompleted) _release.complete();
  }

  @override
  Future<String?> read(String key) async {
    await _release.future;
    return _values[key] ?? _initial[key];
  }

  @override
  Future<void> write(String key, String value) async {
    writes.add(value);
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    writes.add('');
    _values.remove(key);
    _initial.remove(key);
  }
}

void main() {
  late InMemorySecureKeyStorage secureStorage;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
    secureStorage = InMemorySecureKeyStorage();
    VpsFallbackPreferences.instance.resetForTest(secretStorage: secureStorage);
    resetAppUiTestDiagnostics();
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
    VpsFallbackPreferences.instance.resetForTest();
  });

  for (final presentation in [
    AppUiPresentation.forStyle(AppThemeStyle.classic),
    AppUiPresentation.forStyle(AppThemeStyle.archive),
  ]) {
    group('VpsFallbackSettingsPage (${presentation.style.name})', () {
      Future<
        ({
          FailoverBackendTransport failover,
          List<http.Request> vpsRequests,
          List<int> coreStartCalls,
        })
      >
      pumpPage(
        WidgetTester tester, {
        Future<http.Response> Function(http.Request request)? vpsHandler,
        DateTime? clockNow,
        Future<void> Function()? ensureLocalCoreRunning,
        bool settle = true,
        Brightness brightness = Brightness.light,
      }) async {
        tester.view.physicalSize = const Size(420, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final vpsRequests = <http.Request>[];
        final coreStartCalls = <int>[];
        final client = MockClient((request) async {
          vpsRequests.add(request);
          if (vpsHandler != null) return vpsHandler(request);
          if (request.url.path == '/healthz') {
            return http.Response('ok', 200);
          }
          if (request.url.path == '/health') {
            return http.Response(
              jsonEncode({'status': 'ok', 'devices': 4}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('not found', 404);
        });
        final vpsTransport = VpsBackendTransport(
          preferences: VpsFallbackPreferences.instance,
          client: client,
          clock: clockNow == null ? null : () => clockNow,
        );
        final failover = FailoverBackendTransport(
          localTransport: _StubLocalTransport(),
          vpsTransport: vpsTransport,
          preferences: VpsFallbackPreferences.instance,
          clock: clockNow == null ? null : () => clockNow,
        );
        addTearDown(() async {
          await failover.close();
          client.close();
        });

        final store = AppThemeStyleStore()..value = presentation.style;
        addTearDown(store.dispose);

        Future<void> starter() async {
          coreStartCalls.add(coreStartCalls.length);
          if (ensureLocalCoreRunning != null) {
            await ensureLocalCoreRunning();
          }
        }

        await tester.pumpWidget(
          AppUiHost(
            store: store,
            brightness: brightness,
            home: VpsFallbackSettingsPage(
              preferences: VpsFallbackPreferences.instance,
              failoverTransport: failover,
              vpsTransport: vpsTransport,
              ensureLocalCoreRunning: starter,
            ),
          ),
        );
        if (settle) {
          await tester.pumpAndSettle();
        } else {
          await tester.pump();
        }
        return (
          failover: failover,
          vpsRequests: vpsRequests,
          coreStartCalls: coreStartCalls,
        );
      }

      testWidgets(
        'renders active route status card and updates live across local/VPS transitions',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );

          final env = await pumpPage(tester);

          // Presentation-specific chrome sanity check.
          expect(AppUiScope.debugFallbackReads, 0);
          if (presentation.isClassic) {
            expect(find.byType(SettingsScaffold), findsOneWidget);
            expect(find.byType(WenkuPage), findsNothing);
          } else {
            expect(find.byType(WenkuPage), findsOneWidget);
            expect(find.byType(SettingsScaffold), findsNothing);
          }

          expect(find.text('当前走本地核心'), findsOneWidget);
          expect(find.text('当前走 VPS 后端'), findsNothing);
          expect(
            find.byKey(const ValueKey('vps-route-status-dot')),
            findsOneWidget,
          );

          // Trip failover transport to VPS -> status card reflects VPS live.
          env.failover.markLocalUnavailable('本地核心启动失败');
          await tester.pumpAndSettle();

          expect(find.text('当前走 VPS 后端'), findsOneWidget);
          expect(find.textContaining('本地核心启动失败'), findsOneWidget);

          // Tapping '立即切回本地' resets failover state back to local route.
          final switchBackBtn = find.byKey(
            const ValueKey('vps-switch-local-button'),
          );
          expect(switchBackBtn, findsOneWidget);
          await tester.ensureVisible(switchBackBtn);
          await tester.pumpAndSettle();
          await tester.tap(switchBackBtn);
          await tester.pumpAndSettle();

          expect(find.text('当前走本地核心'), findsOneWidget);
          expect(
            env.failover.state.value.activeRoute,
            ActiveBackendRoute.local,
          );
          expect(env.coreStartCalls, hasLength(1));
        },
      );

      testWidgets(
        'manual mode switching updates preferences and live route state immediately',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );
          final env = await pumpPage(tester);

          // Switch to VPS Only.
          final vpsOption = find.byKey(const ValueKey('vps-mode-vps'));
          await tester.ensureVisible(vpsOption);
          await tester.pumpAndSettle();
          await tester.tap(vpsOption);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.vpsOnly,
          );
          expect(env.failover.state.value.activeRoute, ActiveBackendRoute.vps);
          expect(find.text('当前走 VPS 后端'), findsOneWidget);

          // Switch to Local Only.
          final localOption = find.byKey(const ValueKey('vps-mode-local'));
          await tester.ensureVisible(localOption);
          await tester.pumpAndSettle();
          await tester.tap(localOption);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.localOnly,
          );
          expect(
            env.failover.state.value.activeRoute,
            ActiveBackendRoute.local,
          );
          expect(find.text('当前走本地核心'), findsOneWidget);

          // Switch back to Auto.
          final autoOption = find.byKey(const ValueKey('vps-mode-auto'));
          await tester.ensureVisible(autoOption);
          await tester.pumpAndSettle();
          await tester.tap(autoOption);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.auto,
          );
          expect(
            env.failover.state.value.activeRoute,
            ActiveBackendRoute.local,
          );
        },
      );

      testWidgets(
        'validates invalid URL, saves valid URL + secret, and resets to defaults',
        (tester) async {
          await pumpPage(tester);

          final urlField = find.byKey(const ValueKey('vps-url-field'));
          final secretField = find.byKey(const ValueKey('vps-secret-field'));
          final saveBtn = find.byKey(const ValueKey('vps-save-button'));
          final resetBtn = find.byKey(
            const ValueKey('vps-reset-default-button'),
          );

          // Enter non-loopback HTTP URL -> validation error shown, not persisted.
          await tester.ensureVisible(urlField);
          await tester.pumpAndSettle();
          await tester.enterText(urlField, 'http://api.example.com');
          await tester.ensureVisible(saveBtn);
          await tester.pumpAndSettle();
          await tester.tap(saveBtn);
          await tester.pumpAndSettle();

          expect(
            find.textContaining('仅本机调试（localhost / 127.0.0.1）允许 HTTP'),
            findsOneWidget,
          );
          expect(
            VpsFallbackPreferences.instance.config.value.serverUrl,
            VpsFallbackConfig.defaultServerUrl,
          );

          // Enter valid HTTPS URL + secret and save.
          await tester.ensureVisible(urlField);
          await tester.pumpAndSettle();
          await tester.enterText(urlField, 'https://custom-vps.example.com/');
          await tester.ensureVisible(secretField);
          await tester.pumpAndSettle();
          await tester.enterText(secretField, 'my-custom-hmac-secret');
          await tester.ensureVisible(saveBtn);
          await tester.pumpAndSettle();
          await tester.tap(saveBtn);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.serverUrl,
            'https://custom-vps.example.com',
          );
          expect(
            VpsFallbackPreferences.instance.customSecret.value,
            'my-custom-hmac-secret',
          );
          expect(
            await secureStorage.read(VpsFallbackPreferences.secretKey),
            'my-custom-hmac-secret',
          );
          expect(find.text('已保存并应用 VPS 配置'), findsOneWidget);

          // Tap '恢复默认' -> restores default URL, auto mode, clears secret.
          await tester.ensureVisible(resetBtn);
          await tester.pumpAndSettle();
          await tester.tap(resetBtn);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.serverUrl,
            VpsFallbackConfig.defaultServerUrl,
          );
          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.auto,
          );
          expect(VpsFallbackPreferences.instance.customSecret.value, isEmpty);
          expect(
            await secureStorage.read(VpsFallbackPreferences.secretKey),
            isNull,
          );
          expect(find.text('已恢复默认地址与自动切换模式'), findsOneWidget);
        },
      );

      testWidgets(
        'probe button exercises probeHealth and displays live healthy and error feedback',
        (tester) async {
          var returnUnauthorized = false;
          final fixedNow = DateTime.fromMillisecondsSinceEpoch(
            1700000000 * 1000,
          );
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://probe.example.com',
            ),
            customSecret: 'probe-secret-1234',
          );

          final env = await pumpPage(
            tester,
            clockNow: fixedNow,
            vpsHandler: (request) async {
              if (request.url.path == '/healthz') {
                return http.Response('ok', 200);
              }
              if (request.url.path == '/health') {
                if (returnUnauthorized) {
                  return http.Response(
                    '{"error":"timestamp skew"}',
                    401,
                    headers: {'X-FQ-Server-Time': '${1700000000 + 120}'},
                  );
                }
                return http.Response(
                  jsonEncode({'status': 'ok', 'devices': 6}),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('not found', 404);
            },
          );

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();

          expect(env.vpsRequests.map((r) => r.url.path).toList(), [
            '/healthz',
            '/health',
          ]);
          expect(find.textContaining('连通正常'), findsOneWidget);
          expect(find.textContaining('6 个设备'), findsOneWidget);

          // Probe again when server reports 401 with clock skew header.
          returnUnauthorized = true;
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();

          expect(find.textContaining('本机时间与服务器偏差 120s'), findsOneWidget);
        },
      );

      testWidgets(
        'uses featurePadding so top content clears the AppBar and archive header',
        (tester) async {
          await pumpPage(tester);

          final listFinder = find.byKey(const ValueKey('vps-settings-list'));
          expect(listFinder, findsOneWidget);
          final listView = tester.widget<ListView>(listFinder);
          final pageContext = tester.element(
            find.byType(VpsFallbackSettingsPage),
          );
          final expected = featurePadding(pageContext);
          expect(listView.padding, expected);
          final padding = listView.padding as EdgeInsets;
          expect(padding.top, greaterThan(12));
          expect(padding.left, expected.left);
        },
      );

      testWidgets(
        'refuses to activate vpsOnly when custom host has no HMAC secret',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://custom-vps.example.com',
            ),
            customSecret: '',
          );
          final env = await pumpPage(tester);

          final vpsOption = find.byKey(const ValueKey('vps-mode-vps'));
          await tester.ensureVisible(vpsOption);
          await tester.pumpAndSettle();
          await tester.tap(vpsOption);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.auto,
          );
          expect(env.failover.state.value.mode, BackendRouteMode.auto);
          expect(find.textContaining('启用仅 VPS 模式前'), findsOneWidget);
          expect(find.textContaining('HMAC 密钥'), findsWidgets);
        },
      );

      testWidgets(
        'refuses to save vpsOnly when the draft lacks a valid HMAC secret',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.vpsOnly,
              serverUrl: 'https://custom-vps.example.com',
            ),
            customSecret: 'good-secret',
          );
          await pumpPage(tester);

          final secretField = find.byKey(const ValueKey('vps-secret-field'));
          final saveBtn = find.byKey(const ValueKey('vps-save-button'));
          await tester.ensureVisible(secretField);
          await tester.pumpAndSettle();
          await tester.enterText(secretField, '');
          await tester.ensureVisible(saveBtn);
          await tester.pumpAndSettle();
          await tester.tap(saveBtn);
          await tester.pumpAndSettle();

          expect(
            VpsFallbackPreferences.instance.config.value.mode,
            BackendRouteMode.vpsOnly,
          );
          expect(
            VpsFallbackPreferences.instance.config.value.serverUrl,
            'https://custom-vps.example.com',
          );
          expect(
            VpsFallbackPreferences.instance.customSecret.value,
            'good-secret',
          );
          expect(
            await secureStorage.read(VpsFallbackPreferences.secretKey),
            'good-secret',
          );
          expect(find.textContaining('启用仅 VPS 模式前'), findsOneWidget);
        },
      );

      testWidgets(
        'edits invalidate an in-flight probe and starting a probe clears stale results',
        (tester) async {
          final fixedNow = DateTime.fromMillisecondsSinceEpoch(
            1700000000 * 1000,
          );
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://probe.example.com',
            ),
            customSecret: 'probe-secret-1234',
          );
          var holdNextHealthz = false;
          Completer<http.Response>? heldHealthz;
          await pumpPage(
            tester,
            clockNow: fixedNow,
            vpsHandler: (request) async {
              if (request.url.path == '/healthz') {
                if (holdNextHealthz) {
                  holdNextHealthz = false;
                  heldHealthz = Completer<http.Response>();
                  return heldHealthz!.future;
                }
                return http.Response('ok', 200);
              }
              if (request.url.path == '/health') {
                return http.Response(
                  jsonEncode({'status': 'ok', 'devices': 3}),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('not found', 404);
            },
          );

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          final resultFinder = find.byKey(const ValueKey('vps-probe-result'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();
          expect(resultFinder, findsOneWidget);
          expect(find.textContaining('连通正常'), findsOneWidget);

          holdNextHealthz = true;
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pump();
          expect(heldHealthz, isNotNull);
          expect(resultFinder, findsNothing);

          final urlField = find.byKey(const ValueKey('vps-url-field'));
          await tester.ensureVisible(urlField);
          await tester.pumpAndSettle();
          await tester.enterText(urlField, 'https://other.example.com');
          await tester.pump();
          heldHealthz!.complete(http.Response('ok', 200));
          await tester.pumpAndSettle();

          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          expect(resultFinder, findsNothing);
          expect(find.textContaining('连通正常'), findsNothing);
          expect(find.text('正在测试…'), findsNothing);
        },
      );

      testWidgets(
        'reset clears stale probe results and invalidates an in-flight probe',
        (tester) async {
          final fixedNow = DateTime.fromMillisecondsSinceEpoch(
            1700000000 * 1000,
          );
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://probe.example.com',
            ),
            customSecret: 'probe-secret-1234',
          );
          var holdNextHealthz = false;
          Completer<http.Response>? heldHealthz;
          await pumpPage(
            tester,
            clockNow: fixedNow,
            vpsHandler: (request) async {
              if (request.url.path == '/healthz') {
                if (holdNextHealthz) {
                  holdNextHealthz = false;
                  heldHealthz = Completer<http.Response>();
                  return heldHealthz!.future;
                }
                return http.Response('ok', 200);
              }
              if (request.url.path == '/health') {
                return http.Response(
                  jsonEncode({'status': 'ok', 'devices': 2}),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('not found', 404);
            },
          );

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          final resetBtn = find.byKey(
            const ValueKey('vps-reset-default-button'),
          );
          final resultFinder = find.byKey(const ValueKey('vps-probe-result'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();
          expect(resultFinder, findsOneWidget);

          await tester.ensureVisible(resetBtn);
          await tester.pumpAndSettle();
          await tester.tap(resetBtn);
          await tester.pumpAndSettle();
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          expect(resultFinder, findsNothing);
          expect(find.textContaining('连通正常'), findsNothing);

          final secretField = find.byKey(const ValueKey('vps-secret-field'));
          await tester.ensureVisible(secretField);
          await tester.pumpAndSettle();
          await tester.enterText(secretField, 'race-secret');
          holdNextHealthz = true;
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pump();
          expect(heldHealthz, isNotNull);

          await tester.ensureVisible(resetBtn);
          await tester.pumpAndSettle();
          await tester.tap(resetBtn);
          await tester.pumpAndSettle();
          heldHealthz!.complete(http.Response('ok', 200));
          await tester.pumpAndSettle();
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          expect(resultFinder, findsNothing);
          expect(find.textContaining('连通正常'), findsNothing);
        },
      );

      testWidgets(
        'Save, Reset and Probe stay disabled until hydration completes',
        (tester) async {
          SharedPreferences.setMockInitialValues({
            VpsFallbackPreferences.prefsKey: jsonEncode(
              const VpsFallbackConfig(
                mode: BackendRouteMode.auto,
                serverUrl: 'https://custom-vps.example.com',
              ).toJson(),
            ),
          });
          final blockedStorage = _BlockingReadSecureKeyStorage({
            VpsFallbackPreferences.secretKey: 'persisted-secret',
          });
          VpsFallbackPreferences.instance.resetForTest(
            secretStorage: blockedStorage,
          );

          await pumpPage(tester, settle: false);

          final saveBtn = find.byKey(const ValueKey('vps-save-button'));
          final resetBtn = find.byKey(
            const ValueKey('vps-reset-default-button'),
          );
          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          expect(tester.widget<SettingsAction>(saveBtn).onPressed, isNull);
          expect(tester.widget<SettingsAction>(resetBtn).onPressed, isNull);
          expect(tester.widget<SettingsAction>(probeBtn).onPressed, isNull);
          expect(blockedStorage.writes, isEmpty);

          blockedStorage.releaseRead();
          await tester.pumpAndSettle();

          expect(tester.widget<SettingsAction>(saveBtn).onPressed, isNotNull);
          expect(tester.widget<SettingsAction>(resetBtn).onPressed, isNotNull);
          expect(tester.widget<SettingsAction>(probeBtn).onPressed, isNotNull);
          expect(
            VpsFallbackPreferences.instance.customSecret.value,
            'persisted-secret',
          );
          final secretField = tester.widget<TextField>(
            find.byKey(const ValueKey('vps-secret-field')),
          );
          expect(secretField.controller?.text, 'persisted-secret');
          expect(blockedStorage.writes, isEmpty);
        },
      );

      testWidgets(
        'switching to local routes and resetting invokes ensureLocalCoreRunning',
        (tester) async {
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.vpsOnly,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );
          final env = await pumpPage(tester);

          final localOption = find.byKey(const ValueKey('vps-mode-local'));
          await tester.ensureVisible(localOption);
          await tester.pumpAndSettle();
          await tester.tap(localOption);
          await tester.pumpAndSettle();
          expect(env.coreStartCalls, hasLength(1));

          final autoOption = find.byKey(const ValueKey('vps-mode-auto'));
          await tester.ensureVisible(autoOption);
          await tester.pumpAndSettle();
          await tester.tap(autoOption);
          await tester.pumpAndSettle();
          expect(env.coreStartCalls, hasLength(2));

          final resetBtn = find.byKey(
            const ValueKey('vps-reset-default-button'),
          );
          await tester.ensureVisible(resetBtn);
          await tester.pumpAndSettle();
          await tester.tap(resetBtn);
          await tester.pumpAndSettle();
          expect(env.coreStartCalls, hasLength(3));
        },
      );

      testWidgets('shows feedback when ensureLocalCoreRunning fails', (
        tester,
      ) async {
        await VpsFallbackPreferences.instance.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.auto,
            serverUrl: 'https://vps.example.com',
          ),
          customSecret: 'ui-test-secret-1234',
        );
        await pumpPage(
          tester,
          ensureLocalCoreRunning: () async =>
              throw StateError('local core unavailable'),
        );

        final localOption = find.byKey(const ValueKey('vps-mode-local'));
        await tester.ensureVisible(localOption);
        await tester.pumpAndSettle();
        await tester.tap(localOption);
        await tester.pumpAndSettle();

        expect(find.textContaining('本地核心启动失败'), findsOneWidget);
      });

      testWidgets(
        'renders monochrome E-ink palette without green or grey alpha fills',
        (tester) async {
          einkModeNotifier.value = true;
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );
          await pumpPage(tester);

          final dot = tester.widget<Container>(
            find.byKey(const ValueKey('vps-route-status-dot')),
          );
          expect((dot.decoration! as BoxDecoration).color, Colors.black);

          final badge = tester.widget<Container>(
            find.byKey(const ValueKey('vps-mode-badge')),
          );
          final badgeDecoration = badge.decoration! as BoxDecoration;
          expect(badgeDecoration.color, Colors.white);
          final border = badgeDecoration.border! as Border;
          expect(border.top.color, Colors.black);
          expect(border.top.width, 1);

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();
          final probeResult = tester.widget<AppText>(
            find.byKey(const ValueKey('vps-probe-result')),
          );
          expect(probeResult.style?.color, Colors.black);
        },
      );

      testWidgets(
        'uses high-contrast success colors and opaque badges in Dark themes',
        (tester) async {
          themeModeNotifier.value = ThemeMode.dark;
          await VpsFallbackPreferences.instance.save(
            const VpsFallbackConfig(
              mode: BackendRouteMode.auto,
              serverUrl: 'https://vps.example.com',
            ),
            customSecret: 'ui-test-secret-1234',
          );
          await pumpPage(tester, brightness: Brightness.dark);

          final dot = tester.widget<Container>(
            find.byKey(const ValueKey('vps-route-status-dot')),
          );
          expect(
            (dot.decoration! as BoxDecoration).color,
            const Color(0xFF6EE7A0),
          );

          final badge = tester.widget<Container>(
            find.byKey(const ValueKey('vps-mode-badge')),
          );
          final badgeDecoration = badge.decoration! as BoxDecoration;
          final badgeColor = badgeDecoration.color!;
          expect((badgeColor.toARGB32() >> 24) & 0xFF, 0xFF);
          final border = badgeDecoration.border! as Border;
          expect(border.top.width, 1);

          final probeBtn = find.byKey(const ValueKey('vps-probe-button'));
          await tester.ensureVisible(probeBtn);
          await tester.pumpAndSettle();
          await tester.tap(probeBtn);
          await tester.pumpAndSettle();
          final probeResult = tester.widget<AppText>(
            find.byKey(const ValueKey('vps-probe-result')),
          );
          expect(probeResult.style?.color, const Color(0xFF6EE7A0));
        },
      );
    });
  }
}
