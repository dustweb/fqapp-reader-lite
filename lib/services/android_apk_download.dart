import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'android_apk_cache.dart';
import 'android_update_platform.dart';
import 'android_update_release.dart';

enum _WorkerRequest { space }

enum AndroidDownloadFailure implements Exception {
  busy,
  timeout,
  network,
  assetChanged,
  integrity,
  insufficientStorage,
  fileSystem,
  cancelled,
  unexpected;

  static AndroidDownloadFailure from(Object error) => switch (error) {
    AndroidDownloadFailure failure => failure,
    AndroidCacheBusy() => busy,
    AndroidCacheFull() => insufficientStorage,
    TimeoutException() => timeout,
    FormatException() => integrity,
    FileSystemException(osError: OSError(errorCode: 28 || 112)) =>
      insufficientStorage,
    FileSystemException() => fileSystem,
    http.ClientException() || IOException() => network,
    _ => unexpected,
  };
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// A single download, always into a private, unique staging file. A rolling
/// preview URL may change between checking and downloading: pin the digest.
class AndroidApkDownload {
  AndroidApkDownload({
    this._client,
    this.cache,
    this.deadline = const Duration(minutes: 20),
    this.responseTimeout = const Duration(seconds: 20),
  });
  final Directory? cache;
  final Duration deadline;
  final Duration responseTimeout;
  // All production downloads originate on the UI isolate. Keep the slot until
  // worker exit, including when a dialog closes before cancellation completes.
  static final _activeCaches = <Uri>{};
  static Future<int> cacheBytes({bool clear = false, Directory? cache}) async {
    final base = cache ?? await getTemporaryDirectory();
    final key = base.absolute.uri.normalizePath();
    if (!_activeCaches.add(key)) throw AndroidDownloadFailure.busy;
    try {
      return await AndroidApkCache.maintain(
        Directory('${base.path}/apk-updates'),
        clear: clear,
      );
    } finally {
      _activeCaches.remove(key);
    }
  }

  final http.Client? _client;
  SendPort? _cancelPort;
  Isolate? _workerIsolate;
  Timer? _killTimer;
  final _abort = Completer<void>();

  void cancel() {
    if (_abort.isCompleted) return;
    _abort.complete();
    _client?.close();
    _cancelPort?.send(null);
    _scheduleStop();
  }

  void _scheduleStop() {
    final worker = _workerIsolate;
    if (worker == null) return;
    _killTimer ??= Timer(
      const Duration(seconds: 2),
      () => worker.kill(priority: Isolate.immediate),
    );
  }

  void _checkActive() {
    if (_abort.isCompleted) throw AndroidDownloadFailure.cancelled;
  }

  Future<File> download(
    AndroidApk apk, {
    required void Function(double) progress,
    bool direct = false,
  }) async {
    try {
      final work = _start(apk, direct, progress);
      final file = await work.timeout(
        deadline,
        onTimeout: () async {
          cancel();
          // Give the worker a chance to remove the staging file and confirm exit.
          try {
            await work.timeout(const Duration(seconds: 3));
          } on Exception {
            /* Report the original deadline. */
          }
          throw AndroidDownloadFailure.timeout;
        },
      );
      _checkActive();
      return file;
    } on Exception catch (error) {
      throw AndroidDownloadFailure.from(error);
    } finally {
      cancel();
    }
  }

  Future<File> _start(
    AndroidApk apk,
    bool direct,
    void Function(double) progress,
  ) async {
    final base = cache ?? await getTemporaryDirectory();
    _checkActive();
    final key = base.absolute.uri.normalizePath();
    if (!_activeCaches.add(key)) throw AndroidDownloadFailure.busy;
    try {
      return await _runWorker(base, apk, direct, progress);
    } finally {
      _activeCaches.remove(key);
    }
  }

  Future<File> _runWorker(
    Directory base,
    AndroidApk apk,
    bool direct,
    void Function(double) progress,
  ) async {
    // Injected clients stay in their originating isolate. Production uses a
    // worker for networking, hashing and all disk operations, including cache hits.
    if (_client != null) return _write(base, apk, direct, progress);
    final events = ReceivePort();
    try {
      _workerIsolate = await Isolate.spawn(
        _worker,
        (events.sendPort, base.path, apk, direct, responseTimeout),
        onError: events.sendPort,
        onExit: events.sendPort,
      );
      if (_abort.isCompleted) _scheduleStop();
      Object outcome = AndroidDownloadFailure.unexpected;
      await for (final event in events) {
        if (event is SendPort) {
          _cancelPort = event;
          if (_abort.isCompleted) event.send(null);
        } else if (event == _WorkerRequest.space) {
          final bytes = await AndroidUpdatePlatform.availableBytes();
          if (!_abort.isCompleted) _cancelPort?.send(bytes ?? -1);
        } else if (event is double) {
          if (!_abort.isCompleted) progress(event);
        } else if (event == null) {
          _checkActive();
          if (outcome is String) return File(outcome);
          throw outcome as AndroidDownloadFailure;
        } else if (event is String || event is AndroidDownloadFailure) {
          outcome = event as Object;
        }
      }
      throw const HttpException('Download interrupted');
    } finally {
      _killTimer?.cancel();
      _workerIsolate = null;
      events.close();
      _cancelPort = null;
    }
  }

  static Future<void> _worker(
    (SendPort, String, AndroidApk, bool, Duration) args,
  ) async {
    final (events, base, apk, direct, responseTimeout) = args;
    final command = ReceivePort();
    final task = AndroidApkDownload(
      client: http.Client(),
      responseTimeout: responseTimeout,
    );
    final space = Completer<int>();
    command.listen((message) {
      if (message is int) {
        if (!space.isCompleted) space.complete(message);
      } else {
        task.cancel();
        if (!space.isCompleted) space.complete(-1);
      }
    });
    events.send(command.sendPort);
    Object outcome;
    try {
      final file = await task._write(
        Directory(base),
        apk,
        direct,
        events.send,
        available: Platform.isAndroid
            ? () {
                events.send(_WorkerRequest.space);
                return space.future;
              }
            : null,
      );
      outcome = file.path;
    } on Exception catch (error) {
      outcome = AndroidDownloadFailure.from(error);
    } finally {
      task.cancel();
      command.close();
    }
    // A stalled TLS handshake can outlive client.close(). Finish explicitly
    // after cleanup so the parent gets the result and onExit together.
    Isolate.exit(events, outcome);
  }

  Future<File> _write(
    Directory base,
    AndroidApk apk,
    bool direct,
    void Function(double) progress, {
    Future<int> Function()? available,
  }) async {
    File? partial;
    var retain = false;
    try {
      final dir = await Directory(
        '${base.path}/apk-updates',
      ).create(recursive: true);
      final target = File('${dir.path}/${apk.digest}.apk');
      _checkActive();
      if (await AndroidApkCache(_checkActive).prepare(dir, target, apk)) {
        _checkActive();
        return target;
      }
      _checkActive();
      // Only a digest from the verified manifest identifies reusable bytes.
      // No partial is ever offered to Android. Even a resumed download is
      // hashed from byte zero, including the entire local prefix.
      final part = partial = AndroidApkCache.resumeFile(target);
      final stat = await part.stat();
      var offset = stat.type == FileSystemEntityType.file ? stat.size : 0;
      if (offset >= apk.bytes ||
          (offset > 0 &&
              DateTime.now().difference(stat.modified) >=
                  const Duration(days: 1))) {
        await part.delete();
        offset = 0;
      }
      if (available != null) {
        final bytes = await available();
        _checkActive();
        if (bytes >= 0 && bytes < apk.bytes - offset) {
          throw AndroidDownloadFailure.insufficientStorage;
        }
      }
      final request = http.AbortableRequest(
        'GET',
        Uri.parse(direct ? apk.direct : apk.url),
        abortTrigger: _abort.future,
      )..headers[HttpHeaders.acceptEncodingHeader] = 'identity';
      if (offset > 0) {
        request.headers[HttpHeaders.rangeHeader] = 'bytes=$offset-';
      }
      final response = await Future.any<http.StreamedResponse>([
        _client!.send(request),
        _abort.future.then<http.StreamedResponse>(
          (_) => throw AndroidDownloadFailure.cancelled,
        ),
      ]).timeout(responseTimeout);
      _checkActive();
      if ([404, 410, 416].contains(response.statusCode)) {
        throw AndroidDownloadFailure.assetChanged;
      }
      final headers = response.headers.map(
        (key, value) => MapEntry(key.toLowerCase(), value),
      );
      final encoding = headers[HttpHeaders.contentEncodingHeader];
      final identity = encoding == null || encoding.toLowerCase() == 'identity';
      if (response.statusCode == 206) {
        if (!identity ||
            offset == 0 ||
            headers[HttpHeaders.contentRangeHeader] !=
                'bytes $offset-${apk.bytes - 1}/${apk.bytes}') {
          throw const FormatException();
        }
      } else if (response.statusCode == 200) {
        // A server may ignore Range. Truncate instead of appending a full APK.
        offset = 0;
      } else {
        throw HttpException('HTTP ${response.statusCode}');
      }
      if (identity &&
          response.contentLength != null &&
          response.contentLength != apk.bytes - offset) {
        throw const FormatException();
      }
      var received = 0;
      final report = Stopwatch()..start();
      final digest = _DigestSink();
      final hashing = sha256.startChunkedConversion(digest);
      if (offset > 0) {
        await for (final chunk in part.openRead()) {
          _checkActive();
          received += chunk.length;
          if (received > offset) throw const FormatException();
          hashing.add(chunk);
        }
        if (received != offset) throw const FormatException();
        progress(received / apk.bytes);
      }
      final sink = part.openWrite(
        mode: offset > 0 ? FileMode.append : FileMode.write,
      );
      try {
        await sink.addStream(
          response.stream.timeout(const Duration(seconds: 30)).map((chunk) {
            _checkActive();
            received += chunk.length;
            if (received > apk.bytes) throw const FormatException();
            hashing.add(chunk);
            if (received == apk.bytes ||
                report.elapsedMilliseconds >= 150 ||
                received == chunk.length) {
              report.reset();
              progress(received / apk.bytes);
            }
            return chunk;
          }),
        );
      } catch (_) {
        try {
          await sink.close();
        } on Exception {
          // Keep the original stream failure.
        }
        rethrow;
      } finally {
        hashing.close();
      }
      await sink.close();
      _checkActive();
      if (received != apk.bytes ||
          digest.value.toString() != apk.digest ||
          await partial.length() != apk.bytes) {
        throw const FormatException();
      }
      _checkActive();
      final file = await partial.rename(target.path);
      partial = null;
      return file;
    } on Exception catch (error) {
      final failure = AndroidDownloadFailure.from(error);
      retain =
          !_abort.isCompleted &&
          (failure == AndroidDownloadFailure.network ||
              failure == AndroidDownloadFailure.timeout ||
              failure == AndroidDownloadFailure.insufficientStorage);
      rethrow;
    } finally {
      if (!retain && partial != null) {
        try {
          await partial.delete();
        } on FileSystemException {
          // Preserve the original failure. Maintenance retries expired parts.
        }
      }
    }
  }
}
