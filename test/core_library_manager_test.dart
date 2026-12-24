import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/core_library_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('core-library-manager-');
  });

  tearDown(() async {
    if (await support.exists()) await support.delete(recursive: true);
  });

  Future<CoreLibraryManager> managerWithState({
    required String importedFile,
    required bool attempting,
  }) async {
    final backend = Directory('${support.path}/backend');
    await backend.create(recursive: true);
    await File('${backend.path}/$importedFile').writeAsString('native core');
    await File('${backend.path}/core_library.json').writeAsString(
      jsonEncode({
        'selected': true,
        'attempting': attempting,
        'importedFile': importedFile,
        'version': 'test-version',
      }),
    );
    return CoreLibraryManager(supportDirectory: () async => support);
  }

  test(
    'FRB and desktop media resolve the same selected library path',
    () async {
      final manager = await managerWithState(
        importedFile: 'imported-core.so',
        attempting: false,
      );

      await manager.prepareForStartup();

      expect(
        manager.activeImportedPath,
        '${support.path}/backend/imported-core.so',
      );
      expect(
        manager.resolveDesktopLibraryPath('/bundled/libfqapi_core.so'),
        manager.activeImportedPath,
      );
      expect(manager.currentState.source, CoreLibrarySource.imported);
    },
  );

  test('a healthy bundled fallback preserves the recovery notice', () async {
    final manager = await managerWithState(
      importedFile: 'crashing-core.dll',
      attempting: true,
    );

    await manager.prepareForStartup();
    await manager.markStartupHealthy();

    expect(manager.activeImportedPath, isNull);
    expect(manager.currentState.source, CoreLibrarySource.bundled);
    expect(manager.currentState.recoveryNotice, isTrue);
    expect(await manager.takeRecoveryNotice(), isTrue);
    expect(await manager.takeRecoveryNotice(), isFalse);
  });

  test(
    'invalid candidate leaves the selected imported core untouched',
    () async {
      final manager = await managerWithState(
        importedFile: 'previous-core.dll',
        attempting: false,
      );
      final oldCore = File('${support.path}/backend/previous-core.dll');
      final candidate = File('${support.path}/wrong-format.dll');
      await candidate.writeAsString('not a dynamic library');
      await manager.refreshState();

      await expectLater(
        manager.importCoreFile(XFile(candidate.path)),
        throwsA(isA<CoreLibraryImportException>()),
      );

      expect(manager.currentState.source, CoreLibrarySource.imported);
      expect(manager.currentState.importedFileName, 'previous-core.dll');
      expect(await oldCore.readAsString(), 'native core');
    },
  );

  test(
    'valid host core is copied read-only and staged only after FRB validation',
    () async {
      final suffix = Platform.isLinux ? 'linux-x86_64.so' : 'windows-x64.dll';
      final candidates = Directory('prebuilt/core')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith(suffix))
          .toList();
      expect(candidates, isNotEmpty);
      final manager = CoreLibraryManager(supportDirectory: () async => support);

      final result = await manager.importCoreFile(XFile(candidates.first.path));

      final managed = File('${support.path}/backend/${result.fileName}');
      expect(await managed.exists(), isTrue);
      expect(manager.currentState.source, CoreLibrarySource.imported);
      expect(manager.currentState.pendingRestart, isTrue);
      await expectLater(
        managed.writeAsString('must remain read-only'),
        throwsA(isA<FileSystemException>()),
      );
      await manager.restoreBundledCore();
      expect(manager.currentState.source, CoreLibrarySource.bundled);
      expect(await managed.exists(), isFalse);
    },
    skip: ![ffi.Abi.windowsX64, ffi.Abi.linuxX64].contains(ffi.Abi.current()),
  );

  test(
    'remote startup defers staged imports and reclaims superseded files next launch',
    () async {
      final suffix = Platform.isLinux ? 'linux-x86_64.so' : 'windows-x64.dll';
      final candidate = XFile(
        Directory(
          'prebuilt/core',
        ).listSync().firstWhere((file) => file.path.endsWith(suffix)).path,
      );
      CoreLibraryManager launch() =>
          CoreLibraryManager(supportDirectory: () async => support);
      File file(String name) => File('${support.path}/backend/$name');
      final remote = launch();
      await remote.refreshState();
      final a = await remote.importCoreFile(candidate);
      await remote.prepareForStartup();
      expect(remote.activeImportedPath, isNull);
      expect(remote.currentState.pendingRestart, isTrue);
      final next = launch();
      await next.refreshState();
      expect(
        jsonDecode(
          await file('core_library.json').readAsString(),
        )['attempting'],
        isFalse,
      );
      final b = await next.importCoreFile(candidate);
      await next.prepareForStartup();
      expect(next.activeImportedPath, file(a.fileName).path);
      expect(file(a.fileName).existsSync(), isTrue);
      await next.recordVersion('A');
      await next.markStartupHealthy();
      final last = launch();
      await last.prepareForStartup();
      expect(last.activeImportedPath, file(b.fileName).path);
      await last.recordVersion('B');
      await last.markStartupHealthy();
      await last.restoreBundledCore();
      await launch().prepareForStartup();
      expect(file(a.fileName).existsSync(), isFalse);
      expect(file(b.fileName).existsSync(), isFalse);
    },
    skip: ![ffi.Abi.windowsX64, ffi.Abi.linuxX64].contains(ffi.Abi.current()),
  );
  test(
    'a failed old core cannot roll back a different pending selection',
    () async {
      final manager = await managerWithState(
        importedFile: 'core-import-11.so',
        attempting: false,
      );
      await manager.prepareForStartup();
      final next = await managerWithState(
        importedFile: 'core-import-22.so',
        attempting: false,
      );
      await manager.rollBackImportedCore();
      await next.prepareForStartup();
      expect(next.activeImportedPath, endsWith('core-import-22.so'));
    },
  );
}
