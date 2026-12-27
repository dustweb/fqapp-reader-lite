import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'log_codec.dart';
import 'log_file_store.dart';
import 'log_models.dart';

/// One writer per Windows profile. The OS releases the lock on process death.
/// The marker only means that orderly shutdown wasn't observed (e.g. power loss
/// or task termination). It is not evidence of a particular crash.
class WindowsLogSession {
  WindowsLogSession._(
    this._lock,
    this._marker,
    this.interrupted,
    this._history,
  );

  final RandomAccessFile _lock;
  final File _marker;
  final bool interrupted;
  List<LogEntry> _history;

  static Future<WindowsLogSession> open(Directory dir, int capacity) async {
    await dir.create(recursive: true);
    final lock = await File(
      '${dir.path}/session.lock',
    ).open(mode: FileMode.append);
    try {
      // Non-blocking: a second instance must not rotate the active writer's
      // files or clear its marker. AppLog falls back to in-memory logging.
      await lock.lock(FileLock.exclusive, 0, 1);
      final marker = File('${dir.path}/session.running');
      final interrupted = await marker.exists();
      final history = await _archive(dir.path, capacity, interrupted);
      await marker.writeAsString('running', flush: true);
      return WindowsLogSession._(lock, marker, interrupted, history);
    } catch (_) {
      await lock.close();
      rethrow;
    }
  }

  List<LogEntry> takeHistory() {
    final entries = _history;
    _history = const [];
    return entries;
  }

  Future<void> close({required bool cleanExit}) async {
    try {
      if (cleanExit) await _marker.delete();
    } finally {
      await _lock.close();
    }
  }

  // Parsing, re-redacting and serializing two rotating files can be expensive.
  // Keep this off the UI isolate and don't capture the live lock handle.
  static Future<List<LogEntry>> _archive(
    String path,
    int capacity,
    bool interrupted,
  ) => Isolate.run(() async {
    final current = File('$path/${FileLogWriter.fileName}');
    final rotated = File('${current.path}.1');
    final entries = <LogEntry>[];
    Future<void> readTail(File file, int limit) async {
      if (!await file.exists()) return;
      // A final UTF-8 sequence or entry may have been torn by termination.
      final length = await file.length();
      final offset = length > limit ? length - limit : 0;
      final text = await file
          .openRead(offset)
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      entries.addAll(LogCodec.parseText(text));
    }

    await readTail(rotated, 1 << 20);
    await readTail(current, 1 << 20);
    // A second interruption can happen between the atomic rename and
    // the first complete entry. Recover the last available snapshot.
    final fallback = entries.isEmpty && interrupted;
    if (fallback) await readTail(File('$path/previous.log'), 2 << 20);
    final recent = entries.length <= capacity
        ? entries
        : entries.sublist(entries.length - capacity);
    if (recent.isNotEmpty && !fallback) {
      final next = File('$path/previous.log.tmp');
      await next.writeAsString('${formatLogLines(recent)}\n', flush: true);
      await next.rename('$path/previous.log');
    }
    // Never clear the live pair before the separate snapshot is durable.
    for (final file in [rotated, current]) {
      if (await file.exists()) await file.delete();
    }
    return recent;
  });
}
