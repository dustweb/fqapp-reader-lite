import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_epub_document.dart';

import 'support/fakes.dart';

void main() {
  tearDownAll(disposeReaderPortTestConfiguration);
  for (final path in ['titlepage.xhtml', 'story.xhtml']) {
    testWidgets(
      'opening a saved empty separator shows the following heading in $path',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'reader_scroll_chapter_mode': 'replace',
        });
        await prepareReaderPortTestConfiguration(tester);
        final store = ImportedBookStore.instance;
        final heading = path == 'titlepage.xhtml' ? '保留的扉页' : '一行就是全部正文';
        final book = (await tester.runAsync(
          () => store.importBytes(
            fileName: 'title.epub',
            bytes: _epub(
              opf: _opf(
                '<item id="name" href="name.xhtml" media-type="application/xhtml+xml"/>'
                    '<item id="title" href="$path" media-type="application/xhtml+xml"/>'
                    '<item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>',
                '<spine><itemref idref="name"/><itemref idref="title"/><itemref idref="one"/></spine>',
                title: '书名占位',
              ),
              extra: {
                'OEBPS/name.xhtml': '<html><body><h1>书名占位</h1></body></html>',
                'OEBPS/$path': '<html><body><h1>$heading</h1></body></html>',
              },
            ),
          ),
        ))!;
        final calls = <String>[];
        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: ReaderPage(
              bookId: book.id,
              title: book.title,
              chapters: book.chapters,
              startIndex: 0,
              localOnly: true,
              chapterLoader: (chapter) async {
                calls.add(chapter.itemId);
                return store.chapterText(book.id, chapter.itemId);
              },
              readerStore: MemoryReaderStore(),
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        expect(calls.first, book.chapters[1].itemId);
        expect(calls, isNot(contains(book.chapters.first.itemId)));
        expect(find.textContaining('暂无可显示正文'), findsNothing);
        expect(find.textContaining(heading, findRichText: true), findsWidgets);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }
  group('EPUB navigation', () {
    test(
      'EPUB drops empty physical sections from reading order without renumbering files',
      () async {
        final root = await Directory.systemTemp.createTemp('epub-separators-');
        addTearDown(() => root.delete(recursive: true));
        final store = ImportedBookStore(
          rootDirectoryProvider: () async => root,
        );
        final pages = {
          'cover': '<img src="front.jpg"/>',
          'legal': '<h1>版权页</h1><p>甲</p>',
          'name': '<h1>东西文化及其哲学</h1>',
          'empty': '<p> </p>',
          'preface': '<h1>自序</h1><p>正文</p>',
          'part': '<h1>上卷</h1>',
          'story': '<h1>第一章</h1><p>开篇</p>',
          'art': '<svg><path d="M0 0 H2"/></svg>',
          'spacer': '<br/>',
        };
        final bytes = _epub(
          opf: _opf(
            '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
                '${pages.keys.map((id) => '<item id="$id" href="$id.xhtml" media-type="application/xhtml+xml"/>').join()}',
            '<spine>${pages.keys.map((id) => '<itemref idref="$id"/>').join()}</spine>',
            title: '东西文化及其哲学 (世纪文库)',
          ),
          extra: {
            for (final e in pages.entries)
              'OEBPS/${e.key}.xhtml': '<html><body>${e.value}</body></html>',
            'OEBPS/nav.xhtml': '''<html><body><nav epub:type="toc"><ol>
            <li><a href="legal.xhtml">版权页</a></li>
            <li><a href="empty.xhtml">空白</a></li>
            <li><a href="preface.xhtml">自序</a></li>
            <li><a href="part.xhtml">上卷</a><ol>
              <li><a href="story.xhtml">第一章</a></li>
              <li><a href="art.xhtml">插页</a></li>
            </ol></li></ol></nav></body></html>''',
          },
        );
        final book = await store.importBytes(
          fileName: 'book.epub',
          bytes: bytes,
        );
        final ids = book.chapters.map((c) => c.itemId).toList();
        expect(ids, hasLength(pages.length));
        expect(book.epubChapterCount, 6);
        final marker = File(
          '${book.directory}/epub-document-v2/publication.json',
        );
        final manifest = File('${book.directory}/book.json');
        for (var pass = 0; pass < 3; pass++) {
          if (pass == 1) {
            final old = jsonDecode(await marker.readAsString()) as Map
              ..['outlineVersion'] = 2
              ..remove('placeholders');
            await marker.writeAsString(jsonEncode(old));
            final catalogue = jsonDecode(await manifest.readAsString()) as Map
              ..remove('epubOutlineVersion')
              ..['epubChapterCount'] = 9;
            await manifest.writeAsString(jsonEncode(catalogue));
          }
          final doc = (await store.epubDocument(book.id))!;
          expect(doc.sections.map((s) => s.chapterId), ids);
          expect(doc.placeholders, {ids[2], ids[3], ids[5], ids[8]});
          final reading = doc.readingOrder(book.chapters, ids[2]);
          expect(reading.id, ids[4]);
          expect(reading.chapters.map((e) => e.itemId), [
            ids[0],
            ids[1],
            ids[4],
            ids[6],
            ids[7],
          ]);
          expect(
            doc.readingOrder(book.chapters.reversed.toList(), ids[3]).id,
            ids[1],
          );
          expect(doc.readingOrder(book.chapters, ids[8]).id, ids[7]);
          final outline = doc.outline!;
          expect(outline.roots.map((e) => e.label), ['封面', '版权页', '自序', '上卷']);
          expect(outline.roots.last.start, isNull);
          expect(outline.readable.map((e) => e.label), [
            '封面',
            '版权页',
            '自序',
            '第一章',
            '插页',
          ]);
          expect(outline.forChapter(ids[2], 0), isNull);
          final preface = outline.forChapter(ids[4], 0)!;
          expect(outline.history(preface), {
            'epubEpisode': 2,
            'epubChapterCount': 6,
          });
          expect(
            outline.progress(preface, ids[4], 0, 10),
            closeTo(2 / 6, .0001),
          );
          expect((await store.book(book.id))!.toMediaItem().ep, '6');
          expect(await doc.readSection(ids[2]), contains('东西文化及其哲学'));
        }
      },
    );

    test(
      'headings, front matter and illustration pages are distinguished without a TOC',
      () {
        final pages = {
          'titlepage': '<h1>Book</h1>',
          'marked': '<section epub:type="titlepage"><h1>书名</h1></section>',
          'role': '<section role="doc-cover"><h1>书名</h1></section>',
          'legal': '<h1>版权页</h1>',
          'poster': '<div style="background-image:url(plate.jpg)"></div>',
          'art': '<img src="plate.jpg"/>',
          'single': '<h1>一</h1><p>乙</p>',
          'name': '<h1>书名</h1>',
          'blank': '<p>  </p>',
        };
        final parsed = parseImportedBookBytes(
          fileName: 'pages.epub',
          bytes: _epub(
            opf: _opf(
              pages.keys
                  .map(
                    (id) =>
                        '<item id="$id" href="$id.xhtml" media-type="application/xhtml+xml"/>',
                  )
                  .join(),
              '<spine>${pages.keys.map((id) => '<itemref idref="$id"/>').join()}</spine>',
              title: '书名',
            ),
            extra: {
              for (final e in pages.entries)
                'OEBPS/${e.key}.xhtml': '<html><body>${e.value}</body></html>',
            },
          ),
        );
        final pub = ParsedReaderEpubPublication.fromTransfer(
          parsed.epub!.toTransfer(),
        );
        expect(pub.outline, isNull);
        expect(pub.placeholders, [7, 8]);
        expect(pub.directoryCount, 7);
      },
    );

    test('only standalone book labels and confirmed groups are omitted', () {
      final pages = {
        'title': '<p>东西文化及其哲学</p>',
        'story': '<h1>整个故事都写在这里</h1>',
        'one': '<h1>一</h1>',
        'two': '<p>乙</p>',
        'volume': '<h1>上卷</h1>',
        'titlepage': '<p>东西文化及其哲学</p>',
        'text': '<h1>东西文化及其哲学</h1><p>正文</p>',
      };
      final parsed = parseImportedBookBytes(
        fileName: 'heading.epub',
        bytes: _epub(
          opf: _opf(
            '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
                '${pages.keys.map((id) => '<item id="$id" href="$id.xhtml" media-type="application/xhtml+xml"/>').join()}',
            '<spine>${pages.keys.map((id) => '<itemref idref="$id"/>').join()}</spine>',
            title: '东西文化及其哲学（世纪文库）',
          ),
          extra: {
            for (final e in pages.entries)
              'OEBPS/${e.key}.xhtml': '<html><body>${e.value}</body></html>',
            'OEBPS/nav.xhtml':
                '<html><body><nav epub:type="toc"><ol>'
                '<li><a href="title.xhtml">书名</a></li>'
                '<li><a href="story.xhtml">第一篇</a></li>'
                '<li><a href="volume.xhtml">上卷</a><ol>'
                '<li><a href="missing.xhtml">不存在</a></li></ol></li>'
                '</ol></nav></body></html>',
          },
        ),
      );
      final doc = parsed.epub!;
      expect(doc.placeholders, [0]);
      expect(doc.outline!.at(1, 0)!.label, '第一篇');
      expect(doc.outline!.at(2, 0)!.label, '一');
      expect(doc.outline!.at(4, 0)!.label, '上卷');
    });

    test('empty formatting is skipped and publisher CSS plates remain readable', () {
      final pages = {
        'art': '<div class="art"></div>',
        'plate': '<section class="plate"></section>',
        'blank': '<pre>  </pre><table><tr><td>&nbsp;</td></tr></table>',
        'image': '<img src=" "/>',
        'hidden':
            '<h1>书名</h1><p hidden="">隐藏</p><p style="display: none">隐藏</p>',
        'body': '<h1>第一章</h1><p>乙</p>',
      };
      final parsed = parseImportedBookBytes(
        fileName: 'css.epub',
        bytes: _epub(
          opf: _opf(
            '<item id="styles" href="art.css" media-type="text/css"/>'
                '<item id="img" href="art.svg" media-type="image/svg+xml"/>'
                '${pages.keys.map((id) => '<item id="$id" href="Text/$id.xhtml" media-type="application/xhtml+xml"/>').join()}',
            '<spine>${pages.keys.map((id) => '<itemref idref="$id"/>').join()}</spine>',
            title: '书名',
          ),
          extra: {
            'OEBPS/art.svg':
                '<svg xmlns="http://www.w3.org/2000/svg"><rect width="20" height="20"/></svg>',
            'OEBPS/art.css':
                '.plate {width:20px;height:20px;background:url(art.svg)}',
            for (final e in pages.entries)
              'OEBPS/Text/${e.key}.xhtml':
                  '<html><head>'
                  '<link rel="stylesheet" href="../art.css"/>'
                  '<style>.art {width:20px;height:20px;background-image:url(../art.svg)}</style>'
                  '</head><body>${e.value}</body></html>',
          },
        ),
      );
      expect(parsed.epub!.placeholders, [2, 3, 4]);
      expect(parsed.epub!.directoryCount, 3);
    });

    test(
      'old shelf counts recover after metadata edits, stale index and missing marker',
      () async {
        final root = await Directory.systemTemp.createTemp('epub-upgrade-');
        addTearDown(() => root.delete(recursive: true));
        final store = ImportedBookStore(
          rootDirectoryProvider: () async => root,
        );
        final book = await store.importBytes(
          fileName: 'old.epub',
          bytes: _epub(
            opf: _opf(
              '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
                  '<item id="separator" href="separator.xhtml" media-type="application/xhtml+xml"/>'
                  '<item id="story" href="Text/one.xhtml" media-type="application/xhtml+xml"/>',
              '<spine><itemref idref="separator"/><itemref idref="story"/></spine>',
              title: '书名',
            ),
            extra: {
              'OEBPS/separator.xhtml': '<html><body><h1>书名</h1></body></html>',
              'OEBPS/nav.xhtml':
                  '<html><body><nav epub:type="toc"><ol><li><a href="Text/one.xhtml">第一章</a></li></ol></nav></body></html>',
            },
          ),
        );
        final manifest = File('${book.directory}/book.json');
        final dir = Directory('${book.directory}/epub-document-v2');
        final marker = File('${dir.path}/publication.json');
        final data = jsonDecode(await manifest.readAsString()) as Map
          ..['epubOutlineVersion'] = 3
          ..['epubChapterCount'] = 2;
        await manifest.writeAsString(jsonEncode(data));
        final old = jsonDecode(await marker.readAsString()) as Map
          ..['outlineVersion'] = 3;
        await marker.writeAsString(jsonEncode(old));
        await store.updateMetadata(book.id, title: '新书名');
        for (var pass = 0; pass < 3; pass++) {
          if (pass == 1) {
            final cache = File(
              '${dir.path}/outline-v${EpubChapterIndex.version}.json',
            );
            final stale = jsonDecode(await cache.readAsString()) as Map
              ..['placeholders'] = [1];
            await cache.writeAsString(jsonEncode(stale));
          } else if (pass == 2) {
            await dir.delete(recursive: true);
            expect((await store.book(book.id))!.toMediaItem().ep, '2');
          }
          final doc = (await store.epubDocument(book.id))!;
          expect(doc.placeholders, {book.chapters.first.itemId});
          expect(
            doc.outline!.readable.single.chapterId,
            book.chapters.last.itemId,
          );
          final fresh = (await store.book(book.id))!;
          expect(fresh.toMediaItem().ep, '1');
          expect(fresh.title, '新书名');
          if (pass == 2) {
            await File(
              '${dir.path}/count-v${EpubChapterIndex.version}.json',
            ).delete();
            final staleBook = (await store.book(book.id))!;
            expect(staleBook.toMediaItem().ep, '2');
            final selected = (await store.openEpubDocument(
              staleBook,
              chapterId: book.chapters.last.itemId,
            ))!;
            expect(selected.placeholders, doc.placeholders);
            expect((await store.book(book.id))!.toMediaItem().ep, '1');
          }
        }
      },
    );

    test(
      'logical ranges deduplicate targets, retain cover and continuation pages',
      () {
        final parsed = parseImportedBookBytes(
          fileName: 'nested.epub',
          bytes: _epub(
            opf: _opf(
              '''<item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
          <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
          <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
          <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>''',
              '<spine><itemref idref="cover"/><itemref idref="one"/><itemref idref="two"/></spine>',
            ),
            extra: {
              'OEBPS/Text/cover.xhtml':
                  '<html><body><img src="front.jpg"/></body></html>',
              'OEBPS/Text/one.xhtml':
                  '<html><body><h1>卷一</h1><h2 id="a">开篇</h2><p>甲乙</p><h2 id="b">下篇</h2><p>丙</p></body></html>',
              'OEBPS/Text/two.xhtml': '<html><body><p>丁</p></body></html>',
              'OEBPS/nav.xhtml': '''<html><body><nav epub:type="toc"><ol>
          <li><a href="Text/one.xhtml">卷一</a><ol>
          <li><a href="Text/one.xhtml#a">开篇</a></li>
          <li><a href="Text/one.xhtml#a">重复</a></li>
          <li><a href="Text/one.xhtml#b">下篇</a></li>
          <li><a href="Text/one.xhtml#missing">缺失</a></li>
          </ol></li></ol></nav></body></html>''',
            },
          ),
        );
        final index = ParsedReaderEpubPublication.fromTransfer(
          parsed.epub!.toTransfer(),
        ).outline!;
        expect(index.count, 4);
        expect(index.readable.map((e) => e.label), ['封面', '开篇', '下篇']);
        expect(index.at(1, 3)?.start, 3);
        expect(index.at(1, 8)?.end, 9);
        expect(index.at(1, 9)?.label, '下篇');
        expect(index.at(1, 9)?.words, 4);
        expect(index.at(2, 0), same(index.at(1, 9)));
        final reverse = index.ordered(true);
        expect(reverse.ordered(true), same(reverse));
        expect(reverse.ordered(false), same(index));
        expect(reverse.readable.map((n) => n.label), ['开篇', '下篇', '封面']);
        expect(reverse.numberOf(reverse.at(0, 0)!), 3);
        expect(reverse.history(reverse.at(1, 9)!)['epubEpisode'], 2);
        final first = index.at(1, 4)!;
        expect(index.sourceAt(first, 1, 0, 44), 3);
        expect(index.sourceAt(first, 1, 1, 44), 8);
        expect(index.at(1, index.sourceAt(first, 1, 1, 44)), same(first));
        expect(index.partAt(index.at(1, 9)!, 1), (section: 2, fraction: 1.0));
      },
    );

    test('keeps a real preface and orders groups by first child offset', () {
      final parsed = parseImportedBookBytes(
        fileName: 'mixed.epub',
        bytes: _epub(
          opf: _opf(
            '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
                '<item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>',
            '<spine><itemref idref="one"/></spine>',
          ),
          extra: {
            'OEBPS/Text/one.xhtml':
                '<html><body><h1>序</h1><p>序文</p><h2 id="a">绪论</h2><p>甲</p><h2 id="b">开篇</h2><p>乙</p></body></html>',
            'OEBPS/nav.xhtml':
                '<html><body><nav epub:type="toc"><ol>'
                '<li><a href="Text/one.xhtml">序</a><ol><li><a href="Text/one.xhtml#a">绪论</a></li></ol></li>'
                '<li><span>上卷</span><ol><li><a href="Text/one.xhtml#b">开篇</a></li></ol></li>'
                '</ol></nav></body></html>',
          },
        ),
      );
      final index = parsed.epub!.outline!;
      expect(index.roots.map((n) => n.label), ['序', '上卷']);
      expect(index.at(0, 0)?.label, '序');
      expect(index.readable.map(index.numberOf), [0, 1, 3]);
      expect(index.at(0, index.readable.first.end!)?.label, '绪论');
    });

    final sample = Platform.environment['FQ_EPUB_HISTORY_SAMPLE'];
    if (sample != null) {
      test(
        'optional local history volume fixture has 61 directory entries',
        () async {
          final root = await Directory.systemTemp.createTemp('fq-epub-read-');
          addTearDown(() => root.delete(recursive: true));
          final store = ImportedBookStore(
            rootDirectoryProvider: () async => root,
          );
          final book = await store.importBytes(
            fileName: 'sample.epub',
            bytes: await File(sample).readAsBytes(),
          );
          final document = (await store.epubDocument(book.id))!;
          final index = document.outline!;
          expect(book.chapters.length, 8);
          expect((await store.book(book.id))!.toMediaItem().ep, '61');
          expect(index.count, 61);
          final preface = index.at(4, 0)!;
          expect(preface.label, '自序');
          expect(preface.words, greaterThanOrEqualTo(530));
          expect(index.at(4, preface.end!)?.label, '绪论');
          expect(
            index.roots.where((n) => n.label.startsWith('上编')).single.start,
            isNull,
          );
          final fourth = index.readable.singleWhere(
            (n) => n.fragment == 'sigil_toc_id_55',
          );
          expect(index.numberOf(fourth), 9);
          expect(index.at(5, fourth.start!), same(fourth));
          expect(fourth.words, greaterThan(4000));
          expect(index.at(5, fourth.end!)?.fragment, 'sigil_toc_id_56');
          expect(index.at(7, 0), same(index.readable.last));
          final saved = book.chapters[5].itemId;
          expect(fourth.chapterId, saved);
          final marker = File(
            '${book.directory}/epub-document-v2/publication.json',
          );
          final legacy = jsonDecode(await marker.readAsString()) as Map
            ..remove('outline')
            ..remove('outlineVersion');
          await marker.writeAsString(jsonEncode(legacy));
          for (var pass = 0; pass < 2; pass++) {
            final upgraded = (await store.epubDocument(book.id))!.outline!;
            final entry = upgraded.forChapter(saved, fourth.start!)!;
            expect(entry.fragment, fourth.fragment);
            expect(upgraded.history(entry), {
              'epubEpisode': 9,
              'epubChapterCount': 61,
            });
            expect(entry.words, fourth.words);
          }
        },
      );
    }
    test('broken NAV anchors fall through to NCX and inline offsets are stable', () {
      final parsed = parseImportedBookBytes(
        fileName: 'fallback.epub',
        bytes: _epub(
          opf: _opf(
            '''<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
          <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
          <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>''',
            '<spine toc="ncx"><itemref idref="one"/></spine>',
          ),
          extra: {
            'OEBPS/Text/one.xhtml':
                '<html><body><h1>卷一</h1><p>甲乙<a id="middle"></a>丙丁</p></body></html>',
            'OEBPS/nav.xhtml':
                '<html><body><nav epub:type="toc"><ol><li><a href="Text/one.xhtml">有效</a></li><li><a href="Text/one.xhtml#invalid">坏链接</a></li></ol></nav></body></html>',
            'OEBPS/toc.ncx': '''<ncx><navMap>
          <navPoint><navLabel><text>甲</text></navLabel><content src="Text/one.xhtml"/></navPoint>
          <navPoint><navLabel><text>丙</text></navLabel><content src="Text/one.xhtml#middle"/></navPoint>
          </navMap></ncx>''',
          },
        ),
      );
      final index = parsed.epub!.outline!;
      expect(index.at(0, 4)?.label, '甲');
      expect(index.at(0, 5)?.label, '丙');
      expect(index.at(0, 5)?.words, 2);
    });

    test('parses EPUB3 nav hierarchy and maps fragments to spine order', () {
      final parsed = parseImportedBookBytes(
        fileName: 'epub3.epub',
        bytes: _epub(
          opf: _opf(
            '''<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
               <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>''',
            '<spine><itemref idref="two"/><itemref idref="one"/></spine>',
          ),
          extra: {
            'OEBPS/Navigation/nav.xhtml':
                '''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
              <nav epub:type="landmarks"><ol>
                <li><a href="../Text/one.xhtml#landmark">Landmark</a></li>
              </ol></nav>
              <nav epub:type="toc"><ol>
                <li><a href="../Text/two.xhtml#middle%20heading">Part II</a><ol>
                  <li><a href="../Text/one.xhtml#start">First</a></li>
                  <li><a href="../../../outside.xhtml#escape">Bad archive path</a></li>
                  <li><a href="..%2F..%2F..%2Foutside.xhtml#escape">Encoded path traversal</a></li>
                  <li><a href="missing.xhtml#missing">Missing item</a></li>
                  <li><a href="../Text/one.xhtml#bad%">Malformed fragment</a></li>
                  <li><a href="https://example.test/book">External link</a></li>
                </ol></li>
              </ol></nav>
            </body></html>''',
          },
        ),
      );

      expect(parsed.chapters.map((chapter) => chapter.title), [
        'Second',
        'First',
      ]);
      expect(parsed.epub!.sections.map((section) => section.idref), [
        'two',
        'one',
      ]);
      expect(parsed.epub!.sections.map((section) => section.spineIndex), [
        0,
        1,
      ]);
      expect(parsed.epub!.navigation, hasLength(1));
      final part = parsed.epub!.navigation.single;
      expect(part.label, 'Part II');
      expect(part.sectionIndex, 0);
      expect(part.fragment, 'middle heading');
      expect(part.children.map((entry) => entry.label), ['First']);
      expect(part.children.single.sectionIndex, 1);
      expect(part.children.single.fragment, 'start');

      final transferred = ParsedReaderEpubPublication.fromTransfer(
        parsed.epub!.toTransfer(),
      );
      expect(transferred.navigation.single.children.single.fragment, 'start');
      expect(transferred.sections.map((section) => section.idref), [
        'two',
        'one',
      ]);
    });

    test('uses EPUB2 NCX when there is no EPUB3 nav document', () {
      final parsed = parseImportedBookBytes(
        fileName: 'epub2.epub',
        bytes: _epub(
          opf: _opf(
            '''<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
               <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>''',
            '<spine toc="ncx"><itemref idref="one"/><itemref idref="two"/></spine>',
          ),
          extra: {
            'OEBPS/toc.ncx': '''<?xml version="1.0"?>
              <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/">
                <navMap><navPoint id="part" playOrder="2"><navLabel><text>Part I</text></navLabel><content src="Text/one.xhtml#opening"/>
                  <navPoint id="chapter" playOrder="1"><navLabel><text>Chapter 1</text></navLabel><content src="Text/two.xhtml#body"/></navPoint>
                </navPoint></navMap>
              </ncx>''',
          },
        ),
      );

      expect(parsed.epub!.navigation.map((entry) => entry.label), ['Part I']);
      expect(parsed.chapters.map((chapter) => chapter.title), [
        'First',
        'Second',
      ]);
      final part = parsed.epub!.navigation.single;
      expect(part.sectionIndex, 0);
      expect(part.fragment, 'opening');
      expect(part.children.single.sectionIndex, 1);
      expect(part.children.single.fragment, 'body');
    });

    test('bad or missing navigation safely falls back to the spine', () {
      final parsed = parseImportedBookBytes(
        fileName: 'fallback.epub',
        bytes: _epub(
          opf: _opf(
            '''<item id="nav" href="missing/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>''',
            '<spine><itemref idref="one"/></spine>',
          ),
        ),
      );

      expect(parsed.chapters, hasLength(1));
      expect(parsed.chapters.single.title, 'First');
      expect(parsed.epub!.sections.single.spineIndex, 0);
      expect(parsed.epub!.navigation, isEmpty);
    });

    test(
      'navigation entries without hrefs leave the classic directory intact',
      () {
        final parsed = parseImportedBookBytes(
          fileName: 'missing-hrefs.epub',
          bytes: _epub(
            opf: _opf(
              '''<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>''',
              '<spine><itemref idref="one"/></spine>',
            ),
            extra: {
              'OEBPS/Navigation/nav.xhtml':
                  '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
              <nav epub:type="toc"><ol><li><span>Untargeted chapter</span></li></ol></nav>
            </body></html>''',
            },
          ),
        );

        expect(parsed.epub!.navigation, isEmpty);
        expect(parsed.chapters.map((chapter) => chapter.title), ['First']);
        expect(parsed.epub!.sections.map((section) => section.idref), ['one']);
        expect(parsed.epub!.sections.single.spineIndex, 0);
      },
    );

    test(
      'binds navigation to stable chapter ids and upgrades old manifests',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'fqapp-epub-navigation-',
        );
        try {
          final bytes = _epub(
            opf: _opf(
              '''<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
               <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>''',
              '<spine><itemref idref="two"/><itemref idref="one"/></spine>',
            ),
            extra: {
              'OEBPS/Navigation/nav.xhtml':
                  '''<html><body><nav epub:type="toc"><ol>
              <li><a href="../Text/two.xhtml#middle">Part II</a><ol>
                <li><a href="../Text/one.xhtml#start">First</a></li>
              </ol></li>
            </ol></nav></body></html>''',
            },
          );
          final parsed = parseImportedBookBytes(
            fileName: 'cached.epub',
            bytes: bytes,
          );
          final source = File(
            '${root.path}${Platform.pathSeparator}source.epub',
          )..writeAsBytesSync(bytes);
          final chapters = [
            for (var index = 0; index < parsed.chapters.length; index++)
              (
                chapterId: 'legacy-chapter-$index',
                title: parsed.chapters[index].title,
                text: parsed.chapters[index].text,
              ),
          ];
          final store = ReaderEpubDocumentStore.instance;
          final document = await store.prepareSource(
            bookId: 'legacy-navigation-test',
            source: source,
            title: parsed.title,
            chapters: chapters,
            publication: parsed.epub,
          );

          expect(document.sections.map((section) => section.chapterId), [
            'legacy-chapter-0',
            'legacy-chapter-1',
          ]);
          expect(document.navigation.single.chapterId, 'legacy-chapter-0');
          expect(
            document.navigation.single.children.single.chapterId,
            'legacy-chapter-1',
          );
          expect(document.navigation.single.fragment, 'middle');

          final marker = File(
            '${root.path}${Platform.pathSeparator}epub-document-v2'
            '${Platform.pathSeparator}publication.json',
          );
          final legacyMarker =
              jsonDecode(marker.readAsStringSync()) as Map<String, dynamic>
                ..remove('navigation');
          marker.writeAsStringSync(jsonEncode(legacyMarker));
          final reopened = await store.prepareSource(
            bookId: 'legacy-navigation-test',
            source: source,
            title: parsed.title,
            chapters: chapters,
          );

          expect(reopened.navigation.single.chapterId, 'legacy-chapter-0');
          expect(
            reopened.navigation.single.children.single.chapterId,
            'legacy-chapter-1',
          );
          expect(reopened.sections.map((section) => section.chapterId), [
            'legacy-chapter-0',
            'legacy-chapter-1',
          ]);
          final unchangedLegacyMarker =
              jsonDecode(marker.readAsStringSync()) as Map<String, dynamic>;
          expect(unchangedLegacyMarker.containsKey('navigation'), isFalse);
        } finally {
          await root.delete(recursive: true);
        }
      },
    );
  });
}

Uint8List _epub({required String opf, Map<String, String> extra = const {}}) {
  final archive = Archive()
    ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
    ..addFile(
      ArchiveFile.string(
        'META-INF/container.xml',
        '''<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>''',
      ),
    )
    ..addFile(ArchiveFile.string('OEBPS/content.opf', opf));
  for (final entry in extra.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  for (final path in ['OEBPS/Text/one.xhtml', 'OEBPS/Text/two.xhtml']) {
    if (extra.containsKey(path)) continue;
    archive.addFile(
      ArchiveFile.string(
        path,
        path.endsWith('one.xhtml')
            ? '<html><body><h1>First</h1><p>one text</p></body></html>'
            : '<html><body><h1>Second</h1><p>two text</p></body></html>',
      ),
    );
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

String _opf(
  String manifest,
  String spine, {
  String title = 'Navigation Test',
}) =>
    '''<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
      <metadata><dc:title>$title</dc:title></metadata>
      <manifest>$manifest</manifest>
      $spine
    </package>''';
