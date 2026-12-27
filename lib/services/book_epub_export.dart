import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';

import '../models/media_item.dart';
import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';
import 'platform_channel.dart';
import 'reader_epub_document.dart';
import 'book_txt_export.dart'
    show
        ExportChapterFailure,
        ExportTarget,
        ExportWriteException,
        formatExportFailureReason;

part 'epub_archive_writer.dart';

const _epubMimeType = 'application/epub+zip';
const _maxEpubExportChapters = 20000;
const _maxEpubExportBytes = 128 * 1024 * 1024;
const _maxEpubExportImageBytes = 16 * 1024 * 1024;

typedef EpubArchiveLoader = Future<Archive> Function();

/// A byte-oriented companion to the existing text sink. It uses the same
/// `fqapp/downloads` save path (Downloads on Android, Save As on desktop and
/// the system share sheet on iOS), without converting ZIP bytes to text.
abstract interface class EpubSink {
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  });
}

/// The file is complete and validated. It belongs to the exporter and only
/// remains available until the returned future completes.
abstract interface class FileEpubSink implements EpubSink {
  Future<ExportTarget> saveEpubFile({
    required String fileName,
    required File file,
  });
}

class PlatformEpubSink implements FileEpubSink {
  const PlatformEpubSink({this.directoryUri, this.saveToDirectory = false});

  static const _channel = AppMethodChannel('fqapp/downloads');

  /// Optional custom export directory (Android SAF tree URI or desktop path).
  final String? directoryUri;

  /// When true on desktop, saves directly into [directoryUri] or system
  /// Downloads without forcing a Save As dialog.
  final bool saveToDirectory;

  @override
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty) throw const ExportWriteException('EPUB 文件为空');
    return _save(fileName, {'bytes': bytes});
  }

  @override
  Future<ExportTarget> saveEpubFile({
    required String fileName,
    required File file,
  }) async {
    final size = await file.length();
    if (size <= 0 || size > _maxEpubExportBytes) {
      throw const ExportWriteException('EPUB 文件大小无效');
    }
    return _save(fileName, {'sourcePath': file.path, 'size': size});
  }

  Future<ExportTarget> _save(
    String fileName,
    Map<String, Object> content,
  ) async {
    final Map<String, Object?>? result;
    try {
      result = await _channel.invokeMapMethod<String, Object?>('saveBytes', {
        'fileName': fileName,
        ...content,
        if (directoryUri != null && directoryUri!.trim().isNotEmpty)
          'directoryUri': directoryUri!.trim(),
        if (saveToDirectory) 'saveToDirectory': true,
      });
    } on PlatformException catch (error) {
      throw ExportWriteException(
        error.message ?? '写入失败',
        error.code == 'cancelled',
      );
    } on MissingPluginException {
      throw const ExportWriteException('当前平台不支持导出 EPUB');
    }
    final path = result?['path'];
    if (path is! String || path.isEmpty) {
      throw const ExportWriteException('系统未返回导出路径');
    }
    final rawUri = result?['uri'];
    return ExportTarget(
      path: path,
      isPublic: result?['public'] == true,
      uri: rawUri is String && rawUri.isNotEmpty ? rawUri : null,
    );
  }
}

@immutable
class BookEpubExportState {
  const BookEpubExportState({
    this.running = false,
    this.building = false,
    this.writing = false,
    this.cancelled = false,
    this.completed = 0,
    this.total = 0,
    this.failed = 0,
    this.failedChapters = const [],
    this.target,
    this.message,
  });

  final bool running;
  final bool building;
  final bool writing;
  final bool cancelled;
  final int completed;
  final int total;

  /// Chapters that were unavailable from the selected source and omitted.
  final int failed;

  /// Detailed list of chapters that failed during this export.
  final List<ExportChapterFailure> failedChapters;

  final ExportTarget? target;
  final String? message;

  double get fraction => total == 0 ? 0 : completed / total;
  bool get canCancel => running && !building && !writing;
}

/// Builds one EPUB from the selected source's fresh directory and chapter
/// loader. The caller owns source routing; this class never substitutes a
/// local-book ID for an online ID or selects a different provider on failure.
/// Missing chapters are omitted and counted. Nothing reaches the save sink
/// until the complete ZIP has been closed and validated.
class BookEpubExport extends ValueNotifier<BookEpubExportState> {
  BookEpubExport({
    required this.sink,
    this.timeout = const Duration(seconds: 30),
  }) : super(const BookEpubExportState());

  final EpubSink sink;
  final Duration timeout;
  int _job = 0;
  bool _disposed = false;
  Completer<void>? _cancelSignal;

  // Only the front of the ordered window waits for cancellation. Reusing
  // one future for every race would retain the completed chapters as well.
  Future<T?> _waitFor<T>(int job, Future<T> operation) async {
    if (!_alive(job)) {
      operation.ignore();
      return null;
    }
    final signal = Completer<void>();
    _cancelSignal = signal;
    try {
      return await Future.any<T?>([operation, signal.future.then((_) => null)]);
    } finally {
      if (identical(_cancelSignal, signal)) _cancelSignal = null;
    }
  }

  Future<void> start({
    required String bookId,
    required String title,
    String author = '',
    required Future<List<Chapter>> Function(String bookId) directoryLoader,
    required Future<String> Function(Chapter chapter) chapterLoader,
    Map<String, Uint8List> sourceResources = const {},
    EpubArchiveLoader? localArchiveLoader,
    Uint8List? coverBytes,
    String? coverExtension,
    Future<Uint8List?> Function(String chapterId, String url)? imageLoader,
    String? fileNameOverride,
    List<int>? chapterNumbers,
  }) async {
    if (_disposed || value.running) return;
    final job = ++_job;
    value = const BookEpubExportState(running: true);
    if (!_alive(job)) return;

    final List<Chapter> chapters;
    try {
      final result = await _waitFor(
        job,
        directoryLoader(bookId).timeout(timeout),
      );
      if (!_alive(job) || result == null) return;
      chapters = result;
    } catch (_) {
      if (_alive(job)) {
        value = const BookEpubExportState(message: '导出失败：目录获取失败，请检查来源后重试');
      }
      return;
    }
    if (!_alive(job)) return;
    if (chapters.isEmpty) {
      value = const BookEpubExportState(message: '导出失败：没有可导出的章节');
      return;
    }
    if (chapters.length > _maxEpubExportChapters) {
      value = const BookEpubExportState(message: '导出失败：章节数量超过 EPUB 支持上限');
      return;
    }

    final failedChapters = <ExportChapterFailure>[];
    var completed = 0;
    var next = 0;
    final pending = <Future<(ChapterContent?, String?)>>[];

    BookEpubExportState state({
      bool running = false,
      bool building = false,
      bool writing = false,
      bool cancelled = false,
      String? message,
      ExportTarget? target,
    }) => BookEpubExportState(
      running: running,
      building: building,
      writing: writing,
      cancelled: cancelled,
      total: chapters.length,
      completed: completed,
      failed: failedChapters.length,
      failedChapters: List.unmodifiable(failedChapters),
      message: message,
      target: target,
    );

    Future<(ChapterContent?, String?)> load(Chapter chapter) async {
      try {
        final body = await chapterLoader(chapter).timeout(timeout);
        if (!_alive(job) || body.trim().isEmpty) return (null, '正文为空');
        final parsed = ChapterContent.fromCacheText(body);
        if (parsed.blocks.isEmpty) return (null, '正文为空');
        return (parsed, null);
      } catch (error) {
        return (null, formatExportFailureReason(error));
      }
    }

    void fillWindow() {
      while (_alive(job) && next < chapters.length && pending.length < 3) {
        pending.add(load(chapters[next++]));
      }
    }

    // Pause the packaging budget while waiting for the next chapter. Archive
    // loading and verification belong to the whole book, not a single request.
    final buildLimit = timeout < const Duration(minutes: 2)
        ? const Duration(minutes: 2)
        : timeout;
    final buildTime = Stopwatch();
    Duration remainingBudget() {
      final left = buildLimit - buildTime.elapsed;
      if (left <= Duration.zero) throw TimeoutException('EPUB 打包超时');
      return left;
    }

    Archive? localArchive;
    var triedArchive = false;
    Future<Uint8List?> loadImage(String id, String url) async {
      final path = readerEpubLocalResourcePath(url);
      if (path != null && localArchiveLoader != null) {
        if (!triedArchive) {
          triedArchive = true;
          final remaining = remainingBudget();
          try {
            localArchive = await _waitFor(
              job,
              localArchiveLoader().timeout(remaining),
            );
          } on TimeoutException {
            rethrow;
          } catch (_) {
            // A missing or changed source does not invalidate the saved text.
          }
        }
        if (!_alive(job)) return null;
        final archive = localArchive;
        if (archive != null) {
          final entry = archive.findFile(path);
          if (entry == null ||
              !entry.isFile ||
              entry.size > _maxEpubExportImageBytes) {
            return null;
          }
          try {
            return entry.readBytes();
          } catch (_) {
            // Invalid image payloads retain their alt text.
            return null;
          } finally {
            entry.clear();
          }
        }
      }
      if (imageLoader == null) return null;
      final remaining = remainingBudget();
      return _waitFor<Uint8List?>(
        job,
        _loadOptionalImage(imageLoader, id, url).timeout(remaining),
      );
    }

    value = state(running: true);
    if (!_alive(job)) return;
    final destination = sink;
    Directory? stage;
    var writing = false;
    try {
      File? file;
      if (destination is FileEpubSink) {
        final root = Platform.isAndroid
            ? await getTemporaryDirectory()
            : Directory.systemTemp;
        final directory = await root.createTemp('epub-export-');
        stage = directory;
        if (!_alive(job)) return;
        file = File('${directory.path}${Platform.pathSeparator}book.epub');
      }
      final OutputStream output = file == null
          ? OutputMemoryStream()
          : OutputFileStream(file.path, bufferSize: 128 * 1024);
      buildTime.start();
      try {
        final writer = _EpubArchiveWriter(
          output,
          sourceResources: sourceResources,
          coverBytes: coverBytes,
          coverExtension: coverExtension,
          imageLoader: loadImage,
          cancelled: () => !_alive(job),
        );
        fillWindow();
        for (var index = 0; index < chapters.length; index++) {
          if (!_alive(job)) return;
          buildTime.stop();
          final loaded = await _waitFor(job, pending.removeAt(0));
          if (!_alive(job) || loaded == null) return;
          buildTime.start();
          final chapter = chapters[index];
          final (content, reason) = loaded;
          if (content == null) {
            final ordinal =
                chapterNumbers != null && index < chapterNumbers.length
                ? chapterNumbers[index]
                : index + 1;
            failedChapters.add(
              ExportChapterFailure(
                chapterNumber: ordinal,
                chapterId: chapter.itemId,
                title: chapter.title,
                reason: reason ?? '正文不可用',
              ),
            );
          } else {
            await writer.addChapter(chapter.itemId, chapter.title, content);
            if (!_alive(job)) return;
            remainingBudget();
          }
          completed++;
          value = state(running: true);
          fillWindow();
          if (index + 1 < chapters.length) await writer.yieldIfNeeded();
        }
        if (!_alive(job)) return;
        if (completed == failedChapters.length) {
          value = state(message: '导出失败：没有可用章节正文，未写入文件');
          return;
        }
        value = state(running: true, building: true);
        if (!_alive(job)) return;
        writer.finish(title, author);
      } finally {
        localArchive = null;
        output.closeSync();
      }

      final count = completed - failedChapters.length;
      late final Uint8List bytes;
      if (file != null) {
        final remaining = remainingBudget();
        final validation = _validateEpubFile(file.path, count);
        await validation.timeout(
          remaining,
          onTimeout: () {
            // The worker still owns a read handle. Let it close the file
            // before deleting the staging directory, especially on Windows.
            final pendingStage = stage!;
            stage = null;
            validation.whenComplete(() => _discardStage(pendingStage)).ignore();
            throw TimeoutException('EPUB 校验超时');
          },
        );
      } else {
        bytes = (output as OutputMemoryStream).getBytes();
        _validateEpubArchive(InputMemoryStream(bytes), count);
      }
      if (!_alive(job)) return;
      remainingBudget();
      writing = true;
      value = state(running: true, writing: true);
      if (!_alive(job)) return;
      final fileName =
          (fileNameOverride != null && fileNameOverride.trim().isNotEmpty)
          ? fileNameOverride.trim()
          : epubExportFileName(title);
      final target = destination is FileEpubSink
          ? await destination.saveEpubFile(fileName: fileName, file: file!)
          : await destination.saveEpub(fileName: fileName, bytes: bytes);
      if (!_alive(job)) return;
      final where = target.isPublic ? target.path : '${target.path}（应用私有目录）';
      final missing = failedChapters.isEmpty
          ? ''
          : '，${failedChapters.length} 章正文不可用，已跳过';
      value = state(
        target: target,
        message: '已导出《${_plainReportTitle(title)}》$count 章$missing\n$where',
      );
    } catch (error) {
      if (!_alive(job)) return;
      if (!writing) {
        value = state(message: '导出失败：EPUB 打包或校验失败，未写入文件');
      } else {
        final cancelled = error is ExportWriteException && error.cancelled;
        value = state(
          cancelled: cancelled,
          message: cancelled
              ? '已取消保存 EPUB，未生成可见文件'
              : error is ExportWriteException
              ? '导出失败：文件写入失败：${error.message}'
              : '导出失败：文件写入失败，请重试',
        );
      }
    } finally {
      final directory = stage;
      if (directory != null) await _discardStage(directory);
    }
  }

  static Future<void> _discardStage(Directory directory) async {
    try {
      await directory.delete(recursive: true);
    } on FileSystemException catch (error) {
      debugPrint('EPUB 临时目录清理失败：$error');
    }
  }

  void cancel() {
    if (_disposed || !value.canCancel) return;
    ++_job;
    final signal = _cancelSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    final current = value;
    value = BookEpubExportState(
      cancelled: true,
      completed: current.completed,
      total: current.total,
      failed: current.failed,
      failedChapters: current.failedChapters,
      message: '已取消导出，未写入文件',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    ++_job;
    final signal = _cancelSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    super.dispose();
  }

  bool _alive(int job) => !_disposed && job == _job;
}

@immutable
class EpubExportChapter {
  const EpubExportChapter({
    required this.id,
    required this.title,
    required this.body,
  });

  final String id;
  final String title;
  final String body;
}

@immutable
class ImportedBookEpubSource {
  const ImportedBookEpubSource({
    required this.book,
    required this.chapters,
    required this.chapterBodies,
    required this.resources,
    required this.coverBytes,
    required this.coverExtension,
  });

  final ImportedBook book;
  final List<Chapter> chapters;
  final Map<String, String> chapterBodies;
  final Map<String, Uint8List> resources;
  final Uint8List? coverBytes;
  final String? coverExtension;
}

/// Creates and validates an EPUB 3 package with a stored-first mimetype,
/// EPUB2-compatible NCX, EPUB3 XHTML navigation, OPF manifest/spine, chapters,
/// optional cover and locally available chapter images.
Future<Uint8List> buildEpubArchive({
  required String title,
  required String author,
  required List<EpubExportChapter> chapters,
  Map<String, Uint8List> sourceResources = const {},
  Uint8List? coverBytes,
  String? coverExtension,
  Future<Uint8List?> Function(String chapterId, String url)? imageLoader,
}) async {
  if (chapters.isEmpty || chapters.length > _maxEpubExportChapters) {
    throw const FormatException('EPUB章节数量无效');
  }

  final output = OutputMemoryStream();
  try {
    final writer = _EpubArchiveWriter(
      output,
      sourceResources: sourceResources,
      coverBytes: coverBytes,
      coverExtension: coverExtension,
      imageLoader: imageLoader == null
          ? null
          : (id, url) => _loadOptionalImage(imageLoader, id, url),
    );
    for (final chapter in chapters) {
      await writer.addChapter(
        chapter.id,
        chapter.title,
        ChapterContent.fromCacheText(chapter.body),
      );
    }
    writer.finish(title, author);
    final bytes = output.getBytes();
    _validateEpubArchive(InputMemoryStream(bytes), chapters.length);
    return bytes;
  } finally {
    output.closeSync();
  }
}

String? _imageSourceKey(String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  if (uri.scheme == 'epub-resource' && !uri.hasAuthority) {
    final path = readerEpubLocalResourcePath(raw);
    return path == null ? null : 'resource:$path';
  }
  if (uri.scheme == 'http' || uri.scheme == 'https') return 'url:$raw';
  return null;
}

String? _sniffImageExtension(Uint8List bytes) =>
    _sniffOnlyImageExtension(bytes);

String? _safeImageExtension(String declaredExtension, Uint8List bytes) {
  final detected = _sniffOnlyImageExtension(bytes);
  if (detected == null) return null;
  final declared = declaredExtension.toLowerCase();
  if (declared.isNotEmpty &&
      declared != detected &&
      !(declared == 'jpeg' && detected == 'jpg')) {
    return null;
  }
  return detected;
}

String? _sniffOnlyImageExtension(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47) {
    return 'png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return 'jpg';
  }
  if (bytes.length >= 6 &&
      (String.fromCharCodes(bytes.take(6)) == 'GIF87a' ||
          String.fromCharCodes(bytes.take(6)) == 'GIF89a')) {
    return 'gif';
  }
  if (bytes.length >= 12 &&
      String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
      String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
    return 'webp';
  }
  final prefix = utf8
      .decode(
        bytes.take(min(bytes.length, 256)).toList(growable: false),
        allowMalformed: true,
      )
      .trimLeft();
  if (prefix.startsWith('<svg') ||
      prefix.startsWith('<?xml') && prefix.contains('<svg')) {
    return 'svg';
  }
  return null;
}

String _mediaTypeForImage(String extension) => switch (extension) {
  'png' => 'image/png',
  'jpg' || 'jpeg' => 'image/jpeg',
  'gif' => 'image/gif',
  'webp' => 'image/webp',
  'svg' => 'image/svg+xml',
  'avif' => 'image/avif',
  _ => 'application/octet-stream',
};

String _newEpubIdentifier() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return 'urn:uuid:${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String _xmlText(String value) => _xmlSafe(
  value,
).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

String _xmlAttribute(String value) =>
    _xmlText(value).replaceAll('"', '&quot;').replaceAll("'", '&apos;');

String _xmlSafe(String value) => String.fromCharCodes([
  for (final rune in value.runes)
    if (rune == 0x9 ||
        rune == 0xa ||
        rune == 0xd ||
        (rune >= 0x20 && rune <= 0xd7ff) ||
        (rune >= 0xe000 && rune <= 0xfffd && rune != 0xfffe) ||
        (rune >= 0x10000 && rune <= 0x10ffff))
      rune,
]);

String _plainReportTitle(String title) =>
    title.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim().ifEmpty('未命名书籍');

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

/// Keeps a safe extension and caps the suggested stem by Unicode code point.
String epubExportFileName(String title) {
  var stem = title
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceAll(RegExp(r'^[.\s]+|[.\s]+$'), '');
  if (stem.isEmpty) stem = 'book';
  final runes = stem.runes.toList();
  if (runes.length > 80) {
    stem = String.fromCharCodes(runes.take(80)).trimRight();
  }
  return '$stem.epub';
}

const _epubStyles = '''
body { font-family: serif; line-height: 1.75; margin: 5%; }
h1 { font-size: 1.35em; margin: 0 0 1.4em; }
p { text-indent: 2em; margin: 0 0 .8em; white-space: pre-wrap; }
pre { white-space: pre-wrap; font-family: monospace; }
table { border-collapse: collapse; max-width: 100%; }
th, td { border: 1px solid #888; padding: .25em .4em; }
figure { margin: 1em 0; text-align: center; }
img { height: auto; max-width: 100%; }
''';

/// Reads the real imported-book chapter files and retained EPUB publication.
/// This path is intentionally local-only: online books are exported by the
/// cache-page loader, preserving their source routing and cache semantics.
Future<ImportedBookEpubSource?> loadImportedBookEpubSource(
  ImportedBookStore store,
  String bookId,
) async {
  final book = await store.book(bookId);
  if (book == null || (book.format != 'epub' && book.format != 'txt')) {
    return null;
  }

  List<String>? sourceChapterBodies;
  List<int>? sourceSpineOrder;
  Map<String, Uint8List> sourceResources = const {};
  if (book.format == 'epub') {
    final sourcePath = '${book.directory}${Platform.pathSeparator}source.epub';
    // The imported directory already contains source.epub. Avoid preparing or
    // mutating the reader's derived publication cache during export.
    try {
      final sourceFile = File(sourcePath);
      if (await sourceFile.exists()) {
        final sourceBytes = await sourceFile.readAsBytes();
        if (book.sourceSha256 != null &&
                sha256.convert(sourceBytes).toString() != book.sourceSha256 ||
            book.sourceByteLength != null &&
                sourceBytes.length != book.sourceByteLength) {
          throw const FormatException('保留的 EPUB 原书文档与导入记录不匹配');
        }
        final sourceData = await Isolate.run<Map<String, Object?>>(() {
          final parsed = parseImportedBookBytes(
            fileName: 'source.epub',
            bytes: sourceBytes,
          );
          return {
            'chapters': [for (final chapter in parsed.chapters) chapter.text],
            'spine': [
              for (final section in parsed.epub!.sections) section.spineIndex,
            ],
            'resources': parsed.epub?.resources ?? const <String, Uint8List>{},
          };
        });
        sourceChapterBodies = (sourceData['chapters'] as List).cast<String>();
        final order = (sourceData['spine'] as List).cast<int>()..sort();
        if (order.length == book.chapters.length &&
            order.toSet().length == order.length &&
            order.every(
              (index) => index >= 0 && index < book.chapters.length,
            ) &&
            sourceChapterBodies.length == book.chapters.length) {
          sourceSpineOrder = order;
        } else {
          sourceChapterBodies = null;
        }
        sourceResources = (sourceData['resources'] as Map)
            .cast<String, Uint8List>();
      }
    } catch (_) {
      // The preserved chapter files remain an independent readable source.
    }
  }

  final result = <Chapter>[];
  final chapterBodies = <String, String>{};
  final order =
      sourceSpineOrder ??
      List<int>.generate(book.chapters.length, (index) => index);
  for (final index in order) {
    final chapter = book.chapters[index];
    try {
      chapterBodies[chapter.itemId] = await store.chapterText(
        bookId,
        chapter.itemId,
      );
      result.add(chapter);
    } catch (_) {
      if (sourceChapterBodies != null && index < sourceChapterBodies.length) {
        chapterBodies[chapter.itemId] = sourceChapterBodies[index];
        result.add(chapter);
      }
    }
  }
  if (result.isEmpty) return null;

  Uint8List? coverBytes;
  String? coverExtension;
  final coverPath = book.coverPath;
  if (coverPath != null) {
    try {
      final coverFile = File(coverPath);
      if (await coverFile.exists()) {
        coverBytes = await coverFile.readAsBytes();
        coverExtension = coverFile.path.split('.').last.toLowerCase();
      }
    } catch (_) {
      coverBytes = null;
    }
  }
  return ImportedBookEpubSource(
    book: book,
    chapters: result,
    chapterBodies: Map.unmodifiable(chapterBodies),
    resources: sourceResources,
    coverBytes: coverBytes,
    coverExtension: coverExtension,
  );
}
