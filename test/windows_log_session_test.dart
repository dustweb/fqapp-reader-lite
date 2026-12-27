import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/logging/log_export.dart';
import 'package:fqapp/services/logging/windows_log_session.dart';

void main() {
  final log = AppLog.instance;
  late Directory dir;
  File file(String name) => File('${dir.path}/$name');
  String line(String message) => '[I] 2026-12-12T12:00:00Z mpv: $message\n';
  Future<void> start() =>
      log.startPersistence(directory: dir, trackWindowsSession: true);

  setUp(() async {
    await log.resetForTest();
    dir = await Directory.systemTemp.createTemp('fqapp-windows-logs-');
  });

  tearDown(() async {
    await log.resetForTest();
    await dir.delete(recursive: true);
  });

  test(
    'clean shutdown flushes and separates each run without a warning',
    () async {
      await start();
      expect(await file('session.running').exists(), isTrue);
      expect(await log.takeWindowsExitNotice(), isFalse);
      expect(await file('previous.log').exists(), isFalse);
      AppLog.i('boot', 'first run');
      await log.closePersistence();
      expect(await file('session.running').exists(), isFalse);
      expect(await file('app.log').readAsString(), contains('first run'));

      await log.resetForTest();
      AppLog.i('boot', 'second run');
      await start();
      expect(await log.takeWindowsExitNotice(), isFalse);
      expect(log.previousWindowsEntryCount, 1);
      expect(log.entries.map((e) => e.message), ['first run', 'second run']);
      final previous = await file('previous.log').readAsString();
      final current = await file('app.log').readAsString();
      expect(previous, contains('first run'));
      expect(previous, isNot(contains('second run')));
      expect(current, contains('second run'));
      expect(current, isNot(contains('first run')));

      log.clear();
      expect(log.entries, isEmpty);
      expect(log.previousWindowsEntryCount, 0);
      expect(await file('previous.log').readAsString(), previous);
      expect(await file('app.log').readAsString(), current);
    },
  );

  test(
    'closing during startup leaves no stale marker or open writer',
    () async {
      final startup = start();
      await log.closePersistence();
      await startup;
      expect(await file('session.running').exists(), isFalse);
      expect(log.filePath, isNull);
      await start();
      expect(await log.takeWindowsExitNotice(), isFalse);
      expect(log.filePath, isNotNull);
    },
  );

  test(
    'concurrent startup restores a torn UTF-8 log and notifies just once',
    () async {
      final session = await WindowsLogSession.open(dir, log.capacity);
      await session.close(cleanExit: false);
      final bytes = utf8.encode(line('before termination') + line('切集'));
      // Remove the newline and the final byte of the last character.
      await file('app.log').writeAsBytes(bytes.sublist(0, bytes.length - 2));
      final first = start();
      final second = start();
      final notice = log.takeWindowsExitNotice();
      AppLog.i('boot', 'during startup');
      await Future.wait([first, second]);
      expect(await notice, isTrue);
      expect(await log.takeWindowsExitNotice(), isFalse);
      expect(log.entries.first.message, 'before termination');
      expect(log.entries.where((e) => e.tag == 'windows-exit'), hasLength(1));
      expect(
        await file('previous.log').readAsString(),
        contains('before termination'),
      );
      final current = await file('app.log').readAsString();
      expect('during startup'.allMatches(current), hasLength(1));
      expect(current, isNot(contains('before termination')));
      await log.resetForTest();
      await start();
      expect(await log.takeWindowsExitNotice(), isFalse);
      expect(
        await file('previous.log').readAsString(),
        contains('during startup'),
      );
    },
  );

  test(
    'rotated and current logs form a redacted, bounded chronological snapshot',
    () async {
      await file(
        'app.log.1',
      ).writeAsString(List.generate(1000, (i) => line('sample $i')).join());
      await file('app.log').writeAsString(
        line('request https://media.invalid/private-asset') +
            line('Authorization: Bearer private-token'),
      );
      await start();
      expect(log.previousWindowsEntryCount, 1000);
      expect(log.entries.first.message, 'sample 2');
      expect(log.entries[997].message, 'sample 999');
      final archive = await file('previous.log').readAsString();
      expect(const LineSplitter().convert(archive), hasLength(1000));
      expect(archive, isNot(contains('private-')));
      expect(archive, contains('<redacted>'));
      expect(await file('app.log.1').exists(), isFalse);
      AppLog.i('startup', 'fresh entry');
      final export = CombinedLogExportSnapshot(
        appEntries: log.entries,
        previousCount: log.previousWindowsEntryCount,
        windowsEnvironment: 'Windows 11\nCookie: private-cookie',
        rustEntries: null,
        time: DateTime.utc(2026),
      );
      log.clear();
      final text = export.text;
      expect(text, isNot(contains('private-')));
      expect(text, contains('Windows 11'));
      expect(text, contains('上次运行（1000 条）'));
      expect(text, contains('核心日志：未获取'));
      final sections = text.split('===== 本次运行 =====');
      expect(sections.first, contains('sample 999'));
      expect(sections.first, isNot(contains('fresh entry')));
      expect(sections.last, contains('fresh entry'));
      expect(sections.last, isNot(contains('sample 999')));
    },
  );

  test(
    'a second interruption before the first append retains the archive',
    () async {
      await file('session.running').writeAsString('running');
      await file(
        'previous.log',
      ).writeAsString(line('retained evidence token=private-token'));
      await start();
      expect(await log.takeWindowsExitNotice(), isTrue);
      expect(log.previousWindowsEntryCount, 1);
      expect(log.entries.first.message, contains('retained evidence'));
      expect(log.exportText(), isNot(contains('private-token')));
      expect(
        await file('app.log').readAsString(),
        isNot(contains('retained evidence')),
      );
    },
  );

  test('failed archive write preserves live files and allows retry', () async {
    final blocked = await Directory('${dir.path}/previous.log.tmp').create();
    await file('app.log.1').writeAsString(line('rotated'));
    await file('app.log').writeAsString(line('unarchived'));
    await start();
    expect(log.filePath, isNull);
    expect(await file('app.log.1').readAsString(), line('rotated'));
    expect(await file('app.log').readAsString(), line('unarchived'));
    await blocked.delete();
    await start();
    expect(log.filePath, isNotNull);
    expect(log.entries.map((e) => e.message), ['rotated', 'unarchived']);
  });

  test(
    'a second Windows instance cannot rotate or mark the active session clean',
    () async {
      final owner = await WindowsLogSession.open(dir, log.capacity);
      try {
        await file('app.log').writeAsString(line('active writer'));
        await start();
        expect(log.filePath, isNull);
        expect(await log.takeWindowsExitNotice(), isFalse);
        await log.closePersistence();
        expect(await file('session.running').exists(), isTrue);
        expect(await file('app.log').readAsString(), line('active writer'));
        expect(await file('previous.log').exists(), isFalse);
      } finally {
        await owner.close(cleanExit: true);
      }
    },
    skip: !Platform.isWindows,
  );
}
