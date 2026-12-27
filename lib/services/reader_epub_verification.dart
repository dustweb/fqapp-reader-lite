part of 'reader_epub_document.dart';

File _savedEpubChapter(ImportedBook book, int index) => File(
  '${book.directory}${Platform.pathSeparator}${book.chapterFiles[index]}',
);

File _epubResource(String root, String path) => File(
  '$root${Platform.pathSeparator}${path.replaceAll('/', Platform.pathSeparator)}',
);

/// Keep hashing the entire original on every open, off the UI isolate. No
/// archive entries have to be inflated when the publication still matches.
Future<_CachedPublication?> _readCachedPublication(
  (String, String, int) request,
) async {
  final (path, hash, size) = request;
  final source = File(path);
  if (await source.length() != size ||
      (await sha256.bind(source.openRead()).first).toString() != hash) {
    throw const FormatException('保留的 EPUB 原书文档与导入记录不匹配');
  }
  final directory = Directory(
    '${source.parent.path}${Platform.pathSeparator}epub-document-v2',
  );
  try {
    return await _CachedPublication.read(directory, hash);
  } catch (_) {
    // Only derived metadata may be rebuilt from the verified original.
    return null;
  }
}

/// A validated publication index, shared by full preparation and reading.
class _CachedPublication {
  _CachedPublication(this.data, this.sections, this.paths, this.root);
  final Map data;
  final List<ReaderEpubSection> sections;
  final Set<String> paths;
  final String root;

  static Future<_CachedPublication?> read(
    Directory directory,
    String hash,
  ) async {
    final marker = File(
      '${directory.path}${Platform.pathSeparator}publication.json',
    );
    if (!await marker.exists()) return null;
    final data = jsonDecode(await marker.readAsString()) as Map;
    if (data['version'] != ReaderEpubDocumentStore._version ||
        data['sourceHash'] != hash) {
      return null;
    }
    final rawPaths = (data['resources'] as List).cast<String>();
    final paths = rawPaths.toSet();
    if (paths.isEmpty ||
        paths.length != rawPaths.length ||
        !paths.every(isReaderEpubResourcePath)) {
      return null;
    }
    final sections = [
      for (final raw in data['sections'] as List)
        ReaderEpubSection.fromJson(raw as Map),
    ];
    if (sections.isEmpty || !sections.every((s) => paths.contains(s.path))) {
      return null;
    }
    return _CachedPublication(
      data,
      List.unmodifiable(sections),
      paths,
      '${directory.path}${Platform.pathSeparator}resources',
    );
  }

  List<ReaderEpubNavigationNode>? navigation() {
    final raw = data['navigation'];
    if (raw is! List || data['outlineVersion'] != EpubChapterIndex.version) {
      return null;
    }
    try {
      return [
        for (final node in raw) ReaderEpubNavigationNode.fromJson(node as Map),
      ];
    } catch (_) {
      // A damaged extension can be upgraded without replacing the marker.
      return null;
    }
  }

  Future<ReaderEpubDocument?> open(ImportedBook book, int center) async {
    if (sections.length != book.chapters.length) return null;
    for (var i = 0; i < sections.length; i++) {
      final section = sections[i];
      if (section.legacySource ||
          section.chapterId != book.chapters[i].itemId ||
          section.title != book.chapters[i].title ||
          book.chapterIndex(section.chapterId) != i) {
        return null;
      }
    }
    final nodes = navigation();
    if (nodes == null) return null;
    final assets = {...paths}..removeAll(sections.map((s) => s.path));
    final verification = ReaderEpubVerification._(book, root, sections, assets);
    await Future.wait([
      for (final i in [center, center - 1, center + 1])
        if (i >= 0 && i < sections.length) verification._verify(i),
      verification._requireStyles(),
    ]);
    final outline = EpubChapterIndex.decode(data['outline']);
    return ReaderEpubDocument(
      placeholders: _placeholderIds(
        sections,
        _readPlaceholders(data, sections.length, outline),
      ),
      bookId: book.id,
      title: book.title,
      directory: root,
      sourceHash: book.sourceSha256!,
      sections: sections,
      navigation: _bindEpubNavigation(nodes, sections),
      outline: outline?.bind(sections),
      verification: verification,
    );
  }
}

/// Per-open verification state. A foreground jump can overtake the sequential
/// scan, or share its in-flight read. No text or decoded images are retained.
class ReaderEpubVerification {
  ReaderEpubVerification._(
    this._book,
    this._root,
    this._sections,
    this._assets,
  );

  final ImportedBook _book;
  final String _root;
  final List<ReaderEpubSection> _sections;
  final Set<String> _assets;
  final _checked = <int>{};
  final _pending = <int, Future<void>>{};
  Future<void>? _scan;
  Completer<void>? _resume;
  bool _stopped = false;

  void _pause(bool paused) {
    if (paused && !_stopped) {
      _resume ??= Completer<void>();
    } else {
      _resume?.complete();
      _resume = null;
    }
  }

  Future<void> _verifyId(String chapterId) async {
    final index = _book.chapterIndex(chapterId);
    if (index < 0) throw const FormatException('原书章节与已保存目录不匹配');
    await _verify(index);
  }

  Future<void> _verify(int index) async {
    if (_checked.contains(index)) return;
    final task = _pending.putIfAbsent(index, () => _check(index));
    try {
      await task;
      _checked.add(index);
    } finally {
      if (identical(_pending[index], task)) _pending.remove(index);
    }
  }

  Future<void> _check(int index) async {
    final section = _sections[index];
    final text = await _savedEpubChapter(_book, index).readAsString();
    final content = ChapterContent.fromCacheText(text);
    if (_epubContentHash(content) != section.canonicalHash) {
      throw const FormatException('已保存章节发生变化，原书排版不可用');
    }
    await _requireResource(section.path);
    for (final image in content.images) {
      final path = readerEpubLocalResourcePath(image.url);
      if (path != null && _assets.contains(path)) {
        await _requireResource(path);
        _assets.remove(path);
      }
    }
  }

  Future<void> _requireStyles() async {
    final styles = _assets
        .where((p) => p.toLowerCase().endsWith('.css'))
        .toList();
    for (final path in styles) {
      await _requireResource(path);
      _assets.remove(path);
    }
  }

  Future<void> _requireResource(String path) async {
    if (!await _epubResource(_root, path).exists()) {
      throw const FormatException('原书章节资源缺失，请重新打开本书');
    }
  }

  Future<void> _verifyRemaining() => _scan ??= _checkRemaining();

  Future<void> _checkRemaining() async {
    if (_stopped) return;
    Exception? firstFailure;
    for (var i = 0; i < _sections.length; i++) {
      while (_resume != null) {
        await _resume!.future;
      }
      if (_stopped) return;
      if (_checked.contains(i)) continue;
      try {
        await _verify(i);
      } on Exception catch (error) {
        firstFailure ??= error;
      }
    }
    // A foreground retry may remove a reference while this loop is suspended.
    for (final path in _assets.toList()) {
      while (_resume != null) {
        await _resume!.future;
      }
      if (_stopped) return;
      await _requireResource(path);
      _assets.remove(path);
    }
    if (firstFailure != null) throw firstFailure;
  }
}
