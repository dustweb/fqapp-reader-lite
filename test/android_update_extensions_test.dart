import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/android_apk_download.dart';
import 'package:fqapp/services/android_update_check.dart';
import 'package:fqapp/services/android_update_journal.dart';
import 'package:fqapp/services/android_update_preferences.dart';
import 'package:fqapp/services/app_update_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Pending extends AndroidUpdateCheck {
  final result = Completer<AndroidUpdateResult>();
  int cancelled = 0;
  @override
  Future<AndroidUpdateResult> check(bool preview, {bool direct = false}) =>
      result.future;
  @override
  void cancel() {
    cancelled++;
  }
}

void main() {
  const current = AndroidUpdateResult(UpdateStatus.current);
  final bytes = List.generate(256, (i) => i);
  final apk = AndroidApk(
    direct: 'https://example.invalid/update',
    digest: sha256.convert(bytes).toString(),
    bytes: 256,
    version: '1.2.3',
    code: 2010,
    abi: 'arm64-v8a',
  );
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('手动检查加入启动直连任务，取消一个订阅不会中止另一个', () async {
    final jobs = <_Pending>[];
    final pool = AndroidUpdatePool(
      create: () {
        final job = _Pending();
        jobs.add(job);
        return job;
      },
    );
    final startup = pool.client(), manual = pool.client();
    final first = startup.check(false, direct: true);
    final second = manual.check(false);
    expect(jobs, hasLength(1));
    manual.cancel();
    expect((await second).status, UpdateStatus.unavailable);
    expect(jobs.single.cancelled, 0);
    jobs.single.result.complete(current);
    expect(await first, current);
    final next = manual.check(false);
    final strict = startup.check(false, direct: true);
    expect(jobs, hasLength(3));
    manual.cancel();
    startup.cancel();
    await Future.wait([next, strict]);
    expect(jobs.map((job) => job.cancelled), [0, 1, 1]);
  });

  for (final code in [403, 429]) {
    test('代理限流 $code 不得延后官方自动检查', () async {
      final hosts = <String>[];
      final check = AndroidUpdateCheck(
        abi: Abi.androidArm64,
        revision: 'a' * 40,
        channel: 'release',
        repository: 'ch6vip/novel-sound',
        installation: (version: '1.0.9', code: 2009, official: true),
        clientFactory: () => MockClient((request) async {
          hosts.add(request.url.host);
          return request.url.host == 'api.github.com'
              ? http.Response('', 503)
              : http.Response('', code, headers: {'retry-after': '604800'});
        }),
      );
      final result = await check.check(false);
      expect(hosts, ['api.github.com', 'v6.gh-proxy.org']);
      expect(result.status, UpdateStatus.unavailable);
      expect(result.retryAt, isNull);
      final feed = AndroidUpdatePreferences(
        await SharedPreferences.getInstance(),
        false,
      );
      await AndroidUpdatePreferences.recordManual(false, result);
      expect(feed.isDue(DateTime.now()), isTrue);
      await AndroidUpdatePreferences.recordManual(false, current);
      expect(feed.isDue(DateTime.now().add(const Duration(days: 2))), isTrue);
    });
  }

  test('手动成功顺延当前渠道，失败不抑制提醒，保留更晚的限流期限', () async {
    final prefs = await SharedPreferences.getInstance();
    final feed = AndroidUpdatePreferences(prefs, false);
    final now = DateTime(2026, 5, 1);
    await feed.recordCheck(
      now,
      const AndroidUpdateResult(UpdateStatus.unavailable),
      manual: true,
    );
    expect(feed.isDue(now), isTrue);
    await feed.recordCheck(now, current, manual: true);
    expect(feed.lastCheck, now);
    expect(feed.isDue(now.add(const Duration(hours: 23))), isFalse);
    expect(AndroidUpdatePreferences(prefs, true).lastCheck, isNull);
    await feed.recordCheck(
      now,
      AndroidUpdateResult(
        UpdateStatus.rateLimited,
        retryAt: now.add(const Duration(days: 3)),
      ),
    );
    await feed.recordCheck(
      now.add(const Duration(hours: 1)),
      current,
      manual: true,
    );
    await feed.restore();
    expect(feed.isDue(now.add(const Duration(days: 2))), isFalse);
  });

  test('只有启动官方目标构建才显示更新说明，确认后只保留历史', () async {
    final prefs = await SharedPreferences.getInstance();
    final revision = 'b' * 40;
    await AndroidUpdateJournal.stage(
      AndroidUpdateResult(
        UpdateStatus.available,
        apk: apk,
        revision: revision,
        notes: '修复播放',
      ),
      false,
    );
    Future<UpdateEntry?> read({
      bool official = true,
      int code = 2010,
      String channel = 'release',
      String? ref,
    }) => AndroidUpdateJournal.installed(
      prefs,
      revision: ref ?? revision,
      channel: channel,
      identity: (official: official, version: '1.2.3', code: code),
    );
    expect(await read(code: 2009), isNull);
    expect(await read(official: false), isNull);
    expect(await read(channel: 'preview'), isNull);
    expect(await read(ref: 'c' * 40), isNull);
    final entry = (await read())!;
    await AndroidUpdateJournal.shown(prefs, entry);
    expect(await read(), isNull);
    expect(AndroidUpdateJournal.history(prefs).single.notes, '修复播放');
  });

  for (final mode in ['resume', 'restart', 'malformed', 'tampered']) {
    test('断网续传校验前缀与响应范围 $mode', () async {
      final root = await Directory.systemTemp.createTemp('resume');
      addTearDown(() => root.delete(recursive: true));
      final dir = await Directory('${root.path}/apk-updates').create();
      final part = File('${dir.path}/${apk.digest}.apk.resume.part');
      final interrupted = MockClient.streaming((request, _) async {
        Stream<List<int>> chunks() async* {
          yield bytes.take(100).toList();
          await Future<void>.delayed(const Duration(milliseconds: 15));
          throw const SocketException('disconnected');
        }

        return http.StreamedResponse(chunks(), 200, contentLength: 256);
      });
      await expectLater(
        AndroidApkDownload(
          cache: root,
          client: interrupted,
        ).download(apk, progress: (_) {}),
        throwsA(AndroidDownloadFailure.network),
      );
      expect(await part.length(), 100);
      if (mode == 'tampered') await part.writeAsBytes(List.filled(100, 42));
      final client = MockClient((request) async {
        expect(request.headers['range'], 'bytes=100-');
        if (mode == 'restart') return http.Response.bytes(bytes, 200);
        return http.Response.bytes(
          bytes.skip(100).toList(),
          206,
          headers: {
            'Content-Range': mode == 'malformed'
                ? 'bytes 101-255/256'
                : 'bytes 100-255/256',
          },
        );
      });
      final transfer = AndroidApkDownload(
        cache: root,
        client: client,
      ).download(apk, progress: (_) {});
      if (mode == 'resume' || mode == 'restart') {
        expect(await (await transfer).readAsBytes(), bytes);
      } else {
        await expectLater(transfer, throwsA(AndroidDownloadFailure.integrity));
        expect(await File('${dir.path}/${apk.digest}.apk').exists(), isFalse);
      }
      expect(await part.exists(), isFalse);
    });
  }
  test('清理缓存保留安装器占用和其他文件', () async {
    final root = await Directory.systemTemp.createTemp('apk-clean');
    addTearDown(() => root.delete(recursive: true));
    final dir = await Directory('${root.path}/apk-updates').create();
    final apk = await File('${dir.path}/active.apk').writeAsBytes(bytes);
    await File('${apk.path}.leases/1.lease').create(recursive: true);
    final other = await File('${dir.path}/other').writeAsBytes(bytes);
    await File('${dir.path}/stale.resume.part').writeAsBytes(bytes);
    expect(await AndroidApkDownload.cacheBytes(cache: root), 512);
    expect(await AndroidApkDownload.cacheBytes(cache: root, clear: true), 256);
    expect(await other.exists(), isTrue);
    expect(await apk.exists(), isTrue);
  });
}
