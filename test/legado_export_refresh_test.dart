import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/book_export_service.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('全本导出应绕过旧目录，重新获取连载新增的第三章', () async {
    SharedPreferences.setMockInitialValues({});
    const src = LegadoBookSource(
      bookSourceUrl: 'https://export.example.test',
      bookSourceName: 'Export',
      ruleToc: LegadoTocRule(
        chapterList: r'$.rows[*]',
        chapterName: r'$.title',
        chapterUrl: r'$.url',
      ),
    );
    const book = LegadoBookItem(
      sourceUrl: 'https://export.example.test',
      sourceName: 'Export',
      name: 'Story',
      bookUrl: 'https://export.example.test/book',
      tocUrl: 'https://export.example.test/toc',
    );
    var total = 2;
    var requests = 0;
    await http.runWithClient(
      () async {
        final store = LegadoSourceStore.instance;
        store.resetForTest();
        await store.init();
        await store.upsertAll([src]);
        expect(await LegadoReaderBridge.rememberBook(src, book), isTrue);
        final item = LegadoReaderBridge.toShelfMediaItem(src, book);
        final first = await BookExportSourceResolver.loadCatalog(
          item: item,
          initialCachedChapterIds: {},
        );
        expect(first.chapters, hasLength(2));
        expect(requests, 1);
        total = 3;
        final fresh = await BookExportSourceResolver.loadCatalog(
          item: item,
          refreshDirectory: true,
          initialChapters: first.chapters,
          initialCachedChapterIds: first.chapters.map((c) => c.itemId).toSet(),
        );
        expect(fresh.offlineFallback, isFalse);
        expect(fresh.chapters, hasLength(3));
        expect(requests, 2);
        final saved = await LegadoBookService.instance.cachedToc(src, book);
        expect(saved, hasLength(3));
        total = 0;
        final fallback = await BookExportSourceResolver.loadCatalog(
          item: item,
          refreshDirectory: true,
          initialChapters: fresh.chapters,
          initialCachedChapterIds: {},
        );
        expect(fallback.offlineFallback, isTrue);
        expect(fallback.chapters, hasLength(3));
        expect(requests, 3);
      },
      () => MockClient((r) async {
        requests++;
        return http.Response(
          jsonEncode({
            'rows': [
              for (int i = 1; i <= total; i++)
                {'title': 'Chapter $i', 'url': '/chapter/$i'},
            ],
          }),
          200,
        );
      }),
    );
  });
}
