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
  // Windows migration opens a real lock file, even on an initialized profile.
  // Give the OS time to deliver the I/O events between frames.
  if (Platform.isWindows) {
    final timer = Stopwatch()..start();
    while (find.text(text).evaluate().isEmpty &&
        timer.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
  await tester.pumpAndSettle();
}
