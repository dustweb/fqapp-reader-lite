import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/media_item.dart';
import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';

part 'epub_chapter_index.dart';
part 'reader_epub_verification.dart';

@immutable
class ReaderEpubSection {
  const ReaderEpubSection({
    required this.chapterId,
    required this.idref,
    required this.spineIndex,
    required this.path,
    required this.title,
    required this.mediaType,
    required this.sourceHash,
    required this.canonicalHash,
    required this.legacySource,
  });
  final String chapterId, idref, path, title, mediaType;
  final int spineIndex;
  final String sourceHash, canonicalHash;

  /// Old caches can omit local media; their source offsets are never rewritten.
  final bool legacySource;

  Map<String, dynamic> toJson() => {
    'chapterId': chapterId,
    'idref': idref,
    'spineIndex': spineIndex,
    'path': path,
    'title': title,
    'mediaType': mediaType,
    'sourceHash': sourceHash,
    'canonicalHash': canonicalHash,
    'legacySource': legacySource,
  };

  factory ReaderEpubSection.fromJson(Map data) => ReaderEpubSection(
    chapterId: data['chapterId'] as String,
    idref: data['idref'] as String,
    spineIndex: data['spineIndex'] as int,
    path: data['path'] as String,
    title: data['title'] as String,
    mediaType: data['mediaType'] as String,
    sourceHash: data['sourceHash'] as String,
    canonicalHash: data['canonicalHash'] as String,
    legacySource: data['legacySource'] as bool,
  );
}

/// Produced alongside canonical chapter caches by the single import parser.
class ParsedReaderEpubSection {
  const ParsedReaderEpubSection({
    required this.idref,
    required this.spineIndex,
    required this.path,
    required this.title,
    required this.mediaType,
    required this.sourceHash,
    required this.canonicalHash,
    required this.legacyCanonicalHash,
  });
  final String idref, path, title, mediaType, sourceHash, canonicalHash;
  final int spineIndex;
  final String? legacyCanonicalHash;

  Map<String, Object?> toTransfer() => {
    'idref': idref,
    'spineIndex': spineIndex,
    'path': path,
    'title': title,
    'mediaType': mediaType,
    'sourceHash': sourceHash,
    'canonicalHash': canonicalHash,
    'legacyCanonicalHash': legacyCanonicalHash,
  };
  factory ParsedReaderEpubSection.fromTransfer(Map data) =>
      ParsedReaderEpubSection(
        idref: data['idref'] as String,
        spineIndex: data['spineIndex'] as int,
        path: data['path'] as String,
        title: data['title'] as String,
        mediaType: data['mediaType'] as String,
        sourceHash: data['sourceHash'] as String,
        canonicalHash: data['canonicalHash'] as String,
        legacyCanonicalHash: data['legacyCanonicalHash'] as String?,
      );
}

int? _directoryCount(
  EpubChapterIndex? outline,
  int sections,
  int placeholders,
) =>
    outline?.count ??
    (placeholders > 0 && placeholders < sections
        ? sections - placeholders
        : null);

class ParsedReaderEpubPublication {
  ParsedReaderEpubPublication({
    required this.sourceHash,
    required Map<String, Uint8List> resources,
    required List<ParsedReaderEpubSection> sections,
    List<ReaderEpubNavigationNode> navigation = const [],
    this.outline,
    this.placeholders = const [],
  }) : resources = Map.unmodifiable(resources),
       sections = List.unmodifiable(sections),
       navigation = List.unmodifiable(navigation);
  final String sourceHash;
  final Map<String, Uint8List> resources;
  final List<ParsedReaderEpubSection> sections;
  final List<ReaderEpubNavigationNode> navigation;
  final EpubChapterIndex? outline;
  final List<int> placeholders;
  int? get directoryCount =>
      _directoryCount(outline, sections.length, placeholders.length);

  Map<String, Object?> toTransfer() => {
    'outline': outline?.toJson(),
    'placeholders': placeholders,
    'sourceHash': sourceHash,
    'resources': resources,
    'sections': sections.map((section) => section.toTransfer()).toList(),
    'navigation': navigation.map((entry) => entry.toJson()).toList(),
  };
  factory ParsedReaderEpubPublication.fromTransfer(Map data) =>
      ParsedReaderEpubPublication(
        sourceHash: data['sourceHash'] as String,
        outline: EpubChapterIndex.decode(data['outline']),
        placeholders: (data['placeholders'] as List?)?.cast<int>() ?? const [],
        resources: (data['resources'] as Map).cast<String, Uint8List>(),
        sections: [
          for (final section in data['sections'] as List)
            ParsedReaderEpubSection.fromTransfer(section as Map),
        ],
        navigation: [
          if (data['navigation'] is List)
            for (final entry in data['navigation'] as List)
              ReaderEpubNavigationNode.fromJson(entry as Map),
        ],
      );
}

/// A publisher-supplied navigation entry. The EPUB spine remains the source of
/// chapter identity and order; these nodes only point into those sections.
@immutable
class ReaderEpubNavigationNode {
  const ReaderEpubNavigationNode({
    required this.label,
    required this.children,
    this.sectionIndex,
    this.chapterId,
    this.fragment,
    this.start,
    this.end,
    this.words,
    this.continuations = const [],
  });

  // Logical boundaries use the same UTF-16 source offsets as annotations.
  // A structural volume has children but no independent source interval.
  final int? start, end, words;
  final List<int> continuations;

  final String label;
  final int? sectionIndex;
  final String? chapterId;
  final String? fragment;
  final List<ReaderEpubNavigationNode> children;

  Map<String, Object?> toJson() => {
    'label': label,
    if (start != null) 'start': start,
    if (end != null) 'end': end,
    if (words != null) 'words': words,
    if (continuations.isNotEmpty) 'continuations': continuations,
    if (sectionIndex != null) 'sectionIndex': sectionIndex,
    if (chapterId != null) 'chapterId': chapterId,
    if (fragment != null) 'fragment': fragment,
    'children': children.map((entry) => entry.toJson()).toList(),
  };

  factory ReaderEpubNavigationNode.fromJson(Map data) =>
      ReaderEpubNavigationNode(
        label: data['label'] as String,
        start: data['start'] as int?,
        end: data['end'] as int?,
        words: data['words'] as int?,
        continuations:
            (data['continuations'] as List?)?.cast<int>() ?? const [],
        sectionIndex: data['sectionIndex'] as int?,
        chapterId: data['chapterId'] as String?,
        fragment: data['fragment'] as String?,
        children: [
          for (final entry in (data['children'] as List? ?? const []))
            ReaderEpubNavigationNode.fromJson(entry as Map),
        ],
      );
}

@immutable
class ReaderEpubDocument {
  const ReaderEpubDocument({
    required this.bookId,
    required this.title,
    required this.directory,
    required this.sourceHash,
    required this.sections,
    this.navigation = const [],
    this.outline,
    this.placeholders = const {},
    this._verification,
  });
  final ReaderEpubVerification? _verification;
  final EpubChapterIndex? outline;
  final Set<String> placeholders;
  int get directoryCount =>
      _directoryCount(outline, sections.length, placeholders.length) ??
      sections.length;

  /// Keep file IDs and source offsets intact for bookmarks and old history.
  /// A saved separator resumes at the next readable file in reading order.
  ({List<Chapter> chapters, String id}) readingOrder(
    List<Chapter> ordered,
    String id,
  ) {
    if (placeholders.isEmpty) return (chapters: ordered, id: id);
    final chapters = <Chapter>[];
    String? resume;
    var found = false;
    for (final chapter in ordered) {
      if (chapter.itemId == id) found = true;
      if (placeholders.contains(chapter.itemId)) continue;
      chapters.add(chapter);
      if (found) resume ??= chapter.itemId;
    }
    if (chapters.isEmpty) return (chapters: ordered, id: id);
    return (
      chapters: List<Chapter>.unmodifiable(chapters),
      id: found ? resume ?? chapters.last.itemId : id,
    );
  }

  final String bookId, title;

  /// Original resources, retaining the ZIP-relative CSS/font/image hierarchy.
  final String directory;
  final String sourceHash;
  final List<ReaderEpubSection> sections;
  final List<ReaderEpubNavigationNode> navigation;

  /// Full preparation already checked every saved chapter. A reading session
  /// instead checks each new physical chapter before using its coordinates.
  Future<void> verifyChapter(String chapterId) async {
    final check = _verification;
    if (check != null) await check._verifyId(chapterId);
  }

  bool isChapterVerified(String chapterId) {
    final check = _verification;
    return check == null ||
        check._checked.contains(check._book.chapterIndex(chapterId));
  }

  Future<void> verifyRemaining() async {
    final check = _verification;
    if (check != null) await check._verifyRemaining();
  }

  void pauseVerification(bool paused) => _verification?._pause(paused);

  void stopVerification() {
    _verification?._stopped = true;
    pauseVerification(false);
  }

  Future<String> readSection(String chapterId) async {
    await verifyChapter(chapterId);
    final section = sections.where((s) => s.chapterId == chapterId).firstOrNull;
    if (section == null || !isReaderEpubResourcePath(section.path)) {
      throw const FormatException('EPUB章节没有对应的原书文档');
    }
    final bytes = await File(
      '$directory${Platform.pathSeparator}${section.path.replaceAll('/', Platform.pathSeparator)}',
    ).readAsBytes();
    if (readerEpubSourceHash(bytes) != section.sourceHash) {
      throw const FormatException('EPUB章节资源已变化，请重新打开本书');
    }
    return decodeReaderEpubText(bytes);
  }

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'title': title,
    'directory': directory,
    'sourceHash': sourceHash,
    'sections': sections.map((section) => section.toJson()).toList(),
    'navigation': navigation.map((entry) => entry.toJson()).toList(),
  };
}

// A malformed derived index must never silently hide a readable section.
List<int> _readPlaceholders(Map data, int count, EpubChapterIndex? outline) {
  final indices = (data['placeholders'] as List).cast<int>();
  var previous = -1;
  for (final i in indices) {
    if (i <= previous ||
        i >= count ||
        (outline?.section(i).isNotEmpty ?? false)) {
      throw const FormatException('EPUB 占位章节索引与原书目录不一致');
    }
    previous = i;
  }
  return indices;
}

Set<String> _placeholderIds(
  List<ReaderEpubSection> sections,
  List<int> indices,
) {
  if (indices.isEmpty || sections.any((s) => s.legacySource)) return const {};
  return Set.unmodifiable([
    for (final i in indices)
      if (i >= 0 && i < sections.length) sections[i].chapterId,
  ]);
}

class ReaderEpubDocumentStore {
  ReaderEpubDocumentStore._();
  static final instance = ReaderEpubDocumentStore._();
  static const _version = 2;
  final _pending = <String, Future<ReaderEpubDocument>>{};
  final _opening = <(String, String, int), Future<_CachedPublication?>>{};

  Future<ReaderEpubDocument?> prepare(String bookId, {String? chapterId}) =>
      ImportedBookStore.instance.epubDocument(bookId, chapterId: chapterId);

  /// Start with the chapter chosen by history, even in a reversed directory.
  /// Only share the immutable publication, never the page's cancellation state.
  Future<ReaderEpubDocument?> prepareBook(
    ImportedBook book, {
    String? chapterId,
  }) async {
    if (book.format != 'epub') return null;
    final source = File(
      '${book.directory}${Platform.pathSeparator}source.epub',
    );
    if (!await source.exists()) return null;
    final index = chapterId == null ? -1 : book.chapterIndex(chapterId);
    final hash = book.sourceSha256;
    final size = book.sourceByteLength;
    if (index >= 0 &&
        hash != null &&
        size != null &&
        !_pending.containsKey(source.path)) {
      final key = (source.path, hash, size);
      final cached = await _share(
        _opening,
        key,
        () => compute(_readCachedPublication, key),
      );
      try {
        if (cached != null) {
          final document = await cached.open(book, index);
          if (document != null) return document;
        }
      } catch (_) {
        // An incomplete window needs the original rebuild/legacy checks below.
        // Do not change the saved text or positions in the fast path.
      }
    }
    return _share(_pending, source.path, () async {
      final chapters = [
        for (var i = 0; i < book.chapters.length; i++)
          (
            chapterId: book.chapters[i].itemId,
            title: book.chapters[i].title,
            text: await _savedEpubChapter(book, i).readAsString(),
          ),
      ];
      return _prepare(
        book.id,
        source,
        book.title,
        chapters,
        null,
        expectedHash: hash,
        expectedSize: size,
      );
    });
  }

  Future<T> _share<K, T>(
    Map<K, Future<T>> jobs,
    K key,
    Future<T> Function() start,
  ) {
    final task = jobs.putIfAbsent(key, start);
    return task.whenComplete(() {
      if (identical(jobs[key], task)) jobs.remove(key);
    });
  }

  Future<ReaderEpubDocument> prepareSource({
    required String bookId,
    required File source,
    required String title,
    required List<({String chapterId, String title, String text})> chapters,
    ParsedReaderEpubPublication? publication,
  }) {
    return _share(
      _pending,
      source.path,
      () => _prepare(bookId, source, title, chapters, publication),
    );
  }

  // Older books retain their original marker and all physical chapter IDs.
  Future<
    ({
      List<ReaderEpubNavigationNode> navigation,
      EpubChapterIndex? outline,
      List<int> placeholders,
    })
  >
  _upgradeOutline(
    Directory directory,
    Uint8List bytes,
    String hash,
    List<String> hashes,
  ) async {
    final cache = File(
      '${directory.path}${Platform.pathSeparator}outline-v${EpubChapterIndex.version}.json',
    );
    try {
      if (await cache.exists()) {
        final data = jsonDecode(await cache.readAsString()) as Map;
        if (data['sourceHash'] == hash &&
            listEquals((data['hashes'] as List).cast<String>(), hashes)) {
          final outline = EpubChapterIndex.decode(data['outline']);
          return (
            navigation: [
              for (final node in data['navigation'] as List)
                ReaderEpubNavigationNode.fromJson(node as Map),
            ],
            outline: outline,
            placeholders: _readPlaceholders(data, hashes.length, outline),
          );
        }
      }
    } catch (_) {
      // Recreate damaged metadata from the retained source.
    }
    final parsed = await compute<Uint8List, ParsedReaderEpubPublication>(
      _parseStoredPublication,
      bytes,
    );
    final same = listEquals(
      hashes,
      parsed.sections.map((s) => s.canonicalHash).toList(),
    );
    final outline = same ? parsed.outline : null;
    final placeholders = same ? parsed.placeholders : const <int>[];
    try {
      await cache.writeAsString(
        jsonEncode({
          'sourceHash': hash,
          'hashes': hashes,
          'navigation': parsed.navigation.map((e) => e.toJson()).toList(),
          'outline': outline?.toJson(),
          'placeholders': placeholders,
        }),
        flush: true,
      );
    } on FileSystemException {
      // A read-only book can still use the computed navigation.
    }
    return (
      navigation: parsed.navigation,
      outline: outline,
      placeholders: placeholders,
    );
  }

  Future<ReaderEpubDocument> _prepare(
    String bookId,
    File source,
    String title,
    List<({String chapterId, String title, String text})> chapters,
    ParsedReaderEpubPublication? publication, {
    String? expectedHash,
    int? expectedSize,
  }) async {
    final bytes = await source.readAsBytes();
    final sourceHash = readerEpubSourceHash(bytes);
    if ((expectedHash != null && sourceHash != expectedHash) ||
        (expectedSize != null && bytes.length != expectedSize)) {
      throw const FormatException('保留的 EPUB 原书文档与导入记录不匹配');
    }
    final hashes = [
      for (final chapter in chapters) readerEpubCanonicalHash(chapter.text),
    ];
    final directory = Directory(
      '${source.parent.path}${Platform.pathSeparator}epub-document-v2',
    );
    final resources = Directory(
      '${directory.path}${Platform.pathSeparator}resources',
    );
    if (publication == null) {
      try {
        final cached = await _CachedPublication.read(directory, sourceHash);
        if (cached != null && cached.sections.length == chapters.length) {
          final sections = cached.sections;
          var complete = true;
          for (var i = 0; i < sections.length; i++) {
            final section = sections[i];
            if (section.chapterId != chapters[i].chapterId ||
                section.title != chapters[i].title ||
                section.canonicalHash != hashes[i]) {
              complete = false;
              break;
            }
          }
          for (final path in cached.paths) {
            if (!complete) break;
            complete = await _epubResource(cached.root, path).exists();
          }
          if (complete) {
            final navigation = cached.navigation();
            // Older manifests can be upgraded without moving source offsets.
            final upgraded = navigation == null
                ? await _upgradeOutline(directory, bytes, sourceHash, hashes)
                : null;
            final outline = upgraded == null
                ? EpubChapterIndex.decode(cached.data['outline'])
                : upgraded.outline;
            final placeholders =
                upgraded?.placeholders ??
                _readPlaceholders(cached.data, sections.length, outline);
            return ReaderEpubDocument(
              placeholders: _placeholderIds(sections, placeholders),
              bookId: bookId,
              title: title,
              directory: cached.root,
              sourceHash: sourceHash,
              sections: sections,
              navigation: _bindEpubNavigation(
                upgraded?.navigation ?? navigation!,
                sections,
              ),
              outline: outline?.bind(sections),
            );
          }
        }
      } catch (_) {
        // Rebuild incomplete derived resources from the retained source.
      }
    }
    final ParsedReaderEpubPublication parsed =
        publication ??
        await compute<Uint8List, ParsedReaderEpubPublication>(
          _parseStoredPublication,
          bytes,
        );
    if (parsed.sourceHash != sourceHash ||
        parsed.sections.length != chapters.length) {
      throw const FormatException('旧导入章节与原书目录无法一一对应，请重新导入以使用原书排版；原文本仍可阅读');
    }
    final current = List.generate(
      hashes.length,
      (i) => hashes[i] == parsed.sections[i].canonicalHash,
    ).every((same) => same);
    final legacy = List.generate(
      hashes.length,
      (i) => hashes[i] == parsed.sections[i].legacyCanonicalHash,
    ).every((same) => same);
    if (!current && !legacy) {
      throw const FormatException('旧章节缓存与原书内容无法保持原位置映射，原书排版不可用；原文本仍可阅读');
    }
    final sections = [
      for (var i = 0; i < chapters.length; i++)
        ReaderEpubSection(
          chapterId: chapters[i].chapterId,
          idref: parsed.sections[i].idref,
          spineIndex: parsed.sections[i].spineIndex,
          path: parsed.sections[i].path,
          title: chapters[i].title,
          mediaType: parsed.sections[i].mediaType,
          sourceHash: parsed.sections[i].sourceHash,
          canonicalHash: hashes[i],
          legacySource: !current,
        ),
    ];
    final temporary = Directory(
      '${source.parent.path}${Platform.pathSeparator}.epub-document-v2-${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    final backup = Directory('${temporary.path}.previous');
    await temporary.create();
    try {
      final root = '${temporary.path}${Platform.pathSeparator}resources';
      for (final entry in parsed.resources.entries) {
        if (!isReaderEpubResourcePath(entry.key)) {
          throw const FormatException('EPUB资源路径无效');
        }
        final file = File(
          '$root${Platform.pathSeparator}${entry.key.replaceAll('/', Platform.pathSeparator)}',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(entry.value, flush: true);
      }
      await File(
        '${temporary.path}${Platform.pathSeparator}publication.json',
      ).writeAsString(
        jsonEncode({
          'version': _version,
          'sourceHash': sourceHash,
          'resources': parsed.resources.keys.toList()..sort(),
          'sections': sections.map((section) => section.toJson()).toList(),
          'outlineVersion': EpubChapterIndex.version,
          'outline': parsed.outline?.toJson(),
          'placeholders': parsed.placeholders,
          'navigation': parsed.navigation
              .map((entry) => entry.toJson())
              .toList(),
        }),
        flush: true,
      );
      if (await directory.exists()) await directory.rename(backup.path);
      try {
        await temporary.rename(directory.path);
      } catch (_) {
        if (await backup.exists()) await backup.rename(directory.path);
        rethrow;
      }
      if (await backup.exists()) await backup.delete(recursive: true);
    } finally {
      if (await temporary.exists()) await temporary.delete(recursive: true);
    }
    return ReaderEpubDocument(
      placeholders: _placeholderIds(sections, parsed.placeholders),
      bookId: bookId,
      title: title,
      directory: resources.path,
      sourceHash: sourceHash,
      sections: List.unmodifiable(sections),
      navigation: _bindEpubNavigation(parsed.navigation, sections),
      outline: parsed.outline?.bind(sections),
    );
  }
}

ParsedReaderEpubPublication _parseStoredPublication(Uint8List bytes) =>
    parseImportedBookBytes(fileName: 'source.epub', bytes: bytes).epub!;

List<ReaderEpubNavigationNode> _bindEpubNavigation(
  List<ReaderEpubNavigationNode> navigation,
  List<ReaderEpubSection> sections,
) => List.unmodifiable([
  for (final entry in navigation) _bindEpubNavigationNode(entry, sections),
]);

ReaderEpubNavigationNode _bindEpubNavigationNode(
  ReaderEpubNavigationNode entry,
  List<ReaderEpubSection> sections,
) {
  final index = entry.sectionIndex;
  final section = index != null && index >= 0 && index < sections.length
      ? sections[index]
      : null;
  return ReaderEpubNavigationNode(
    label: entry.label,
    sectionIndex: section == null ? null : index,
    chapterId: section?.chapterId,
    fragment: section == null ? null : entry.fragment,
    start: entry.start,
    end: entry.end,
    words: entry.words,
    continuations: entry.continuations,
    children: List.unmodifiable([
      for (final child in entry.children)
        _bindEpubNavigationNode(child, sections),
    ]),
  );
}

String readerEpubSourceHash(List<int> bytes) =>
    sha256.convert(bytes).toString();

/// Cache bookkeeping can change without changing the source coordinate space.
String readerEpubCanonicalHash(String cacheText) =>
    _epubContentHash(ChapterContent.fromCacheText(cacheText));

String _epubContentHash(ChapterContent content) {
  return readerEpubSourceHash(
    utf8.encode(
      ChapterContent(
        blocks: content.blocks,
        legacyText: content.legacyText,
      ).toCacheText(),
    ),
  );
}

String? readerEpubLocalResourcePath(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme != 'epub-resource' ||
      uri.hasAuthority ||
      !uri.path.startsWith('/') ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  try {
    final path = Uri.decodeComponent(uri.path.substring(1));
    return isReaderEpubResourcePath(path) ? path : null;
  } on FormatException {
    return null;
  }
}

bool isReaderEpubResourcePath(String path) =>
    path.isNotEmpty &&
    !path.startsWith('/') &&
    !path.contains('\\') &&
    !path.contains('\u0000') &&
    !path
        .split('/')
        .any((p) => p.isEmpty || p == '.' || p == '..' || p.contains(':'));

String resolveReaderEpubArchiveHref(String baseDirectory, String href) {
  Uri uri;
  try {
    uri = Uri.parse(href);
  } catch (_) {
    return '';
  }
  if (uri.hasScheme || uri.hasAuthority) return '';
  String path;
  try {
    path = Uri.decodeComponent(href.split('#').first.split('?').first);
  } catch (_) {
    return '';
  }
  if (path.isEmpty || path.contains('\\') || path.contains('\u0000')) return '';
  final parts = path.startsWith('/')
      ? <String>[]
      : baseDirectory.split('/').where((p) => p.isNotEmpty).toList();
  for (final part in path.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (parts.isEmpty) return '';
      parts.removeLast();
    } else {
      if (part.contains(':')) return '';
      parts.add(part);
    }
  }
  final resolved = parts.join('/');
  return isReaderEpubResourcePath(resolved) ? resolved : '';
}

String? readerEpubImageUrl(String sectionPath, String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  if (uri.hasScheme) {
    return uri.scheme == 'http' || uri.scheme == 'https' ? raw : null;
  }
  final slash = sectionPath.lastIndexOf('/');
  final path = resolveReaderEpubArchiveHref(
    slash < 0 ? '' : sectionPath.substring(0, slash),
    raw,
  );
  return path.isEmpty
      ? null
      : Uri(scheme: 'epub-resource', path: '/$path').toString();
}

String decodeReaderEpubText(List<int> bytes) {
  if (bytes.length >= 2 &&
      (bytes[0] == 0xff && bytes[1] == 0xfe ||
          bytes[0] == 0xfe && bytes[1] == 0xff)) {
    final littleEndian = bytes[0] == 0xff;
    final units = <int>[];
    for (var offset = 2; offset + 1 < bytes.length; offset += 2) {
      units.add(
        littleEndian
            ? bytes[offset] | bytes[offset + 1] << 8
            : bytes[offset] << 8 | bytes[offset + 1],
      );
    }
    if (bytes.length.isOdd) units.add(0xfffd);
    return String.fromCharCodes(units);
  }
  final start =
      bytes.length >= 3 &&
          bytes[0] == 0xef &&
          bytes[1] == 0xbb &&
          bytes[2] == 0xbf
      ? 3
      : 0;
  return utf8.decode(bytes.sublist(start), allowMalformed: true);
}
