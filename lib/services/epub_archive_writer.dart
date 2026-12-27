part of 'book_epub_export.dart';

/// Only the central directory, titles and successful image references outlive
/// a chapter. ZipEncoder.add releases each entry after writing its local body.
class _EpubArchiveWriter {
  _EpubArchiveWriter(
    this.output, {
    required this.sourceResources,
    this.imageLoader,
    this.cancelled,
    Uint8List? coverBytes,
    String? coverExtension,
  }) {
    _zip.startEncode(output);
    _zip.add(
      ArchiveFile.noCompress(
        'mimetype',
        _epubMimeType.length,
        utf8.encode(_epubMimeType),
      ),
    );
    _zip.add(
      ArchiveFile.string(
        'META-INF/container.xml',
        '''<?xml version="1.0" encoding="UTF-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="EPUB/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''',
      ),
    );
    _zip.add(ArchiveFile.string('EPUB/styles.css', _epubStyles));

    if (coverBytes != null &&
        coverBytes.isNotEmpty &&
        coverBytes.length <= _maxEpubExportImageBytes) {
      final extension = _safeImageExtension(coverExtension ?? '', coverBytes);
      if (extension != null) {
        _coverHref = 'images/cover.$extension';
        _writeImage(_coverHref!, coverBytes);
      }
    }
  }

  final OutputStream output;
  final Map<String, Uint8List> sourceResources;
  final Future<Uint8List?> Function(String, String)? imageLoader;
  final bool Function()? cancelled;
  final _zip = ZipEncoder();
  final _slice = Stopwatch()..start();
  final _imageHrefs = <String, String>{};
  final chapterTitles = <String>[];
  String? _coverHref;
  int _imageBytes = 0;
  int _nextImage = 0;

  Future<void> yieldIfNeeded() async {
    if (_slice.elapsedMilliseconds < 16) return;
    await Future<void>.delayed(Duration.zero);
    _slice.reset();
  }

  void _writeImage(String href, Uint8List bytes) {
    _imageBytes += bytes.length;
    if (_imageBytes > _maxEpubExportBytes) {
      throw const FormatException('EPUB资源超过导出容量上限');
    }
    // Raster formats are already compressed. Store them directly to avoid
    // deflating and immediately inflating large images during validation.
    final path = 'EPUB/$href';
    _zip.add(
      href.endsWith('.svg')
          ? ArchiveFile.bytes(path, bytes)
          : ArchiveFile.noCompress(path, bytes.length, bytes),
    );
    _checkLength(output.length);
  }

  Future<void> addChapter(
    String id,
    String title,
    ChapterContent parsed,
  ) async {
    final number = chapterTitles.length + 1;
    final safeTitle = _xmlSafe(title).trim().isEmpty ? '第$number章' : title;
    final content = parsed.withoutLeadingTitle(title);
    final body = StringBuffer();
    for (final block in content.blocks) {
      switch (block) {
        case ChapterParagraph(:final text):
          body.write('<p>${_xmlText(text)}</p>\n');
        case ChapterCodeBlock(:final text):
          body.write('<pre><code>${_xmlText(text)}</code></pre>\n');
        case ChapterTableBlock(:final rows, :final headerRows):
          body.write('<table><tbody>\n');
          for (var rowIndex = 0; rowIndex < rows.length; rowIndex++) {
            body.write('<tr>');
            for (final cell in rows[rowIndex]) {
              final tag = headerRows.contains(rowIndex) ? 'th' : 'td';
              body.write('<$tag>${_xmlText(cell)}</$tag>');
            }
            body.write('</tr>\n');
          }
          body.write('</tbody></table>\n');
        case ChapterImage(:final url, :final alt):
          final sourceKey = _imageSourceKey(url);
          if (sourceKey == null) {
            if (alt.isNotEmpty) body.write('<p>${_xmlText(alt)}</p>\n');
            continue;
          }
          var href = _imageHrefs[sourceKey];
          if (href == null) {
            if (cancelled != null) {
              await yieldIfNeeded();
              if (cancelled!()) return;
            }
            Uint8List? bytes = sourceKey.startsWith('resource:')
                ? sourceResources[sourceKey.substring('resource:'.length)]
                : null;
            if (bytes == null && imageLoader != null) {
              bytes = await imageLoader!(id, url);
              if (cancelled?.call() ?? false) return;
            }
            final extension = bytes == null
                ? null
                : _sniffImageExtension(bytes);
            if (bytes == null ||
                extension == null ||
                bytes.length > _maxEpubExportImageBytes) {
              if (alt.isNotEmpty) body.write('<p>${_xmlText(alt)}</p>\n');
              continue;
            }
            href =
                'images/image_${(++_nextImage).toString().padLeft(5, '0')}.$extension';
            _imageHrefs[sourceKey] = href;
            _writeImage(href, bytes);
          }
          body.write(
            '<figure><img src="${_xmlAttribute('../$href')}" alt="${_xmlAttribute(alt)}"/></figure>\n',
          );
      }
    }
    final xhtml =
        '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN">
  <head><title>${_xmlText(safeTitle)}</title><link rel="stylesheet" type="text/css" href="../styles.css"/></head>
  <body><section epub:type="chapter"><h1>${_xmlText(safeTitle)}</h1>
${body.toString()}  </section></body>
</html>
''';

    _zip.add(ArchiveFile.string(_chapterPath(number), xhtml));
    _checkLength(output.length);
    chapterTitles.add(safeTitle);
  }

  void finish(String title, String author) {
    final identifier = _newEpubIdentifier();
    final coverHref = _coverHref;
    final manifest = StringBuffer()
      ..write(
        '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
      )
      ..write(
        '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
      )
      ..write('<item id="styles" href="styles.css" media-type="text/css"/>');
    for (var index = 0; index < chapterTitles.length; index++) {
      final stem = 'chapter_${(index + 1).toString().padLeft(5, '0')}';
      manifest.write(
        '<item id="$stem" href="text/$stem.xhtml" media-type="application/xhtml+xml"/>',
      );
    }
    if (coverHref != null) {
      final extension = coverHref.split('.').last;
      manifest.write(
        '<item id="cover-image" href="$coverHref" media-type="${_mediaTypeForImage(extension)}" properties="cover-image"/>',
      );
    }
    var imageIndex = coverHref == null ? 0 : 1;
    for (final href in _imageHrefs.values) {
      final mediaType = _mediaTypeForImage(href.split('.').last);
      manifest.write(
        '<item id="asset_${imageIndex++}" href="${_xmlAttribute(href)}" media-type="$mediaType"/>',
      );
    }
    final chapterRefs = [
      for (var index = 0; index < chapterTitles.length; index++)
        '<itemref idref="chapter_${(index + 1).toString().padLeft(5, '0')}"/>',
    ].join();
    final titleElement = _xmlText(
      title.trim().isEmpty ? '未命名书籍' : title.trim(),
    );
    final authorElement = author.trim().isEmpty
        ? ''
        : '<dc:creator>${_xmlText(author.trim())}</dc:creator>';
    final coverMeta = coverHref != null
        ? '<meta name="cover" content="cover-image"/>'
        : '';
    final modified =
        '${DateTime.now().toUtc().toIso8601String().split('.').first}Z';
    _zip.add(
      ArchiveFile.string(
        'EPUB/content.opf',
        '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0" unique-identifier="book-id" xml:lang="zh-CN">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="book-id">$identifier</dc:identifier><dc:title>$titleElement</dc:title>$authorElement<dc:language>zh-CN</dc:language><meta property="dcterms:modified">$modified</meta>$coverMeta</metadata>
  <manifest>${manifest.toString()}</manifest>
  <spine toc="ncx">$chapterRefs</spine>
</package>''',
      ),
    );
    _zip.add(
      ArchiveFile.string(
        'EPUB/nav.xhtml',
        '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN"><head><title>目录</title></head><body><nav epub:type="toc" id="toc"><h1>目录</h1><ol>
${[for (var index = 0; index < chapterTitles.length; index++) '<li><a href="text/chapter_${(index + 1).toString().padLeft(5, '0')}.xhtml">${_xmlText(chapterTitles[index])}</a></li>'].join('\n')}
</ol></nav></body></html>''',
      ),
    );
    _zip.add(
      ArchiveFile.string(
        'EPUB/toc.ncx',
        '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="$identifier"/><meta name="dtb:depth" content="1"/><meta name="dtb:totalPageCount" content="0"/><meta name="dtb:maxPageNumber" content="0"/></head><docTitle><text>$titleElement</text></docTitle><navMap>
${[for (var index = 0; index < chapterTitles.length; index++) '<navPoint id="navPoint-${index + 1}" playOrder="${index + 1}"><navLabel><text>${_xmlText(chapterTitles[index])}</text></navLabel><content src="text/chapter_${(index + 1).toString().padLeft(5, '0')}.xhtml"/></navPoint>'].join('\n')}
</navMap></ncx>''',
      ),
    );

    _zip.endEncode();
    _checkLength(output.length);
  }
}

String _chapterPath(int number) =>
    'EPUB/text/chapter_${number.toString().padLeft(5, '0')}.xhtml';

void _checkLength(int size) {
  if (size <= 0 || size > _maxEpubExportBytes) {
    throw const FormatException('EPUB ZIP 大小无效');
  }
}

/// A file-backed stream shares its underlying handle across ZIP entries.
/// Clear each decoded payload without closing the file until the last entry.
void _validateEpubArchive(InputStream input, int expectedChapters) {
  final names = <String>{};
  const xml = {
    'META-INF/container.xml',
    'EPUB/content.opf',
    'EPUB/nav.xhtml',
    'EPUB/toc.ncx',
  };
  try {
    _checkLength(input.length);
    ZipDecoder().decodeStream(
      input,
      verify: true,
      callback: (entry) {
        try {
          if (!entry.isFile || !names.add(entry.name)) {
            throw const FormatException('EPUB ZIP 项重复或无效');
          }
          // With archive, CRC checks happen on reading an entry, not on listing.
          final bytes = entry.content;
          if (names.length == 1 &&
              (entry.name != 'mimetype' ||
                  entry.compression != CompressionType.none ||
                  utf8.decode(bytes) != _epubMimeType)) {
            throw const FormatException('EPUB mimetype ZIP 项无效');
          }
          if (xml.contains(entry.name) || entry.name.startsWith('EPUB/text/')) {
            XmlDocument.parse(utf8.decode(bytes));
          }
        } finally {
          entry.clear();
        }
      },
    );
    for (final path in const {...xml, 'EPUB/styles.css'}) {
      if (!names.contains(path)) throw FormatException('EPUB 缺少 $path');
    }
    for (var i = 1; i <= expectedChapters; i++) {
      final path = _chapterPath(i);
      if (!names.contains(path)) throw FormatException('EPUB 缺少 $path');
    }
  } finally {
    input.closeSync();
  }
}

Future<void> _validateEpubFile(String path, int chapters) =>
    Isolate.run(() => _validateEpubArchive(InputFileStream(path), chapters));

Future<Uint8List?> _loadOptionalImage(
  Future<Uint8List?> Function(String, String) loader,
  String id,
  String url,
) async {
  try {
    return await loader(id, url).timeout(const Duration(seconds: 15));
  } catch (_) {
    // Keep the original alt text when an illustration is unavailable.
    return null;
  }
}
