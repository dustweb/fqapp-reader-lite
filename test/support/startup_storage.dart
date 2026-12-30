import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_cache_queue.dart';
import 'package:fqapp/services/windows_hive_data_migration.dart';
import 'package:hive_ce/hive.dart';

/// Run inside tester.runAsync, before opening any of the bootstrap boxes.
Future<void> prepareStartupStorage(Directory directory) async {
  // Opening the legacy directory first would lock the source of the migration.
  final home = Platform.isWindows
      ? (await WindowsHiveDataMigration.prepare(
          documentsDirectory: () async => directory,
          supportDirectory: () async => directory,
        )).directory
      : directory;
  Hive.init(home.path);
  await LegadoCacheQueue.instance.restore();
}

Future<void> closeStartupStorage() async {
  await LegadoCacheQueue.instance.closeForTesting();
  await Hive.close();
}

Future<void> settleAfterStorage(WidgetTester tester, String text) async {
  // Journal recovery checks the filesystem on every platform. Windows also
  // opens a migration lock. Let real I/O finish before settling the animated
  // startup skeleton, which otherwise keeps scheduling frames indefinitely.
  final target = find.text(text);
  final timer = Stopwatch()..start();
  while (target.evaluate().isEmpty &&
      timer.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(target, findsOneWidget);
  await tester.pumpAndSettle();
}
