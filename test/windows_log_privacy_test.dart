import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/logging/log_codec.dart';
import 'package:fqapp/services/logging/log_export.dart';

void main() {
  test('credential redaction handles mixed case, quoted and broken inputs', () {
    const lines = [
      'aUtHoRiZaTiOn: bAsIc private-secret',
      '[http]Authorization: Basic private-secret',
      'Proxy-Authorization: Digest username="private-one", key="private-two"',
      'cOoKiE: a=private-one; b=private-two',
      'Set-Cookie: "private-one"; b=private-two',
      'bEaReR private-secret',
      '{"cOoKiE":"a=1; b=private-secret","stage":"create"}',
      '{"Authorization": "Bearer private-secret", "status": 403}',
      r'{"keyHex":"hello \"world\" private-secret", "attempt":2}',
      "{'accessToken': 'first second private-secret', 'id': 1}",
      'decryption_key=private-secret',
      'X-API-Key: private-secret',
      'token="cut off private-secret',
      'GET /api?token="multi word private-secret"&episode=19',
      'GET /api?keyHex=private-secret&episode=18',
      'https://private-user:private-password@proxy.example/path',
      'cdnUrl=https://example.invalid/private-secret',
    ];
    for (final line in lines) {
      final result = LogCodec.sanitizeText(line);
      expect(result, isNot(contains('private-')), reason: line);
      expect(LogCodec.sanitizeText(result), result);
    }
    final text = LogCodec.sanitizeText(lines.join('\r\n'));
    expect(text, isNot(contains('private-')));
    expect(text, contains('"attempt":2'));
    expect(text, contains('"status": 403'));
    expect(text, contains('episode=18'));
    expect(text, contains('episode=19'));
    expect(text, contains('@proxy.example/path'));
    expect(LogCodec.sanitizeText(text), text);
  });

  test('Windows profile names are removed from traces and JSON paths', () {
    for (final path in const [
      r'C:\Users\private-user\AppData\lib.dll',
      r'D:\\users\\private user\\AppData\\lib.dll',
      'file:///c:/Users/private-user/AppData/lib.dll',
    ]) {
      final text = LogCodec.sanitizeText('failed at $path');
      expect(text, isNot(contains('private')));
      expect(text, contains('lib.dll'));
      expect(LogCodec.sanitizeText(text), text);
    }
  });

  test('playback tags keep decoder, timing and status but strip raw URLs', () {
    const message = 'id=101 decoder=d3d11va elapsed=49ms HTTP 403';
    for (final tag in LogCodec.playbackTags) {
      expect(
        LogCodec.sanitizeMessage(tag, '$message https://host/private-path'),
        '$message <redacted>',
      );
      expect(LogCodec.sanitizeMessage(tag, message), message);
    }
  });

  test('raw media addresses and files never reach memory or disk', () async {
    final directory = await Directory.systemTemp.createTemp('log-privacy-');
    final log = AppLog.instance;
    await log.resetForTest();
    addTearDown(() async {
      await log.resetForTest();
      await directory.delete(recursive: true);
    });
    await log.startPersistence(directory: directory);
    AppLog.w(
      'desktop-player',
      'id=12 mpv error: HTTP 403',
      error: 'https://cdn.invalid/private-path?opaque=private-signature',
    );
    AppLog.d('mpv', r'id=12 [demux] file="D:\private folder\video.mp4"');
    AppLog.d('mpv', r'open \\private-share\Movies\movie.mp4');
    AppLog.w('player-native', 'keyHex=private-key');
    AppLog.d('mpv', r'opening https:\/\/private-site\/private-stream');
    AppLog.d('mpv', 'open http://127.0.0.1:3000/m/private-session');
    AppLog.d('mpv', 'open file:///C:/Users/private user/video.mp4');
    await log.flush();

    for (final text in [
      log.entries.map((e) => e.format()).join('\n'),
      await File(log.filePath!).readAsString(),
      log.exportText(),
    ]) {
      expect(text, isNot(contains('private')));
      expect(text, isNot(contains('.mp4')));
      expect(text, contains('id=12 mpv error: HTTP 403'));
    }
  });

  test('old app and core logs, standalone and combined exports stay safe', () {
    const line =
        '[W] 2026-11-01T12:00:00Z mpv: id=7 [vd] '
        'https://private-host/file?auth_key=private-signature HTTP 403\n';
    final app = LogCodec.parseText(line);
    final core = RustLogSource.parseText(
      '[W] 2026-11-01T12:00:00 core: CoOkIe: id=1; other=private-value\n',
    );
    final raw = LogEntry(
      time: DateTime.utc(2026),
      level: LogLevel.warn,
      tag: 'desktop-player',
      message: r'open D:\private folder\movie.mkv',
    );
    final single = LogExportSnapshot(
      source: LogSource.app,
      entries: [raw],
      time: raw.time,
    );
    final combined = CombinedLogExportSnapshot(
      appEntries: [...app, raw],
      previousCount: app.length,
      windowsEnvironment: 'Windows 11\naccessToken=private-environment',
      rustEntries: core,
      time: raw.time,
    );
    expect(app.single.message, contains('id=7 [vd] <redacted> HTTP 403'));
    expect(core.single.message, isNot(contains('private')));
    expect(single.text(all: true), isNot(contains('private')));
    expect(combined.text, isNot(contains('private')));
    expect(combined.text, contains('HTTP 403'));
    expect(combined.text, contains('Windows 11'));
    expect(combined.text, contains('上次运行'));
    expect(combined.text, contains('核心日志：1 条'));
  });
}
