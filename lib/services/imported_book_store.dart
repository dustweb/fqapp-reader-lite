import 'platform_channel.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';

import '../models/media_item.dart';
import '../models/txt_toc_rule.dart';
import 'chapter_text_formatter.dart';
import 'library_store.dart';
import 'local_pdf_document.dart';
import 'local_mobi_parser.dart';
import 'local_azw3_parser.dart';
import 'reader_epub_document.dart';
import 'reader_bookmark_store.dart';
import 'reader_chapter_order.dart';
import 'reader_history.dart';
import 'reader_mark_migration.dart';
import 'reader_mark_moves.dart';
import 'reader_style_store.dart';
import 'reader_underline_store.dart';
import 'txt_text_pipeline.dart';
import 'txt_toc_rule_store.dart';
import 'txt_toc_splitter.dart';

part 'imported_manifest_cache.dart';
part 'imported_book_source.dart';
part 'imported_book_migration.dart';

const _maxBookFileBytes = 32 * 1024 * 1024;
const _maxExpandedEpubBytes = 64 * 1024 * 1024;
const _maxEpubEntries = 4000;
const _maxImportedChapters = 20000;
const _maxEpubNavigationNodes = 50000;
const _maxEpubNavigationDepth = 64;
const _bookIdPattern = r'^local_[0-9]+_[a-f0-9]+$';

// Cover storage mirrors Legado: the artwork is read with a byte cap, sniffed by
// magic number instead of trusting the declared media type, shrunk to
// [_maxCoverImageEdge] and re-encoded — PNG while transparency survives, JPEG
// otherwise.  SVG artwork stays verbatim and is drawn by flutter_svg.
const _maxCoverResourceBytes = 8 * 1024 * 1024;
const _maxCoverDocumentBytes = 1024 * 1024;
const _maxCoverImageEdge = 1600;
const _maxCoverAlphaScanPixels = 512 * 1000;
const _coverJpegQuality = 90;

typedef TxtEncodingSelector = Future<TxtEncoding?> Function(String fileName);

typedef InstallTxtChapters =
    Future<void> Function(
      ReaderMarkMigration bookmarks,
      ReaderMarkMigration underlines, {
      required ReaderHistory history,
      required Map<String, dynamic>? previousPosition,
      required Map<String, dynamic> position,
    });
const _coverFilePattern = r'^cover\.(?:png|jpg|svg)$';
const _coverHint =
    r'(?:^|[/_.~\-])(cover|frontcover|titlepage|title-page)(?:$|[/_.~\-])';

final _coverHintPattern = RegExp(_coverHint, caseSensitive: false);

/// An imported book and its ordered local chapter catalogue.
///
/// [directory] is the book's own private folder and [coverFile] the cover
/// stored inside it, or null when the source document carried none.  The
/// absolute path handed to the shelf is derived from the two, which is how
/// Legado keeps an extracted cover next to the book it belongs to.
class ImportedBook {
  final String id;
  final String title;
  final String author;
  final String format;
  final DateTime addedAt;
  final List<Chapter> chapters;
  final String directory;
  final String? coverFile;
  final String? sourceFile;
  final String? originalSourceFile;
  final String? tocRuleId;
  final String? tocRuleName;
  final String? tocRulePattern;
  final String? sourceSha256;
  final int? sourceByteLength;
  final String? sourceFileName;
  final String? _sourceToken;
  final TxtEncoding? txtEncoding;
  final int? epubChapterCount;
  final List<String> _chapterFiles;

  ImportedBook._({
    required this.id,
    required this.title,
    required this.author,
    required this.format,
    required this.addedAt,
    required this.directory,
    required this.coverFile,
    required List<Chapter> chapters,
    required List<String> chapterFiles,
    this.sourceFile,
    this.originalSourceFile,
    this.tocRuleId,
    this.tocRuleName,
    this.tocRulePattern,
    this.sourceSha256,
    this.sourceByteLength,
    this.sourceFileName,
    this._sourceToken,
    this.txtEncoding,
    this.epubChapterCount,
  }) : chapters = List.unmodifiable(chapters),
       _chapterFiles = List.unmodifiable(chapterFiles);

  List<String> get chapterFiles => _chapterFiles;

  // Keep the first match, as indexWhere did. This index lives only as long as
  // the immutable manifest, including when it is evicted or replaced.
  late final Map<String, int> _chapterIndices = {
    for (var i = chapters.length - 1; i >= 0; i--) chapters[i].itemId: i,
  };

  int chapterIndex(String chapterId) => _chapterIndices[chapterId] ?? -1;

  /// Open the retained source once per export. The compressed data stays in
  /// memory, but only entries requested by the selected text are inflated.
  Future<Archive> openEpubArchive() {
    final path = '$directory${Platform.pathSeparator}source.epub';
    final length = sourceByteLength;
    final hash = sourceSha256;
    return Isolate.run(() async {
      final source = File(path);
      final size = await source.length();
      if (size > _maxBookFileBytes || length != null && length != size) {
        throw const FormatException('保留的 EPUB 原书长度不匹配');
      }
      final bytes = await source.readAsBytes();
      if (bytes.length != size ||
          hash != null && sha256.convert(bytes).toString() != hash) {
        throw const FormatException('保留的 EPUB 原书文档与导入记录不匹配');
      }
      if (hash == null || length == null) {
        // Old imports lack a stable fingerprint. Require the same complete
        // publication validation as before, without re-reading chapter files.
        final resources = _parseEpub('source', bytes).epub!.resources;
        final archive = Archive();
        for (final entry in resources.entries) {
          archive.add(ArchiveFile.bytes(entry.key, entry.value));
        }
        return archive;
      }
      return _decodeEpubArchive(bytes);
    });
  }

  /// Absolute path of the stored cover, or null when the book has none.
  ///
  /// The shelf renders it as a local file; a path that no longer resolves (data
  /// cleared, app reinstalled) falls back to the default cover at draw time.
  String? get coverPath {
    final file = coverFile;
    if (file == null) return null;
    return '$directory${Platform.pathSeparator}$file';
  }

  /// The shelf entry for this book. A book without artwork keeps an empty
  /// cover so the shelf paints its own default cover instead of a broken image.
  MediaItem toMediaItem() => MediaItem(
    id: id,
    title: title,
    cover: coverPath ?? '',
    author: author,
    badge: '本地',
    ep: (epubChapterCount ?? chapters.length).toString(),
    kind: 'book',
  );

  Map<String, dynamic> _toManifest() => {
    'id': id,
    'title': title,
    'author': author,
    'format': format,
    'addedAt': addedAt.millisecondsSinceEpoch,
    'cover': coverFile,
    if (sourceFile != null) 'sourceFile': sourceFile,
    if (originalSourceFile != null) 'originalSourceFile': originalSourceFile,
    if (tocRuleId != null) 'tocRuleId': tocRuleId,
    if (tocRuleName != null) 'tocRuleName': tocRuleName,
    if (tocRulePattern != null) 'tocRulePattern': tocRulePattern,
    if (sourceSha256 != null) 'sourceSha256': sourceSha256,
    if (sourceByteLength != null) 'sourceByteLength': sourceByteLength,
    if (sourceFileName != null) 'sourceFileName': sourceFileName,
    if (_sourceToken != null) 'sourceToken': _sourceToken,
    if (txtEncoding != null) 'txtEncoding': txtEncoding!.name,
    if (epubChapterCount != null) 'epubChapterCount': epubChapterCount,
    'chapters': [
      for (var index = 0; index < chapters.length; index++)
        {
          'id': chapters[index].itemId,
          'title': chapters[index].title,
          'file': _chapterFiles[index],
          if (chapters[index].volumeName.isNotEmpty)
            'volumeName': chapters[index].volumeName,
        },
    ],
  };
}

@immutable
class ImportedTxtOriginal {
  const ImportedTxtOriginal({required this.bytes, required this.isExactBytes});

  final Uint8List bytes;
  final bool isExactBytes;
}

/// One parsed chapter before it is stored in the app-private directory.
@immutable
class ParsedBookChapter {
  final String title;
  final String text;
  final String volumeName;
  const ParsedBookChapter({
    required this.title,
    required this.text,
    this.volumeName = '',
  });
}

/// Cover artwork decoded from the source document, in the shape it is stored
/// in: raster artwork is re-encoded (PNG while transparency survives, JPEG
/// otherwise) and SVG is kept verbatim for flutter_svg.
@immutable
class ParsedBookCover {
  final Uint8List bytes;
  final String extension;
  const ParsedBookCover({required this.bytes, required this.extension});
}

/// Parsed book data, independent of Flutter and filesystem state.
@immutable
class ParsedImportedBook {
  final String title;
  final String author;
  final String format;
  final ParsedBookCover? cover;
  final List<ParsedBookChapter> chapters;
  final ParsedReaderEpubPublication? epub;
  final String? normalizedTxtSource;
  final String? tocRuleId;
  final String? tocRuleName;
  final String? tocRulePattern;

  ParsedImportedBook({
    required this.title,
    required this.author,
    required this.format,
    required List<ParsedBookChapter> chapters,
    this.cover,
    this.epub,
    this.normalizedTxtSource,
    this.tocRuleId,
    this.tocRuleName,
    this.tocRulePattern,
  }) : chapters = List.unmodifiable(chapters);
}

@immutable
class PickedBookDescriptor {
  const PickedBookDescriptor({
    required this.token,
    required this.name,
    required this.relativePath,
    this.size = -1,
  });

  final String token;
  final String name;
  final String relativePath;
  final int size;

  static PickedBookDescriptor? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final token = raw['token']?.toString().trim() ?? '';
    final name = raw['name']?.toString().trim() ?? '';
    if (token.isEmpty || name.isEmpty) return null;
    final rel = raw['relativePath']?.toString().trim() ?? name;
    final size = raw['size'] is num ? (raw['size'] as num).toInt() : -1;
    return PickedBookDescriptor(
      token: token,
      name: name,
      relativePath: rel.isEmpty ? name : rel,
      size: size,
    );
  }
}

@immutable
class PickedBookFolder {
  const PickedBookFolder({
    required this.folderName,
    required this.files,
    this.truncated = false,
  });

  final String folderName;
  final List<PickedBookDescriptor> files;
  final bool truncated;
}

@immutable
class BatchImportProgress {
  const BatchImportProgress({
    required this.currentIndex,
    required this.total,
    required this.currentName,
    required this.importedCount,
    required this.skippedCount,
    required this.failedCount,
  });

  final int currentIndex;
  final int total;
  final String currentName;
  final int importedCount;
  final int skippedCount;
  final int failedCount;
}

@immutable
class BatchImportFailure {
  const BatchImportFailure({required this.name, required this.reason});
  final String name;
  final String reason;
}

@immutable
class BatchImportResult {
  const BatchImportResult({
    required this.imported,
    required this.skippedDuplicates,
    required this.failures,
    this.cancelled = false,
    this.grantLimitedCopies = const [],
  });

  final List<ImportedBook> imported;
  final List<String> skippedDuplicates;
  final List<BatchImportFailure> failures;
  final bool cancelled;
  final List<String> grantLimitedCopies;
}

/// Local imported-book persistence. Book text is stored as private chapter
/// files; EPUB sources are retained privately for parser upgrades, never uploaded.
class ImportedBookStore {
  ImportedBookStore({Future<Directory> Function()? rootDirectoryProvider})
    : _rootDirectoryProvider =
          rootDirectoryProvider ?? getApplicationSupportDirectory;

  static final ImportedBookStore instance = ImportedBookStore();
  static const _picker = AppMethodChannel('fqapp/local_books');
  static bool isLocalBookId(String id) => RegExp(_bookIdPattern).hasMatch(id);

  final Future<Directory> Function() _rootDirectoryProvider;
  Future<Directory>? _rootFuture;
  static final _random = Random.secure();

  /// Manifests read by [chapterText], LRU-bounded so a large shelf cannot grow
  /// it without limit; import and delete invalidate the affected book.
  final _chapterManifests = ImportedManifestCache<ImportedBook>();
  final _opening = <String, Future<ImportedBook?>>{};
  final _pendingMigrations = <String, _PendingMigration>{};

  Future<Directory> _root() => _rootFuture ??= _createRoot();

  void invalidateCache(String id) => _chapterManifests.remove(id);

  Future<ImportedBook?> pickAndImport({
    TxtTocRule? tocRule,
    String? customTocPattern,
    TxtEncodingSelector? selectTxtEncoding,
  }) async {
    final selected = await _picker.invokeMapMethod<Object?, Object?>(
      'pickBookFile',
    );
    if (selected == null) return null;
    try {
      return await _importPickedPayload(
        selected,
        tocRule: tocRule,
        customTocPattern: customTocPattern,
        selectTxtEncoding: selectTxtEncoding,
      );
    } finally {
      await releasePickedBooks();
    }
  }

  Future<List<PickedBookDescriptor>?> pickBookFiles() async {
    final raw = await _picker.invokeMethod<List<Object?>>('pickBookFiles');
    if (raw == null) return null;
    final descriptors = [
      for (final item in raw) ?PickedBookDescriptor.fromMap(item),
    ];
    if (descriptors.isEmpty) {
      await releasePickedBooks();
      return null;
    }
    return descriptors;
  }

  Future<PickedBookFolder?> pickBookFolder() async {
    final raw = await _picker.invokeMapMethod<Object?, Object?>(
      'pickBookFolder',
    );
    if (raw == null) return null;
    final folderName = raw['folderName']?.toString().trim() ?? '所选文件夹';
    final truncated = raw['truncated'] == true;
    final rawFiles = raw['files'];
    final files = <PickedBookDescriptor>[
      if (rawFiles is List)
        for (final item in rawFiles) ?PickedBookDescriptor.fromMap(item),
    ];
    if (files.isEmpty) await releasePickedBooks();
    return PickedBookFolder(
      folderName: folderName,
      files: files,
      truncated: truncated,
    );
  }

  Future<Map<Object?, Object?>?> readPickedBook(String token) => _picker
      .invokeMapMethod<Object?, Object?>('readPickedBook', {'token': token});

  Future<void> releasePickedBooks() async {
    try {
      await _picker.invokeMethod<void>('releasePickedBooks');
    } catch (_) {}
  }

  Future<ImportedBook> _importPickedPayload(
    Map<Object?, Object?> selected, {
    _Refresh? refresh,
    TxtTocRule? tocRule,
    String? customTocPattern,
    List<TxtTocRule>? enabledTocRules,
    TxtEncodingSelector? selectTxtEncoding,
  }) async {
    final fileName = selected['name']?.toString() ?? '';
    final decodedText = selected['text'] is String
        ? selected['text'] as String
        : null;
    final sourceByteLength = selected['byteLength'] is int
        ? selected['byteLength'] as int
        : null;
    final rawBytes = selected['bytes'];
    final bytes = rawBytes is Uint8List
        ? rawBytes
        : rawBytes is List<int>
        ? Uint8List.fromList(rawBytes)
        : null;
    final isTxt = fileName.toLowerCase().endsWith('.txt');
    if (fileName.isEmpty ||
        (isTxt && (decodedText == null && bytes == null)) ||
        (!isTxt && bytes == null)) {
      throw const FormatException('无法读取所选文件');
    }
    return _importWithEncodingChoice(
      fileName: fileName,
      refresh: refresh,
      sourceToken: selected['sourceToken'] as String?,
      bytes: bytes ?? Uint8List(0),
      decodedText: decodedText,
      sourceByteLength: sourceByteLength,
      tocRule: tocRule,
      customTocPattern: customTocPattern,
      enabledTocRules: enabledTocRules,
      selectTxtEncoding: selectTxtEncoding,
    );
  }

  Future<ImportedBook> _importWithEncodingChoice({
    required String fileName,
    required Uint8List bytes,
    _Refresh? refresh,
    String? sourceToken,
    String? decodedText,
    int? sourceByteLength,
    TxtTocRule? tocRule,
    String? customTocPattern,
    List<TxtTocRule>? enabledTocRules,
    TxtEncodingSelector? selectTxtEncoding,
  }) async {
    Future<ImportedBook> write(TxtEncoding? encoding) => _writeBook(
      fileName: fileName,
      bytes: bytes,
      refresh: refresh,
      sourceToken: sourceToken,
      txtEncoding: encoding,
      decodedText: decodedText,
      sourceByteLength: sourceByteLength,
      tocRule: tocRule,
      customTocPattern: customTocPattern,
      enabledTocRules: enabledTocRules,
    );
    try {
      // A newly picked file may use a different encoding. Only reuse an
      // explicit encoding when refreshing the existing source on open.
      if (!fileName.toLowerCase().endsWith('.txt')) return await write(null);
      final bom = txtEncodingFromBom(bytes);
      final previous = sourceToken == null ? refresh?.previous : null;
      return await write(bom ?? await previous?._manualEncoding());
    } on TxtEncodingSelectionRequired {
      final selected = await selectTxtEncoding?.call(fileName);
      if (selected == null) {
        throw const FormatException('已取消编码选择，未导入文件');
      }
      return write(selected);
    }
  }

  /// Imports a list of picked book descriptors sequentially (keeping peak
  /// memory bounded to one book at a time), with SHA-256 + title/format
  /// deduplication, progress callbacks, and cooperative cancellation.
  Future<BatchImportResult> importBatch(
    List<PickedBookDescriptor> descriptors, {
    TxtTocRule? tocRule,
    bool skipDuplicates = true,
    void Function(BatchImportProgress progress)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function(ImportedBook book)? onBookImported,
    TxtEncodingSelector? selectTxtEncoding,
  }) async {
    await TxtTocRuleStore.instance.load();
    final enabledRules = TxtTocRuleStore.instance.enabledRules;
    final effectiveRule =
        tocRule ??
        TxtTocRuleStore.instance.ruleById(
          TxtTocRuleStore.instance.defaultRuleId,
        );

    final existingBooks = skipDuplicates
        ? await books()
        : const <ImportedBook>[];
    final knownHashes = <String>{
      for (final b in existingBooks)
        if (b.sourceSha256 != null && b.sourceSha256!.isNotEmpty)
          b.sourceSha256!,
    };
    final knownLegacyKeys = <(String, String)>{
      for (final b in existingBooks) (b.title.trim().toLowerCase(), b.format),
    };

    final imported = <ImportedBook>[];
    final skipped = <String>[];
    final failures = <BatchImportFailure>[];
    final grantLimitedCopies = <String>[];
    var cancelled = false;

    try {
      for (var i = 0; i < descriptors.length; i++) {
        if (isCancelled?.call() == true) {
          cancelled = true;
          break;
        }
        final item = descriptors[i];
        onProgress?.call(
          BatchImportProgress(
            currentIndex: i + 1,
            total: descriptors.length,
            currentName: item.name,
            importedCount: imported.length,
            skippedCount: skipped.length,
            failedCount: failures.length,
          ),
        );
        try {
          if (item.size > _maxBookFileBytes) {
            throw const FormatException('文件超过 32 MB 上限');
          }
          final payload = await readPickedBook(item.token);
          if (payload == null) {
            throw const FormatException('无法读取文件内容');
          }
          final fileName = payload['name']?.toString().trim().isNotEmpty == true
              ? payload['name']!.toString().trim()
              : item.name;
          final isTxt = fileName.toLowerCase().endsWith('.txt');
          final decodedText = payload['text'] is String
              ? payload['text'] as String
              : null;
          final rawBytes = payload['bytes'];
          final bytes = rawBytes is Uint8List
              ? rawBytes
              : rawBytes is List<int>
              ? Uint8List.fromList(rawBytes)
              : Uint8List(0);
          final sourceByteLength = payload['byteLength'] is int
              ? payload['byteLength'] as int
              : bytes.length;

          if (skipDuplicates) {
            final hash = _computeSourceSha256(
              isTxt: isTxt,
              bytes: bytes,
              decodedText: decodedText,
            );
            final (candidateTitle, _) = splitTitleAndAuthor(
              _fileTitle(fileName),
              '',
            );
            final legacyKey = (
              candidateTitle.trim().toLowerCase(),
              isTxt
                  ? 'txt'
                  : fileName.toLowerCase().endsWith('.pdf')
                  ? 'pdf'
                  : fileName.toLowerCase().endsWith('.mobi')
                  ? 'mobi'
                  : fileName.toLowerCase().endsWith('.azw3')
                  ? 'azw3'
                  : 'epub',
            );
            if (knownHashes.contains(hash) ||
                knownLegacyKeys.contains(legacyKey)) {
              skipped.add(item.relativePath);
              continue;
            }
          }

          final book = await _importWithEncodingChoice(
            fileName: fileName,
            sourceToken: payload['sourceToken'] as String?,
            bytes: bytes,
            decodedText: decodedText,
            sourceByteLength: sourceByteLength,
            tocRule: effectiveRule,
            enabledTocRules: enabledRules,
            selectTxtEncoding: selectTxtEncoding,
          );
          if (book.sourceSha256 != null) knownHashes.add(book.sourceSha256!);
          knownLegacyKeys.add((book.title.trim().toLowerCase(), book.format));
          if (onBookImported != null) await onBookImported(book);
          imported.add(book);
          if (payload['sourceGrantLimit'] == true) {
            grantLimitedCopies.add(item.relativePath);
          }
        } catch (error) {
          final reason = error is FormatException
              ? error.message
              : error.toString().replaceFirst('Exception: ', '');
          failures.add(
            BatchImportFailure(name: item.relativePath, reason: reason),
          );
        }
      }
    } finally {
      await releasePickedBooks();
    }
    return BatchImportResult(
      imported: imported,
      skippedDuplicates: skipped,
      failures: failures,
      cancelled: cancelled,
      grantLimitedCopies: grantLimitedCopies,
    );
  }

  static String _computeSourceSha256({
    required bool isTxt,
    required Uint8List bytes,
    String? decodedText,
  }) {
    if (isTxt) {
      if (bytes.isNotEmpty) return sha256.convert(bytes).toString();
      final text = decodedText ?? _decodeText(bytes);
      return sha256.convert(utf8.encode(normalizeTxtSource(text))).toString();
    }
    return sha256.convert(bytes).toString();
  }

  Future<Directory> _createRoot() async {
    final support = await _rootDirectoryProvider();
    final root = Directory(
      '${support.path}${Platform.pathSeparator}imported_books',
    );
    await root.create(recursive: true);
    await _recoverInterruptedUpdates(root, _pendingMigrations);
    return root;
  }

  /// Parses a chosen TXT or EPUB in a worker isolate and persists its chapters.
  Future<ImportedBook> importBytes({
    required String fileName,
    required Uint8List bytes,
    String? decodedText,
    TxtEncoding? txtEncoding,
    int? sourceByteLength,
    TxtTocRule? tocRule,
    String? customTocPattern,
    List<TxtTocRule>? enabledTocRules,
  }) => _writeBook(
    fileName: fileName,
    bytes: bytes,
    decodedText: decodedText,
    txtEncoding: txtEncoding,
    sourceByteLength: sourceByteLength,
    tocRule: tocRule,
    customTocPattern: customTocPattern,
    enabledTocRules: enabledTocRules,
  );

  Future<ImportedBook> _writeBook({
    required String fileName,
    required Uint8List bytes,
    _Refresh? refresh,
    String? sourceToken,
    String? decodedText,
    TxtEncoding? txtEncoding,
    int? sourceByteLength,
    TxtTocRule? tocRule,
    String? customTocPattern,
    List<TxtTocRule>? enabledTocRules,
  }) async {
    final previous = refresh?.previous;
    if (previous != null &&
        !fileName.toLowerCase().endsWith('.${previous.format}')) {
      throw FormatException('请选择 ${previous.format.toUpperCase()} 格式的原文件');
    }
    if (bytes.isEmpty && decodedText == null) {
      throw const FormatException('文件内容为空');
    }
    final byteLength = sourceByteLength ?? bytes.lengthInBytes;
    if (byteLength < 0) throw const FormatException('文件长度无效');
    if (byteLength > _maxBookFileBytes) {
      throw const FormatException('请选择小于 32 MB 的 TXT、EPUB、PDF、MOBI 或 AZW3 文件');
    }
    final isTxt = fileName.toLowerCase().endsWith('.txt');
    final sourceText = isTxt
        ? bytes.isNotEmpty
              ? decodeTxtBytes(bytes, encoding: txtEncoding)
              : decodedText
        : decodedText;
    if (isTxt && sourceText == null) {
      throw const FormatException('无法读取 TXT 正文');
    }
    final rulesForSplit = enabledTocRules ?? TxtTocRule.builtInRules;
    final parsedData = await Isolate.run<Map<String, Object?>>(() {
      final parsed = parseImportedBookBytes(
        fileName: fileName,
        bytes: bytes,
        decodedText: sourceText,
        tocRule: tocRule,
        customTocPattern: customTocPattern,
        enabledTocRules: rulesForSplit,
      );
      return {
        'title': parsed.title,
        'author': parsed.author,
        'format': parsed.format,
        'coverBytes': parsed.cover?.bytes,
        'coverExtension': parsed.cover?.extension,
        'epub': parsed.epub?.toTransfer(),
        'normalizedTxtSource': parsed.normalizedTxtSource,
        'tocRuleId': parsed.tocRuleId,
        'tocRuleName': parsed.tocRuleName,
        'tocRulePattern': parsed.tocRulePattern,
        'chapters': [
          for (final chapter in parsed.chapters)
            {
              'title': chapter.title,
              'text': chapter.text,
              'volumeName': chapter.volumeName,
            },
        ],
      };
    });
    final coverBytes = parsedData['coverBytes'];
    final parsed = ParsedImportedBook(
      title: parsedData['title']! as String,
      author: parsedData['author']! as String,
      format: parsedData['format']! as String,
      epub: parsedData['epub'] is Map
          ? ParsedReaderEpubPublication.fromTransfer(parsedData['epub'] as Map)
          : null,
      normalizedTxtSource: parsedData['normalizedTxtSource'] as String?,
      tocRuleId: parsedData['tocRuleId'] as String?,
      tocRuleName: parsedData['tocRuleName'] as String?,
      tocRulePattern: parsedData['tocRulePattern'] as String?,
      cover: coverBytes is Uint8List
          ? ParsedBookCover(
              bytes: coverBytes,
              extension: parsedData['coverExtension']! as String,
            )
          : null,
      chapters: [
        for (final chapter in parsedData['chapters']! as List)
          ParsedBookChapter(
            title: (chapter as Map)['title']! as String,
            text: chapter['text']! as String,
            volumeName: chapter['volumeName'] as String? ?? '',
          ),
      ],
    );
    final root = await _root();
    final id = previous?.id ?? _newId();
    final staging = root.createTempSync('.$id.tmp.');
    _activeStaging.add(staging.path);
    final target = Directory('${root.path}${Platform.pathSeparator}$id');
    try {
      final chapters = <Chapter>[];
      final files = <String>[];
      final digest = sha256.convert(bytes).toString();
      final chapterIds = await _chapterIds(
        id,
        parsed.chapters,
        previous,
        sameSource:
            previous != null &&
            previous.sourceSha256 != null &&
            previous.txtEncoding == txtEncoding &&
            previous.sourceSha256 == digest,
      );
      for (var index = 0; index < parsed.chapters.length; index++) {
        final source = parsed.chapters[index];
        final name = 'chapter_${index.toString().padLeft(5, '0')}.txt';
        final file = File('${staging.path}${Platform.pathSeparator}$name');
        await file.writeAsString(source.text, encoding: utf8, flush: true);
        files.add(name);
        chapters.add(
          Chapter(
            itemId: chapterIds[index],
            title: source.title,
            volumeName: source.volumeName,
          ),
        );
      }
      String? coverFile;
      final cover = parsed.cover;
      if (previous != null) {
        coverFile = await _copyCover(previous, staging);
      } else if (cover != null) {
        final name = 'cover.${cover.extension}';
        await File(
          '${staging.path}${Platform.pathSeparator}$name',
        ).writeAsBytes(cover.bytes, flush: true);
        coverFile = name;
      }
      String? sourceFile;
      var sourceSha256 = digest;
      String? originalSourceFile;
      if (parsed.format == 'txt' && parsed.normalizedTxtSource != null) {
        sourceFile = 'source.txt';
        final txtBytes = utf8.encode(parsed.normalizedTxtSource!);
        if (bytes.isEmpty) sourceSha256 = sha256.convert(txtBytes).toString();
        await File(
          '${staging.path}${Platform.pathSeparator}$sourceFile',
        ).writeAsBytes(txtBytes, flush: true);
        if (bytes.isNotEmpty) {
          originalSourceFile = 'original.txt';
          await File(
            '${staging.path}${Platform.pathSeparator}$originalSourceFile',
          ).writeAsBytes(bytes, flush: true);
        }
      } else if (parsed.format == 'pdf') {
        sourceFile = 'source.pdf';
        final file = await File(
          '${staging.path}${Platform.pathSeparator}$sourceFile',
        ).writeAsBytes(bytes, flush: true);
        if (previous != null) await _validatePdfUpdate(file);
      } else if (parsed.format == 'mobi') {
        sourceFile = 'source.mobi';
        await File(
          '${staging.path}${Platform.pathSeparator}$sourceFile',
        ).writeAsBytes(bytes, flush: true);
      } else if (parsed.format == 'azw3') {
        sourceFile = 'source.azw3';
        await File(
          '${staging.path}${Platform.pathSeparator}$sourceFile',
        ).writeAsBytes(bytes, flush: true);
      } else if (parsed.format == 'epub') {
        final source = File(
          '${staging.path}${Platform.pathSeparator}source.epub',
        );
        await source.writeAsBytes(bytes, flush: true);
        await ReaderEpubDocumentStore.instance.prepareSource(
          bookId: id,
          source: source,
          title: previous?.title ?? parsed.title,
          chapters: [
            for (var i = 0; i < chapters.length; i++)
              (
                chapterId: chapters[i].itemId,
                title: chapters[i].title,
                text: parsed.chapters[i].text,
              ),
          ],
          publication: parsed.epub!,
        );
      }
      final book = ImportedBook._(
        id: id,
        title: previous?.title ?? parsed.title,
        author: previous?.author ?? parsed.author,
        format: parsed.format,
        addedAt: previous?.addedAt ?? DateTime.now(),
        directory: target.path,
        coverFile: coverFile,
        sourceFile: sourceFile,
        originalSourceFile: originalSourceFile,
        tocRuleId: parsed.tocRuleId,
        tocRuleName: parsed.tocRuleName,
        tocRulePattern: parsed.tocRulePattern,
        sourceSha256: sourceSha256,
        sourceByteLength: byteLength,
        sourceFileName: fileName,
        epubChapterCount: parsed.epub?.directoryCount,
        sourceToken: sourceToken ?? previous?._sourceToken,
        txtEncoding: txtEncoding,
        chapters: chapters,
        chapterFiles: files,
      );
      await File(
        '${staging.path}${Platform.pathSeparator}book.json',
      ).writeAsString(
        jsonEncode(book._toManifest()),
        encoding: utf8,
        flush: true,
      );
      await _installBook(staging, book, previous, refresh: refresh);
      return book;
    } catch (_) {
      if (await staging.exists()) await staging.delete(recursive: true);
      rethrow;
    } finally {
      _activeStaging.remove(staging.path);
    }
  }

  /// Reads the full normalized UTF-8 source text of an imported TXT book.
  /// Historical TXT books predating `source.txt` are reconstructed cleanly from
  /// their stored `chapter_*.txt` files in manifest order.
  Future<String> readTxtSource(String id) async {
    final record = await book(id);
    if (record == null || record.format != 'txt') {
      throw const FormatException('仅支持对本地 TXT 书籍重切目录');
    }
    final sourcePath = '${record.directory}${Platform.pathSeparator}source.txt';
    final sourceFile = File(sourcePath);
    if (await sourceFile.exists()) {
      final text = await sourceFile.readAsString(encoding: utf8);
      if (text.trim().isNotEmpty) return text;
    }
    final parts = <String>[];
    for (final name in record._chapterFiles) {
      final file = File('${record.directory}${Platform.pathSeparator}$name');
      if (await file.exists()) {
        final content = (await file.readAsString(encoding: utf8)).trim();
        if (content.isNotEmpty) parts.add(content);
      }
    }
    final reconstructed = parts.join('\n\n').trim();
    if (reconstructed.isEmpty) throw const FormatException('本地 TXT 正文不可用');
    return reconstructed;
  }

  /// Returns the exact imported TXT bytes when this manifest retains them.
  /// Older imports keep their historical normalized source and return null.
  Future<Uint8List?> readTxtOriginalBytes(String id) async {
    final record = await book(id);
    if (record == null || record.format != 'txt') return null;
    final fileName = record.originalSourceFile;
    if (fileName == null) return null;
    final file = File('${record.directory}${Platform.pathSeparator}$fileName');
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  /// Preserves original bytes for new imports, with an explicit UTF-8
  /// reconstruction path for pre-existing manifests that never retained them.
  Future<ImportedTxtOriginal> readTxtOriginalForExport(String id) async {
    final exact = await readTxtOriginalBytes(id);
    if (exact != null) {
      return ImportedTxtOriginal(bytes: exact, isExactBytes: true);
    }
    return ImportedTxtOriginal(
      bytes: Uint8List.fromList(utf8.encode(await readTxtSource(id))),
      isExactBytes: false,
    );
  }

  /// Atomically rewrites a TXT book's chapter files and `book.json` using the
  /// newly split chapters while keeping `bookId`, `addedAt`, and cover intact.
  Future<ImportedBook> replaceTxtChapters({
    required String bookId,
    required String normalizedSource,
    required TxtSplitOutcome split,
    ImportedBook? previous,
    Map<int, int> retainedChapters = const {},
    Future<void> Function(ImportedBook, InstallTxtChapters install)? migrate,
  }) async {
    final existing = previous ?? await book(bookId);
    if (existing == null || existing.id != bookId || existing.format != 'txt') {
      throw const FormatException('找不到目标本地 TXT 书籍');
    }
    if (split.chapters.isEmpty) {
      throw const FormatException('新规则未切分出有效章节');
    }
    if (migrate != null) await ReaderStyleStore.instance.load();
    final oldEdits = _chapterEdits(bookId);
    final root = await _root();
    final bookDir = Directory('${root.path}${Platform.pathSeparator}$bookId');
    final staging = root.createTempSync('.$bookId.tmp.');
    _activeStaging.add(staging.path);
    try {
      final chapters = <Chapter>[];
      final files = <String>[];
      // Deleted chapters can still own notes. A new cut needs a fresh ID,
      // even when its ordinal happens to be one of those old chapter IDs.
      final revision = DateTime.now().microsecondsSinceEpoch;
      for (var i = 0; i < split.chapters.length; i++) {
        final ch = split.chapters[i];
        final oldIndex = retainedChapters[i];
        final name = 'chapter_${i.toString().padLeft(5, '0')}.txt';
        await File(
          '${staging.path}${Platform.pathSeparator}$name',
        ).writeAsString(ch.text, encoding: utf8, flush: true);
        files.add(name);
        chapters.add(
          Chapter(
            itemId: oldIndex == null
                ? '$bookId:chapter:$revision:$i'
                : existing.chapters[oldIndex].itemId,
            title: ch.title,
            volumeName: ch.volumeName,
          ),
        );
      }
      final sourceBytes = utf8.encode(normalizedSource);
      await File(
        '${staging.path}${Platform.pathSeparator}source.txt',
      ).writeAsBytes(sourceBytes, flush: true);
      final coverFile = await _copyCover(existing, staging);
      String? originalSourceFile = existing.originalSourceFile;
      if (originalSourceFile != null) {
        final oldOriginal = File(
          '${bookDir.path}${Platform.pathSeparator}$originalSourceFile',
        );
        if (await oldOriginal.exists()) {
          await oldOriginal.copy(
            '${staging.path}${Platform.pathSeparator}$originalSourceFile',
          );
        } else {
          originalSourceFile = null;
        }
      }
      final updated = ImportedBook._(
        id: existing.id,
        title: existing.title,
        author: existing.author,
        format: existing.format,
        addedAt: existing.addedAt,
        directory: bookDir.path,
        coverFile: coverFile,
        sourceFile: 'source.txt',
        originalSourceFile: originalSourceFile,
        tocRuleId: split.ruleId,
        tocRuleName: split.ruleName,
        tocRulePattern: split.rulePattern,
        sourceSha256:
            existing.sourceSha256 ?? sha256.convert(sourceBytes).toString(),
        sourceByteLength: existing.sourceByteLength ?? sourceBytes.length,
        sourceFileName: existing.sourceFileName,
        sourceToken: existing._sourceToken,
        txtEncoding: existing.txtEncoding,
        chapters: chapters,
        chapterFiles: files,
      );
      await File(
        '${staging.path}${Platform.pathSeparator}book.json',
      ).writeAsString(
        jsonEncode(updated._toManifest()),
        encoding: utf8,
        flush: true,
      );
      if (migrate == null) {
        await _installBook(staging, updated, existing);
      } else {
        await migrate(updated, (
          bookmarks,
          underlines, {
          required history,
          required previousPosition,
          required position,
        }) async {
          if (!mapEquals(oldEdits, _chapterEdits(bookId))) {
            throw StateError('本机正文已变更，请重试');
          }
          const cleared = <String, dynamic>{};
          await _BookMigration.writeJournal(
            staging,
            bookmarks.moves,
            underlines.moves,
            extra: {
              if (oldEdits.isNotEmpty) ...{
                'oldEdits': oldEdits,
                'newEdits': cleared,
              },
              if (previousPosition != null &&
                  history.store == LibraryStore.instance) ...{
                'oldHistory': previousPosition,
                'newHistory': position,
              },
            },
          );
          Future<void> save() => history.save(
            position,
            createHistory: previousPosition != null,
            requireWrite: true,
          );
          Future<void> commit() =>
              _BookMigration.commitEdits(bookId, oldEdits, cleared, save);
          await _installBook(
            staging,
            updated,
            existing,
            onInstalled: (backup) =>
                bookmarks.apply(backup, () => underlines.apply(backup, commit)),
          );
        });
      }
      return updated;
    } catch (_) {
      if (await staging.exists()) await staging.delete(recursive: true);
      rethrow;
    } finally {
      _activeStaging.remove(staging.path);
    }
  }

  // Keep the small, source-bound shelf count separate from the full TOC.
  // Editing metadata must not certify a pre-upgrade count as current.
  File _epubCountFile(String directory) => File(
    '$directory/epub-document-v2/count-v${EpubChapterIndex.version}.json',
  );

  Future<ImportedBook?> book(String id) async {
    if (!RegExp(_bookIdPattern).hasMatch(id)) return null;
    final root = await _root();
    final pending = _pendingMigrations[id];
    if (pending != null) {
      if (!await pending.finish()) return null;
      _pendingMigrations.remove(id);
    }
    final manifest = File(
      '${root.path}${Platform.pathSeparator}$id${Platform.pathSeparator}book.json',
    );
    if (!await manifest.exists()) return null;
    try {
      final raw = jsonDecode(await manifest.readAsString(encoding: utf8));
      if (raw is! Map) return null;
      // Existing imports retain book.json and the original file coordinates.
      // Use only a derived index for this exact source after its first reopen.
      if (raw['format'] == 'epub') {
        final cache = _epubCountFile(manifest.parent.path);
        try {
          if (await cache.exists()) {
            final index = jsonDecode(await cache.readAsString()) as Map;
            final source = File('${manifest.parent.path}/source.epub');
            final hash =
                raw['sourceSha256'] ??
                (await sha256.bind(source.openRead()).first).toString();
            if (index['sourceHash'] == hash && index['directoryCount'] is int) {
              raw['epubChapterCount'] = index['directoryCount'];
            }
          }
        } catch (_) {
          // A damaged derived count is rebuilt when opening the book.
        }
      }
      return _importedBookFromManifest(
        raw,
        expectedId: id,
        directory: '${root.path}${Platform.pathSeparator}$id',
      );
    } catch (_) {
      return null;
    }
  }

  Future<List<ImportedBook>> books() async {
    final root = await _root();
    final books = <ImportedBook>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final id = entity.path.replaceAll('\\', '/').split('/').last;
      if (!RegExp(_bookIdPattern).hasMatch(id)) continue;
      final book = await this.book(id);
      if (book != null) books.add(book);
    }
    books.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return books;
  }

  /// Returns the untouched original PDF source file for an imported PDF book.
  Future<File?> pdfSourceFile(String id) async {
    final record = await book(id);
    if (record == null || record.format != 'pdf') return null;
    final source = File(
      '${record.directory}${Platform.pathSeparator}${record.sourceFile ?? 'source.pdf'}',
    );
    return await source.exists() ? source : null;
  }

  /// The original EPUB is retained by current imports. Historical books that
  /// predate source retention remain readable through the text engine.
  Future<ReaderEpubDocument?> epubDocument(
    String id, {
    String? chapterId,
  }) async {
    final record = await book(id);
    if (record == null || record.format != 'epub') return null;
    return openEpubDocument(record, chapterId: chapterId);
  }

  /// Keep the derived shelf count current even when opening a selected chapter.
  Future<ReaderEpubDocument?> openEpubDocument(
    ImportedBook record, {
    String? chapterId,
  }) async {
    final doc = await ReaderEpubDocumentStore.instance.prepareBook(
      record,
      chapterId: chapterId,
    );
    if (doc == null) return null;
    final count = doc.directoryCount;
    if (count != (record.epubChapterCount ?? record.chapters.length)) {
      try {
        await _epubCountFile(record.directory).writeAsString(
          jsonEncode({'sourceHash': doc.sourceHash, 'directoryCount': count}),
          flush: true,
        );
      } on FileSystemException {
        // A read-only book can still be read with the corrected TOC.
      }
    }
    return doc;
  }

  /// Resolves an already-extracted resource without preparing or changing it.
  Future<File> epubResourceFile(String bookId, String url) async {
    final uri = Uri.tryParse(url);
    if (!isLocalBookId(bookId) ||
        uri == null ||
        uri.scheme != 'epub-resource' ||
        uri.hasAuthority ||
        uri.hasQuery ||
        uri.hasFragment ||
        !uri.path.startsWith('/') ||
        !isReaderEpubResourcePath(uri.path.substring(1))) {
      throw const FormatException('EPUB插图资源地址无效');
    }
    // Do not use _root()/prepare here: a render fallback may only read files.
    final support = await _rootDirectoryProvider();
    final directory = [
      support.path,
      'imported_books',
      bookId,
    ].join(Platform.pathSeparator);
    final manifest = jsonDecode(
      await File(
        '$directory${Platform.pathSeparator}book.json',
      ).readAsString(encoding: utf8),
    );
    if (manifest is! Map ||
        manifest['id'] != bookId ||
        manifest['format'] != 'epub') {
      throw const FormatException('找不到本地EPUB书籍');
    }
    final file = File(
      [
        directory,
        'epub-document-v2',
        'resources',
        ...uri.path.substring(1).split('/'),
      ].join(Platform.pathSeparator),
    );
    if (!await file.exists()) {
      throw const FileSystemException('本地EPUB插图资源不存在');
    }
    return file;
  }

  /// Updates title, author, and/or local cover image of an imported book.
  ///
  /// Writes `book.json` atomically via `.tmp` rename and invalidates the
  /// chapter manifest cache so subsequent opens immediately see the new info.
  Future<ImportedBook?> updateMetadata(
    String id, {
    String? title,
    String? author,
    Uint8List? coverBytes,
    String? coverExtension,
    bool clearCover = false,
  }) async {
    final existing = await book(id);
    if (existing == null) return null;
    final nextTitle = title != null && title.trim().isNotEmpty
        ? title.trim()
        : existing.title;
    final nextAuthor = author != null ? author.trim() : existing.author;
    var nextCoverFile = existing.coverFile;
    if (clearCover) {
      if (existing.coverFile != null) {
        final oldFile = File(
          '${existing.directory}${Platform.pathSeparator}${existing.coverFile}',
        );
        if (await oldFile.exists()) {
          try {
            await oldFile.delete();
          } catch (_) {}
        }
      }
      nextCoverFile = null;
    } else if (coverBytes != null && coverBytes.isNotEmpty) {
      final ext = (coverExtension == 'png' || coverExtension == 'svg')
          ? coverExtension!
          : 'jpg';
      final fileName = 'cover.$ext';
      final target = File(
        '${existing.directory}${Platform.pathSeparator}$fileName',
      );
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsBytes(coverBytes, flush: true);
      await tmp.rename(target.path);
      if (existing.coverFile != null && existing.coverFile != fileName) {
        final oldFile = File(
          '${existing.directory}${Platform.pathSeparator}${existing.coverFile}',
        );
        if (await oldFile.exists()) {
          try {
            await oldFile.delete();
          } catch (_) {}
        }
      }
      nextCoverFile = fileName;
    }
    final updated = ImportedBook._(
      id: existing.id,
      title: nextTitle,
      author: nextAuthor,
      format: existing.format,
      addedAt: existing.addedAt,
      directory: existing.directory,
      coverFile: nextCoverFile,
      sourceFile: existing.sourceFile,
      originalSourceFile: existing.originalSourceFile,
      tocRuleId: existing.tocRuleId,
      tocRuleName: existing.tocRuleName,
      tocRulePattern: existing.tocRulePattern,
      sourceSha256: existing.sourceSha256,
      sourceByteLength: existing.sourceByteLength,
      sourceFileName: existing.sourceFileName,
      sourceToken: existing._sourceToken,
      txtEncoding: existing.txtEncoding,
      epubChapterCount: existing.epubChapterCount,
      chapters: existing.chapters,
      chapterFiles: existing._chapterFiles,
    );
    final manifest = File(
      '${existing.directory}${Platform.pathSeparator}book.json',
    );
    final tmpManifest = File('${manifest.path}.tmp');
    await tmpManifest.writeAsString(
      jsonEncode(updated._toManifest()),
      encoding: utf8,
      flush: true,
    );
    await tmpManifest.rename(manifest.path);
    _chapterManifests.remove(id);
    return updated;
  }

  /// Deletes one imported book and its private directory.
  ///
  /// Used to roll back an import that never reached the shelf (for example a
  /// failed LAN transfer); removing a book from the shelf deliberately keeps
  /// the files so reading history can still open it. A wrong-shaped id is
  /// refused rather than resolved, so this can never walk out of the book root.
  Future<bool> deleteBook(String id) async {
    if (!isLocalBookId(id)) return false;
    _chapterManifests.remove(id);
    final root = await _root();
    final directory = Directory('${root.path}${Platform.pathSeparator}$id');
    if (!await directory.exists()) return false;
    final token = (await book(id))?._sourceToken;
    if (_pendingMigrations.containsKey(id)) return false;
    await directory.delete(recursive: true);
    if (token != null) await _releaseSource(token);
    return true;
  }

  Future<String> chapterText(String bookId, String chapterId) async {
    final record = await _chapterManifests.resolve(bookId, () => book(bookId));
    final index = record.chapterIndex(chapterId);
    if (index < 0) throw const FileSystemException('找不到本地章节');
    final root = await _root();
    final file = File(
      [
        root.path,
        bookId,
        record._chapterFiles[index],
      ].join(Platform.pathSeparator),
    );
    // Source upgrades must never move a historical import's saved coordinates.
    return file.readAsString(encoding: utf8);
  }

  String _newId() {
    final timestamp = DateTime.now().microsecondsSinceEpoch;
    final salt = _random.nextInt(1 << 32).toRadixString(16);
    return 'local_${timestamp}_$salt';
  }
}

/// Parses a local document synchronously. Production calls this through
/// [Isolate.run]; keeping the pure parser public makes its format handling
/// directly testable without a platform picker.
ParsedImportedBook parseImportedBookBytes({
  required String fileName,
  required Uint8List bytes,
  String? decodedText,
  TxtEncoding? txtEncoding,
  TxtTocRule? tocRule,
  String? customTocPattern,
  List<TxtTocRule> enabledTocRules = TxtTocRule.builtInRules,
}) {
  final extension = fileName.toLowerCase().split('.').last;
  final title = _fileTitle(fileName);
  if (extension == 'txt') {
    final text = decodedText ?? decodeTxtBytes(bytes, encoding: txtEncoding);
    return _parseTxt(
      title,
      text,
      tocRule: tocRule,
      customTocPattern: customTocPattern,
      enabledTocRules: enabledTocRules,
    );
  }
  if (extension == 'epub') return _parseEpub(title, bytes);
  if (extension == 'pdf') return _parsePdf(title, bytes);
  if (extension == 'mobi') return _parseMobi(title, bytes);
  if (extension == 'azw3') return _parseAzw3(title, bytes);
  throw const FormatException('仅支持 TXT、EPUB、PDF、MOBI 和 AZW3 文件');
}

ParsedImportedBook _parsePdf(String fileTitle, Uint8List bytes) {
  final metadata = inspectPdfBytes(bytes);
  if (metadata.pageCount > _maxImportedChapters) {
    throw const FormatException('PDF 页数超出导入上限');
  }
  final rawTitle = metadata.title?.trim().isNotEmpty == true
      ? metadata.title!.trim()
      : fileTitle;
  final (cleanedTitle, cleanedAuthor) = splitTitleAndAuthor(rawTitle, '');
  final chapters = [
    for (var page = 0; page < metadata.pageCount; page++)
      ParsedBookChapter(title: '第 ${page + 1} 页', text: ''),
  ];
  return ParsedImportedBook(
    title: cleanedTitle.isEmpty ? fileTitle : cleanedTitle,
    author: cleanedAuthor,
    format: 'pdf',
    chapters: chapters,
  );
}

ParsedImportedBook _parseMobi(String fileTitle, Uint8List bytes) {
  final parsed = parseLocalMobiBytes(fallbackTitle: fileTitle, bytes: bytes);
  return ParsedImportedBook(
    title: parsed.title,
    author: parsed.author,
    format: 'mobi',
    cover: parsed.coverBytes != null && parsed.coverExtension != null
        ? ParsedBookCover(
            bytes: parsed.coverBytes!,
            extension: parsed.coverExtension!,
          )
        : null,
    chapters: [
      for (final ch in parsed.chapters)
        ParsedBookChapter(
          title: ch.title,
          text: ch.text,
          volumeName: ch.volumeName,
        ),
    ],
  );
}

ParsedImportedBook _parseAzw3(String fileTitle, Uint8List bytes) {
  final parsed = parseLocalAzw3Bytes(fallbackTitle: fileTitle, bytes: bytes);
  return ParsedImportedBook(
    title: parsed.title,
    author: parsed.author,
    format: 'azw3',
    cover: parsed.coverBytes != null && parsed.coverExtension != null
        ? ParsedBookCover(
            bytes: parsed.coverBytes!,
            extension: parsed.coverExtension!,
          )
        : null,
    chapters: [
      for (final ch in parsed.chapters)
        ParsedBookChapter(
          title: ch.title,
          text: ch.text,
          volumeName: ch.volumeName,
        ),
    ],
  );
}

ParsedImportedBook _parseTxt(
  String fileTitle,
  String source, {
  TxtTocRule? tocRule,
  String? customTocPattern,
  List<TxtTocRule> enabledTocRules = TxtTocRule.builtInRules,
}) {
  final normalized = normalizeTxtSource(source);
  final split = splitTxtChaptersSync(
    normalized,
    explicitRule: tocRule,
    customPattern: customTocPattern,
    enabledRules: enabledTocRules,
    maxChapters: _maxImportedChapters,
  );
  final chapters = [
    for (final ch in split.chapters)
      ParsedBookChapter(
        title: ch.title,
        text: ch.text,
        volumeName: ch.volumeName,
      ),
  ];
  final (cleanedTitle, cleanedAuthor) = splitTitleAndAuthor(fileTitle, '');
  return ParsedImportedBook(
    title: cleanedTitle,
    author: cleanedAuthor,
    format: 'txt',
    chapters: chapters,
    normalizedTxtSource: normalized,
    tocRuleId: split.ruleId,
    tocRuleName: split.ruleName,
    tocRulePattern: split.rulePattern,
  );
}

/// 从原始书名与作者中智能拆分出干净的书名和作者名。
(String, String) splitTitleAndAuthor(String rawTitle, [String rawAuthor = '']) {
  var title = rawTitle.trim();
  var author = rawAuthor.trim();

  if (author.isEmpty || author == '未知作者') {
    final authorMatch = RegExp(
      r'[（(\[【]?\s*作者\s*[:：\s]+\s*([^）)\]】\s]+)[）)\]】]?',
    ).firstMatch(title);
    if (authorMatch != null) {
      author = authorMatch.group(1)?.trim() ?? '';
      title = title.replaceRange(authorMatch.start, authorMatch.end, '').trim();
    } else {
      final byMatch = RegExp(
        r'[（(\[【]?\s*by\s*[:：\s]+\s*([^）)\]】\s]+)[）)\]】]?',
        caseSensitive: false,
      ).firstMatch(title);
      if (byMatch != null) {
        author = byMatch.group(1)?.trim() ?? '';
        title = title.replaceRange(byMatch.start, byMatch.end, '').trim();
      }
    }
  }

  title = title
      .replaceAll(
        RegExp(
          r'[（(\[【]\s*(?:精校版?|校对版?|全本|全集|完结|完本|精修版?|无错版?|未删节|未删减|手打|更新|排版|精编)[^）)\]】]*[）)\]】]',
        ),
        '',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  title = title.replaceAll(RegExp(r'^[_\-—\s,，:：]+|[_\-—\s,，:：]+$'), '').trim();
  author = author
      .replaceAll(RegExp(r'^(?:作者|by)[:：\s]*', caseSensitive: false), '')
      .trim();

  if (title.isEmpty) title = rawTitle.trim();
  return (title, author);
}

Archive _decodeEpubArchive(Uint8List bytes) {
  _checkEpubZipLimits(bytes);
  final seen = <String>{};
  return ZipDecoder().decodeBytes(
    bytes,
    verify: true,
    // The decoder otherwise replaces duplicate names in the returned archive.
    callback: (entry) {
      if (!entry.isFile) return;
      if (!isReaderEpubResourcePath(entry.name) || !seen.add(entry.name)) {
        throw const FormatException('EPUB资源路径无效或重复');
      }
      if (entry.size > _maxBookFileBytes) {
        throw const FormatException('EPUB单个资源超过32MB');
      }
    },
  );
}

ParsedImportedBook _parseEpub(String fileTitle, Uint8List bytes) {
  final archive = _decodeEpubArchive(bytes);
  final resources = <String, Uint8List>{};
  for (final entry in archive) {
    if (!entry.isFile) continue;
    resources[entry.name] = entry.content;
  }
  final containerBytes = resources['META-INF/container.xml'];
  if (containerBytes == null) {
    throw const FormatException('EPUB 缺少 META-INF/container.xml');
  }
  final container = XmlDocument.parse(_decodeXmlBytes(containerBytes));
  final rootfile = _firstElement(container, 'rootfile');
  final opfPath = rootfile?.getAttribute('full-path');
  if (opfPath == null || opfPath.trim().isEmpty) {
    throw const FormatException('EPUB 目录文件无效');
  }
  final normalizedOpfPath = _resolveArchiveHref('', opfPath);
  final opfBytes = resources[normalizedOpfPath];
  if (opfBytes == null) throw const FormatException('EPUB 目录文件不存在');
  final opf = XmlDocument.parse(_decodeXmlBytes(opfBytes));
  final elements = opf.rootElement.descendants.whereType<XmlElement>().toList();
  final title = elements
      .where((e) => e.localName == 'title')
      .map((e) => e.innerText.trim())
      .firstWhere((value) => value.isNotEmpty, orElse: () => fileTitle);
  final author = elements
      .where((e) => e.localName == 'creator')
      .map((e) => e.innerText.trim())
      .firstWhere((value) => value.isNotEmpty, orElse: () => '');
  final manifest =
      <String, ({String href, String mediaType, Set<String> properties})>{};
  for (final element in elements.where((e) => e.localName == 'item')) {
    final id = element.getAttribute('id');
    final href = element.getAttribute('href');
    if (id == null || href == null || id.isEmpty || href.isEmpty) continue;
    manifest[id] = (
      href: href,
      mediaType: element.getAttribute('media-type') ?? '',
      properties: _propertyTokens(element.getAttribute('properties')),
    );
  }
  final baseDirectory = normalizedOpfPath.contains('/')
      ? normalizedOpfPath.substring(0, normalizedOpfPath.lastIndexOf('/'))
      : '';
  final cover = _extractEpubCover(elements, manifest, baseDirectory, archive);
  final chapters = <ParsedBookChapter>[];
  final sections = <ParsedReaderEpubSection>[];
  final sectionText = <EpubSectionText>[];
  final normalizedTitle = title.replaceAll(_epubSpacing, '');
  final bookTitles = {
    normalizedTitle,
    normalizedTitle.replaceFirst(RegExp(r'[(（][^()（）]+[)）]$'), ''),
  };
  final artwork = _EpubArtwork(resources);
  final guide = <String, String>{
    for (final ref in elements.where((e) => e.localName == 'reference'))
      if (ref.getAttribute('href') != null)
        _resolveArchiveHref(
          baseDirectory,
          ref.getAttribute('href')!.split('#').first,
        ): ref.getAttribute('type') ?? '',
  };
  final spine = elements.where((e) => e.localName == 'itemref').toList();
  for (var spineIndex = 0; spineIndex < spine.length; spineIndex++) {
    final idref = spine[spineIndex].getAttribute('idref');
    final item = idref == null ? null : manifest[idref];
    if (item == null) throw const FormatException('EPUB脊柱引用的资源不存在');
    if (!(item.mediaType.contains('xhtml') ||
        item.mediaType.contains('html') ||
        item.mediaType == 'image/svg+xml')) {
      throw FormatException('EPUB脊柱章节格式暂不支持：${item.mediaType}');
    }
    final path = _resolveArchiveHref(baseDirectory, item.href);
    final contentBytes = resources[path];
    if (path.isEmpty || contentBytes == null) {
      throw const FormatException('EPUB脊柱章节文件不存在或路径无效');
    }
    final source = _decodeXmlBytes(contentBytes);
    final document = html_parser.parse(source, generateSpans: true);
    final body = document.body;
    if (body == null) throw const FormatException('EPUB章节缺少正文文档');
    final headingNode = body.querySelector('h1, h2, h3, h4, h5, h6');
    final heading = headingNode?.text.trim() ?? '';
    // Filter canonical navigation text without changing the retained DOM bytes.
    for (final hidden in body.querySelectorAll('nav')) {
      hidden.remove();
    }
    final legacy = parseChapterContent(source, parsedBody: body);
    final anchors = <String, (int, int)>{};
    if (body.id.isNotEmpty) anchors[body.id] = (0, 0);
    final content = parseChapterContent(
      source,
      parsedBody: body,
      imageUrlResolver: (raw) => readerEpubImageUrl(path, raw),
      onAnchor: (id, block, character) =>
          anchors.putIfAbsent(id, () => (block, character)),
    );
    final chapterTitle = heading.isEmpty ? '第${chapters.length + 1}章' : heading;
    final cache = content.toCacheText();
    final fileName = path.split('/').last.toLowerCase();
    final kind = _epubSectionKind(
      document,
      headingNode ??
          (content.blocks.length == 1 ? body.querySelector('p') : null),
      bookTitles,
      path,
      guide[path],
      artwork,
    );
    sectionText.add(
      EpubSectionText(
        content,
        chapterTitle,
        anchors,
        placeholder: kind == _EpubSectionKind.empty,
        onlyHeading: kind == _EpubSectionKind.heading,
        exclude:
            spine[spineIndex].getAttribute('linear') == 'no' ||
            guide[path] == 'toc' ||
            item.properties.contains('nav') ||
            (const {
                  'toc.xhtml',
                  'toc.html',
                  'toc.htm',
                  'nav.xhtml',
                }.contains(fileName) &&
                body.querySelectorAll('a[href]').length > 1 &&
                heading.isEmpty),
        cover: guide[path] == 'cover' || fileName == 'cover.xhtml',
      ),
    );
    // Every supported spine occurrence owns a chapter, even an image-only or
    // zero-text DOM page. Historical omitted pages cannot be guessed back in.
    chapters.add(ParsedBookChapter(title: chapterTitle, text: cache));
    sections.add(
      ParsedReaderEpubSection(
        idref: idref!,
        spineIndex: spineIndex,
        path: path,
        title: chapterTitle,
        mediaType: item.mediaType,
        sourceHash: readerEpubSourceHash(contentBytes),
        canonicalHash: readerEpubCanonicalHash(cache),
        legacyCanonicalHash:
            legacy.isEmpty ||
                heading.isNotEmpty &&
                    legacy.withoutLeadingTitle(heading).isEmpty
            ? null
            : readerEpubCanonicalHash(legacy.toCacheText()),
      ),
    );
  }
  if (chapters.isEmpty) throw const FormatException('EPUB 中没有可阅读的章节');
  final navigation = _parseEpubNavigation(
    elements: elements,
    manifest: manifest,
    baseDirectory: baseDirectory,
    resources: resources,
    sections: sections,
    sectionText: sectionText,
  );
  final outline = EpubChapterIndex.build(navigation, sectionText, sections);
  return ParsedImportedBook(
    title: title,
    author: author,
    format: 'epub',
    cover: cover,
    chapters: chapters,
    epub: ParsedReaderEpubPublication(
      sourceHash: readerEpubSourceHash(bytes),
      resources: resources,
      sections: sections,
      navigation: navigation,
      outline: outline,
      placeholders: [
        for (final (i, section) in sectionText.indexed)
          if (section.placeholder) i,
      ],
    ),
  );
}

// Do not infer readability from word counts. A full-page illustration, a
// semantic title page or a short copyright notice can legitimately have none.
enum _EpubSectionKind { readable, empty, heading }

final _epubSpacing = RegExp(r'[\s\u200B-\u200F\uFEFF]');
final _epubVisibleText = RegExp(r'[^\s\u200B-\u200F\uFEFF]');
final _epubImageStyle = RegExp(
  r'background(?:-image)?\s*:[^;]*url\(',
  caseSensitive: false,
);
final _epubHiddenStyle = RegExp(
  r'(?:^|;)\s*display\s*:\s*none\s*(?:!important\s*)?(?:;|$)',
  caseSensitive: false,
);

// Inspect the original DOM without rewriting the cached text or its offsets.
// Empty pre/table blocks and hidden metadata are not printable paragraphs.
_EpubSectionKind _epubSectionKind(
  html_dom.Document document,
  html_dom.Element? headingNode,
  Set<String> bookTitles,
  String path,
  String? guideType,
  _EpubArtwork artwork,
) {
  var visibleTitle = false;
  bool hasBody(html_dom.Node node, bool inTitle) {
    if (node is html_dom.Text) {
      if (!_epubVisibleText.hasMatch(node.data)) return false;
      if (inTitle) visibleTitle = true;
      return !inTitle;
    }
    if (node is! html_dom.Element) return false;
    final style = node.attributes['style'] ?? '';
    const hidden = {'head', 'script', 'style', 'template', 'noscript', 'title'};
    const media = {'svg', 'math', 'object', 'video', 'audio', 'canvas'};
    const imageData = ['src', 'srcset', 'data-src', 'data-original', 'alt'];
    if (hidden.contains(node.localName) ||
        node.attributes.containsKey('hidden') ||
        _epubHiddenStyle.hasMatch(style)) {
      return false;
    }
    if (media.contains(node.localName) || _epubImageStyle.hasMatch(style)) {
      return true;
    }
    if (node.localName == 'img' &&
        imageData.any(
          (key) => (node.attributes[key] ?? '').trim().isNotEmpty,
        )) {
      return true;
    }
    if (node.localName == 'source' &&
        (node.attributes['srcset'] ?? '').trim().isNotEmpty) {
      return true;
    }
    final title = inTitle || identical(node, headingNode);
    for (final child in node.nodes) {
      if (hasBody(child, title)) return true;
    }
    return false;
  }

  final body = document.body!;
  if (hasBody(body, false)) return _EpubSectionKind.readable;
  final heading = headingNode?.text.trim() ?? '';
  final isBookTitle = bookTitles.contains(heading.replaceAll(_epubSpacing, ''));
  if (visibleTitle && !isBookTitle && headingNode?.localName == 'p') {
    return _EpubSectionKind.readable;
  }
  if (artwork.matches(document, path)) return _EpubSectionKind.readable;
  if (!visibleTitle) return _EpubSectionKind.empty;
  final fileName = path.split('/').last.toLowerCase();
  // A heading with no body may be a volume separator. Keep explicitly marked
  // front matter even when the only printable line is the title itself.
  const special = {
    'titlepage',
    'title-page',
    'cover',
    'copyright-page',
    'copyright',
    'halftitlepage',
  };
  if (special.contains(guideType) ||
      special.contains(fileName.split('.').first) ||
      const {'封面', '扉页', '题名页', '版权页'}.contains(heading.trim())) {
    return _EpubSectionKind.readable;
  }
  for (final element in [
    body,
    ...body.querySelectorAll('[role], [epub\\:type]'),
  ]) {
    final types = _propertyTokens(element.attributes['epub:type']);
    if (types.any(special.contains) ||
        special.contains(
          element.attributes['role']?.replaceFirst('doc-', ''),
        )) {
      return _EpubSectionKind.readable;
    }
  }
  // A standalone heading can be the entire story. Only a repeated book
  // title, or a confirmed volume with children in the TOC, may be skipped.
  return isBookTitle ? _EpubSectionKind.empty : _EpubSectionKind.heading;
}

// A publisher can draw an entire plate using a class in a shared stylesheet.
// Only inspect styles for otherwise empty sections. Match the selector so an
// unrelated illustration rule cannot turn every separator into a blank page.
class _EpubArtwork {
  _EpubArtwork(this.resources);
  final Map<String, Uint8List> resources;
  final _linked = <String, List<String>>{};

  Iterable<String> _selectors(String css) sync* {
    for (final rule in css.split('}')) {
      final open = rule.lastIndexOf('{');
      if (open < 0 || !_epubImageStyle.hasMatch(rule.substring(open + 1))) {
        continue;
      }
      final selector = rule.substring(0, open).split(';').last.trim();
      if (selector.isNotEmpty) yield selector;
    }
  }

  bool matches(html_dom.Document document, String path) {
    bool applies(String selector) {
      try {
        return document.querySelector(selector) != null;
      } catch (_) {
        // Keep possible artwork if the publisher uses unsupported selectors.
        return true;
      }
    }

    for (final style in document.querySelectorAll('style')) {
      if (_selectors(style.text).any(applies)) return true;
    }
    for (final link in document.querySelectorAll('link[href]')) {
      if (!_propertyTokens(link.attributes['rel']).contains('stylesheet')) {
        continue;
      }
      final sheet = _resolveEpubNavigationTarget(
        path,
        link.attributes['href'],
      ).path;
      if (sheet == null) continue;
      final rules = _linked.putIfAbsent(sheet, () {
        final bytes = resources[sheet];
        return bytes == null
            ? const []
            : _selectors(_decodeXmlBytes(bytes)).toList();
      });
      if (rules.any(applies)) return true;
    }
    return false;
  }
}

List<ReaderEpubNavigationNode> _parseEpubNavigation({
  required List<XmlElement> elements,
  required Map<
    String,
    ({String href, String mediaType, Set<String> properties})
  >
  manifest,
  required String baseDirectory,
  required Map<String, Uint8List> resources,
  required List<ParsedReaderEpubSection> sections,
  required List<EpubSectionText> sectionText,
}) {
  final sectionByPath = <String, int>{};
  List<ReaderEpubNavigationNode> unverifiedNav = const [];
  // A working cover link alone must not mask broken body fragments.
  ({int targets, bool broken}) coverage(List<ReaderEpubNavigationNode> tree) {
    final targets = <(int, int)>{};
    var broken = false;
    void visit(ReaderEpubNavigationNode node) {
      final i = node.sectionIndex;
      if (i != null && !sectionText[i].exclude) {
        final offset = node.fragment == null
            ? 0
            : sectionText[i].offsets[node.fragment];
        if (offset == null) {
          broken = true;
        } else if (!sectionText[i].cover) {
          targets.add((i, offset));
        }
      }
      node.children.forEach(visit);
    }

    tree.forEach(visit);
    return (targets: targets.length, broken: broken);
  }

  for (var index = 0; index < sections.length; index++) {
    sectionByPath.putIfAbsent(sections[index].path, () => index);
  }

  // EPUB3's nav document is authoritative when present. If it is absent,
  // malformed or contains no usable spine targets, try the EPUB2 NCX.
  final navItem = manifest.values
      .where((item) => item.properties.contains('nav'))
      .firstOrNull;
  if (navItem != null) {
    final navPath = _resolveArchiveHref(baseDirectory, navItem.href);
    final navBytes = resources[navPath];
    if (navPath.isNotEmpty && navBytes != null) {
      try {
        final parsed = html_parser.parse(_decodeXmlBytes(navBytes));
        final navs = parsed.querySelectorAll('nav');
        final toc =
            navs.where(_isEpubTocNavigation).firstOrNull ??
            navs.where((nav) => nav.querySelector('ol') != null).firstOrNull;
        final list = toc?.querySelector('ol');
        if (list != null) {
          var visited = 0;
          final tree = _parseEpubHtmlNavigationList(
            list,
            navPath,
            sectionByPath,
            sections,
            depth: 0,
            visited: () => ++visited,
          );
          final nav = coverage(tree);
          if (nav.targets > 0 && !nav.broken) return tree;
          unverifiedNav = tree;
        }
      } catch (_) {
        // Navigation is optional. A bad document must not break spine import.
      }
    }
  }

  final spineElement = elements
      .where((element) => element.localName == 'spine')
      .firstOrNull;
  final ncxId = spineElement?.getAttribute('toc');
  final ncxItem =
      (ncxId == null ? null : manifest[ncxId]) ??
      manifest.values
          .where(
            (item) =>
                item.mediaType.split(';').first.trim().toLowerCase() ==
                'application/x-dtbncx+xml',
          )
          .firstOrNull;
  if (ncxItem == null) return unverifiedNav;
  final ncxPath = _resolveArchiveHref(baseDirectory, ncxItem.href);
  final ncxBytes = resources[ncxPath];
  if (ncxPath.isEmpty || ncxBytes == null) return unverifiedNav;
  try {
    final ncx = XmlDocument.parse(_decodeXmlBytes(ncxBytes));
    final navMap = _firstElement(ncx, 'navMap');
    if (navMap == null) return unverifiedNav;
    var visited = 0;
    final tree = _parseEpubNcxNavigationPoints(
      navMap,
      ncxPath,
      sectionByPath,
      sections,
      depth: 0,
      visited: () => ++visited,
    );
    final nav = coverage(unverifiedNav);
    final ncxQuality = coverage(tree);
    return unverifiedNav.isEmpty ||
            ncxQuality.targets > nav.targets ||
            (nav.broken &&
                !ncxQuality.broken &&
                ncxQuality.targets > 0 &&
                ncxQuality.targets == nav.targets)
        ? tree
        : unverifiedNav;
  } catch (_) {
    return unverifiedNav;
  }
}

bool _isEpubTocNavigation(html_dom.Element nav) {
  final typeTokens = nav.attributes.entries
      .where(
        (entry) =>
            entry.key.toString() == 'type' ||
            entry.key.toString().endsWith(':type'),
      )
      .expand((entry) => entry.value.split(RegExp(r'\s+')))
      .map((token) => token.toLowerCase().split(':').last);
  return typeTokens.contains('toc') ||
      nav.attributes['role']
              ?.toLowerCase()
              .split(RegExp(r'\s+'))
              .contains('doc-toc') ==
          true;
}

List<ReaderEpubNavigationNode> _parseEpubHtmlNavigationList(
  html_dom.Element list,
  String navigationPath,
  Map<String, int> sectionByPath,
  List<ParsedReaderEpubSection> sections, {
  required int depth,
  required int Function() visited,
}) {
  if (depth >= _maxEpubNavigationDepth) return const [];
  final nodes = <ReaderEpubNavigationNode>[];
  for (final item in list.children.where(
    (element) => element.localName == 'li',
  )) {
    if (visited() > _maxEpubNavigationNodes) break;
    html_dom.Element? labelElement;
    html_dom.Element? linkElement;
    html_dom.Element? nestedList;
    for (final child in item.children) {
      if (child.localName == 'ol' || child.localName == 'ul') {
        nestedList ??= child;
        continue;
      }
      if (labelElement != null) continue;
      final anchor = child.localName == 'a' ? child : child.querySelector('a');
      final span = child.localName == 'span'
          ? child
          : child.querySelector('span');
      labelElement = anchor ?? span;
      linkElement = anchor;
    }
    final label = _normalizeEpubNavigationLabel(labelElement?.text ?? '');
    final children = nestedList == null
        ? const <ReaderEpubNavigationNode>[]
        : _parseEpubHtmlNavigationList(
            nestedList,
            navigationPath,
            sectionByPath,
            sections,
            depth: depth + 1,
            visited: visited,
          );
    final href = linkElement?.attributes['href'];
    final target = _resolveEpubNavigationTarget(navigationPath, href);
    final sectionIndex = target.path == null
        ? null
        : sectionByPath[target.path!];
    if (label.isEmpty && sectionIndex == null && children.isEmpty) continue;
    final resolvedLabel = label.isNotEmpty
        ? label
        : sectionIndex == null
        ? ''
        : sections[sectionIndex].title;
    if (resolvedLabel.isEmpty || sectionIndex == null && children.isEmpty) {
      continue;
    }
    nodes.add(
      ReaderEpubNavigationNode(
        label: resolvedLabel,
        sectionIndex: sectionIndex,
        fragment: sectionIndex == null ? null : target.fragment,
        children: List.unmodifiable(children),
      ),
    );
  }
  return List.unmodifiable(nodes);
}

List<ReaderEpubNavigationNode> _parseEpubNcxNavigationPoints(
  XmlElement parent,
  String navigationPath,
  Map<String, int> sectionByPath,
  List<ParsedReaderEpubSection> sections, {
  required int depth,
  required int Function() visited,
}) {
  if (depth >= _maxEpubNavigationDepth) return const [];
  final nodes = <ReaderEpubNavigationNode>[];
  for (final point in parent.childElements.where(
    (element) => element.localName == 'navPoint',
  )) {
    if (visited() > _maxEpubNavigationNodes) break;
    final label = _normalizeEpubNavigationLabel(
      point.childElements
          .where((element) => element.localName == 'navLabel')
          .expand((element) => element.descendants.whereType<XmlElement>())
          .where((element) => element.localName == 'text')
          .map((element) => element.innerText)
          .join(' '),
    );
    final href = point.childElements
        .where((element) => element.localName == 'content')
        .map((element) => element.getAttribute('src'))
        .firstOrNull;
    final children = _parseEpubNcxNavigationPoints(
      point,
      navigationPath,
      sectionByPath,
      sections,
      depth: depth + 1,
      visited: visited,
    );
    final target = _resolveEpubNavigationTarget(navigationPath, href);
    final sectionIndex = target.path == null
        ? null
        : sectionByPath[target.path!];
    if (label.isEmpty && sectionIndex == null && children.isEmpty) continue;
    final resolvedLabel = label.isNotEmpty
        ? label
        : sectionIndex == null
        ? ''
        : sections[sectionIndex].title;
    if (resolvedLabel.isEmpty || sectionIndex == null && children.isEmpty) {
      continue;
    }
    nodes.add(
      ReaderEpubNavigationNode(
        label: resolvedLabel,
        sectionIndex: sectionIndex,
        fragment: sectionIndex == null ? null : target.fragment,
        children: List.unmodifiable(children),
      ),
    );
  }
  return List.unmodifiable(nodes);
}

({String? path, String? fragment}) _resolveEpubNavigationTarget(
  String navigationPath,
  String? rawHref,
) {
  if (rawHref == null || rawHref.trim().isEmpty) {
    return (path: null, fragment: null);
  }
  final href = rawHref.trim();
  Uri? uri;
  try {
    uri = Uri.parse(href);
  } catch (_) {
    return (path: null, fragment: null);
  }
  if (uri.hasScheme || uri.hasAuthority) {
    return (path: null, fragment: null);
  }
  final fragmentAt = href.indexOf('#');
  final beforeFragment = fragmentAt < 0 ? href : href.substring(0, fragmentAt);
  final fragmentRaw = fragmentAt < 0 ? null : href.substring(fragmentAt + 1);
  final queryAt = beforeFragment.indexOf('?');
  final rawPath = queryAt < 0
      ? beforeFragment
      : beforeFragment.substring(0, queryAt);
  final navigationDirectory = navigationPath.contains('/')
      ? navigationPath.substring(0, navigationPath.lastIndexOf('/'))
      : '';
  final path = rawPath.isEmpty
      ? navigationPath
      : resolveReaderEpubArchiveHref(navigationDirectory, rawPath);
  if (path.isEmpty) return (path: null, fragment: null);
  String? fragment;
  if (fragmentRaw != null && fragmentRaw.isNotEmpty) {
    try {
      fragment = Uri.decodeComponent(fragmentRaw);
    } catch (_) {
      return (path: null, fragment: null);
    }
    if (fragment.contains('\u0000')) return (path: null, fragment: null);
  }
  return (path: path, fragment: fragment);
}

String _normalizeEpubNavigationLabel(String source) =>
    source.replaceAll(RegExp(r'[\s\u00A0]+'), ' ').trim();

// ---------------------------------------------------------------------------
// EPUB cover extraction.
//
// The discovery order mirrors Legado's `EpubPackageParser.findCoverHref()`:
// declared artwork first, guesswork last, and the guesswork never degrades into
// "the first image in the manifest".
// ---------------------------------------------------------------------------

final _coverReferencePattern = RegExp(
  '''(?:src|href)\\s*=\\s*["']([^"']+)["']''',
  caseSensitive: false,
);
final _coverCssUrlPattern = RegExp(
  '''url\\(\\s*["']?([^"')]+)["']?\\s*\\)''',
  caseSensitive: false,
);
final _svgPattern = RegExp(r'<svg[\s>]', caseSensitive: false);

Set<String> _propertyTokens(String? value) {
  if (value == null) return const {};
  return value
      .split(RegExp(r'\s+'))
      .map((token) => token.trim().toLowerCase())
      .where((token) => token.isNotEmpty)
      .toSet();
}

bool _isImageMediaType(String mediaType) =>
    mediaType.trim().toLowerCase().startsWith('image/');

bool _isCoverDocumentMediaType(String mediaType) {
  final value = mediaType.split(';').first.trim().toLowerCase();
  return value == 'application/xhtml+xml' ||
      value == 'text/html' ||
      value == 'image/svg+xml';
}

/// Best-effort cover lookup: a damaged or unsupported artwork leaves the book
/// without a cover instead of failing the import.
ParsedBookCover? _extractEpubCover(
  List<XmlElement> opfElements,
  Map<String, ({String href, String mediaType, Set<String> properties})>
  manifest,
  String baseDirectory,
  Archive archive,
) {
  try {
    final href = _findCoverHref(opfElements, manifest, baseDirectory, archive);
    if (href == null) return null;
    return _loadCoverArtwork(href, baseDirectory, archive);
  } catch (_) {
    return null;
  }
}

String? _findCoverHref(
  List<XmlElement> opfElements,
  Map<String, ({String href, String mediaType, Set<String> properties})>
  manifest,
  String baseDirectory,
  Archive archive,
) {
  /// Accepts a manifest id as well as a resource path: producers write both
  /// into `<meta name="cover" content="..."/>`. A manifest href is already an
  /// archive path, so it is tried before resolving against the OPF folder.
  String? candidate(String? rawValue) {
    final value = rawValue?.trim() ?? '';
    if (value.isEmpty) return null;
    final byId = manifest[value.startsWith('#') ? value.substring(1) : value];
    if (byId != null) {
      final path = _resolveArchiveHref(baseDirectory, byId.href);
      if (path.isNotEmpty && archive.findFile(path) != null) return path;
    }
    if (value.startsWith('#')) return null;
    for (final path in [
      _resolveArchiveHref('', value),
      _resolveArchiveHref(baseDirectory, value),
    ]) {
      if (path.isNotEmpty && archive.findFile(path) != null) return path;
    }
    return null;
  }

  bool hinted(String id, String href) =>
      _coverHintPattern.hasMatch(id) || _coverHintPattern.hasMatch(href);

  // EPUB 3 marks the manifest item itself.
  for (final item in manifest.values) {
    if (!item.properties.contains('cover-image')) continue;
    final found = candidate(item.href);
    if (found != null) return found;
  }

  // Some producers declare it in metadata instead, optionally refining an id.
  for (final meta in opfElements.where((e) => e.localName == 'meta')) {
    final property = meta.getAttribute('property')?.trim().toLowerCase();
    if (property != 'cover-image') continue;
    final text = meta.innerText.trim();
    final found =
        candidate(meta.getAttribute('refines')) ??
        candidate(text.isNotEmpty ? text : meta.getAttribute('content'));
    if (found != null) return found;
  }

  // EPUB 2 uses `<meta name="cover" content="manifest-id">`, and a number of
  // files put a relative resource path there instead.
  for (final meta in opfElements.where((e) => e.localName == 'meta')) {
    final name = meta.getAttribute('name')?.trim().toLowerCase();
    if (name != 'cover') continue;
    final found = candidate(meta.getAttribute('content'));
    if (found != null) return found;
    // Only the first such entry is trusted; later ones are the kind of noise
    // that would otherwise resurrect an unrelated title page.
    break;
  }

  // EPUB 2 commonly points at a cover document through guide. Kept behind the
  // explicit declarations because guide may hold a presentation-only title
  // page rather than the artwork.
  for (final reference in opfElements.where(
    (e) => e.localName == 'reference',
  )) {
    final type = reference.getAttribute('type')?.trim().toLowerCase();
    if (type != 'cover') continue;
    final found = candidate(reference.getAttribute('href'));
    if (found != null) return found;
    break;
  }

  // Packages omitting both declarations: limit the guesswork to resources whose
  // id or path actually carries a cover hint.
  for (final entry in manifest.entries) {
    final item = entry.value;
    if (!_isImageMediaType(item.mediaType)) continue;
    if (!hinted(entry.key, item.href)) continue;
    final found = candidate(item.href);
    if (found != null) return found;
  }
  for (final entry in manifest.entries) {
    final item = entry.value;
    if (!_isCoverDocumentMediaType(item.mediaType)) continue;
    if (!hinted(entry.key, item.href)) continue;
    final found = candidate(item.href);
    if (found != null) return found;
  }
  return null;
}

/// Reads the artwork and returns it in the stored shape. Raster images are
/// re-encoded; a cover document that only wraps the real artwork is followed one
/// level, which is what keeps SVG/XHTML covers from drawing blank.
ParsedBookCover? _loadCoverArtwork(
  String href,
  String baseDirectory,
  Archive archive,
) {
  final bytes = _readCoverBytes(href, archive);
  if (bytes == null) return null;
  final raster = _encodeRasterCover(bytes);
  if (raster != null) return raster;
  final directory = href.contains('/')
      ? href.substring(0, href.lastIndexOf('/'))
      : baseDirectory;
  for (final reference in _coverReferences(bytes)) {
    final path = _resolveArchiveHref(directory, reference);
    if (path.isEmpty || path == href) continue;
    final nested = _readCoverBytes(path, archive);
    if (nested == null) continue;
    final image = _encodeRasterCover(nested);
    if (image != null) return image;
  }
  if (_looksLikeSvg(bytes)) {
    return ParsedBookCover(bytes: bytes, extension: 'svg');
  }
  return null;
}

Uint8List? _readCoverBytes(String path, Archive archive) {
  final file = archive.findFile(path);
  if (file == null) return null;
  final content = file.content;
  if (content.isEmpty || content.length > _maxCoverResourceBytes) return null;
  return content;
}

String? _rasterFormat(Uint8List bytes) {
  if (_startsWithBytes(bytes, const [0x89, 0x50, 0x4e, 0x47])) return 'png';
  if (_startsWithBytes(bytes, const [0xff, 0xd8, 0xff])) return 'jpg';
  if (_startsWithBytes(bytes, const [0x47, 0x49, 0x46, 0x38])) return 'gif';
  if (_startsWithBytes(bytes, const [0x52, 0x49, 0x46, 0x46]) &&
      _startsWithBytes(bytes, const [0x57, 0x45, 0x42, 0x50], 8)) {
    return 'webp';
  }
  return null;
}

bool _startsWithBytes(Uint8List bytes, List<int> magic, [int offset = 0]) {
  if (bytes.length < offset + magic.length) return false;
  for (var index = 0; index < magic.length; index++) {
    if (bytes[offset + index] != magic[index]) return false;
  }
  return true;
}

/// Re-encodes raster artwork, or returns null when the payload is not a bitmap.
/// The format comes from the magic number rather than the declared media type —
/// the same last gate Legado applies before storing a cover.
ParsedBookCover? _encodeRasterCover(Uint8List bytes) {
  if (_rasterFormat(bytes) == null) return null;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  final wide = decoded.width >= decoded.height;
  final scaled =
      decoded.width > _maxCoverImageEdge || decoded.height > _maxCoverImageEdge
      ? img.copyResize(
          decoded,
          width: wide ? _maxCoverImageEdge : null,
          height: wide ? null : _maxCoverImageEdge,
        )
      : decoded;
  if (_hasTransparentPixel(scaled)) {
    return ParsedBookCover(bytes: img.encodePng(scaled), extension: 'png');
  }
  return ParsedBookCover(
    bytes: img.encodeJpg(scaled, quality: _coverJpegQuality),
    extension: 'jpg',
  );
}

/// Bounded alpha scan: artwork without real transparency is stored as JPEG,
/// which is what keeps the private directory small. The cap mirrors the scan
/// limit Legado applies before choosing between the two.
bool _hasTransparentPixel(img.Image image) {
  if (image.numChannels != 4 && image.numChannels != 2) return false;
  final total = image.width * image.height;
  if (total <= 0) return false;
  final step = total <= _maxCoverAlphaScanPixels
      ? 1
      : (total / _maxCoverAlphaScanPixels).ceil();
  for (var index = 0; index < total; index += step) {
    if (image.getPixel(index % image.width, index ~/ image.width).a < 255) {
      return true;
    }
  }
  return false;
}

/// Resource references a cover document may wrap the real artwork in.
Iterable<String> _coverReferences(Uint8List bytes) sync* {
  if (bytes.length > _maxCoverDocumentBytes) return;
  final source = _decodeXmlBytes(bytes);
  for (final pattern in [_coverReferencePattern, _coverCssUrlPattern]) {
    for (final match in pattern.allMatches(source)) {
      final value = match.group(1);
      if (value != null && value.isNotEmpty) yield value;
    }
  }
}

bool _looksLikeSvg(Uint8List bytes) {
  if (bytes.length > _maxCoverDocumentBytes) return false;
  final head = bytes.length <= 2048 ? bytes : bytes.sublist(0, 2048);
  return _svgPattern.hasMatch(_decodeXmlBytes(head));
}

XmlElement? _firstElement(XmlDocument document, String localName) {
  for (final element
      in document.rootElement.descendants.whereType<XmlElement>()) {
    if (element.localName == localName) return element;
  }
  return null;
}

void _checkEpubZipLimits(Uint8List bytes) {
  if (bytes.length < 22) throw const FormatException('EPUB 文件不是有效的 ZIP');
  final view = ByteData.sublistView(bytes);
  final minOffset = max(0, bytes.length - 65557);
  var endOffset = -1;
  for (var offset = bytes.length - 22; offset >= minOffset; offset--) {
    if (view.getUint32(offset, Endian.little) == 0x06054b50) {
      endOffset = offset;
      break;
    }
  }
  if (endOffset < 0) throw const FormatException('EPUB ZIP 目录损坏');
  final entries = view.getUint16(endOffset + 10, Endian.little);
  final directorySize = view.getUint32(endOffset + 12, Endian.little);
  final directoryOffset = view.getUint32(endOffset + 16, Endian.little);
  if (entries == 0xffff ||
      directorySize == 0xffffffff ||
      directoryOffset == 0xffffffff) {
    throw const FormatException('暂不支持 ZIP64 格式 EPUB');
  }
  if (entries > _maxEpubEntries ||
      directoryOffset + directorySize > endOffset) {
    throw const FormatException('EPUB 目录超出支持范围');
  }
  var offset = directoryOffset;
  var expandedBytes = 0;
  for (var index = 0; index < entries; index++) {
    if (offset + 46 > bytes.length ||
        view.getUint32(offset, Endian.little) != 0x02014b50) {
      throw const FormatException('EPUB ZIP 目录条目损坏');
    }
    final compressed = view.getUint32(offset + 20, Endian.little);
    final expanded = view.getUint32(offset + 24, Endian.little);
    final nameLength = view.getUint16(offset + 28, Endian.little);
    final extraLength = view.getUint16(offset + 30, Endian.little);
    final commentLength = view.getUint16(offset + 32, Endian.little);
    if (compressed == 0xffffffff || expanded == 0xffffffff) {
      throw const FormatException('暂不支持 ZIP64 格式 EPUB');
    }
    if (compressed == 0 && expanded > 0 ||
        compressed > 0 && expanded / compressed > 1000) {
      throw const FormatException('EPUB 压缩比例异常');
    }
    expandedBytes += expanded;
    if (expandedBytes > _maxExpandedEpubBytes) {
      throw const FormatException('EPUB 解压后超过 64 MB');
    }
    offset += 46 + nameLength + extraLength + commentLength;
    if (offset > directoryOffset + directorySize) {
      throw const FormatException('EPUB ZIP 目录条目越界');
    }
  }
}

String _resolveArchiveHref(String baseDirectory, String href) =>
    resolveReaderEpubArchiveHref(baseDirectory, href);

String _decodeXmlBytes(List<int> bytes) => decodeReaderEpubText(bytes);

String _decodeText(Uint8List bytes) => decodeTxtBytes(bytes);

String _fileTitle(String fileName) {
  final leaf = fileName.replaceAll('\\', '/').split('/').last;
  final dot = leaf.lastIndexOf('.');
  final name = (dot > 0 ? leaf.substring(0, dot) : leaf).trim();
  return name.isEmpty ? '未命名书籍' : name;
}
