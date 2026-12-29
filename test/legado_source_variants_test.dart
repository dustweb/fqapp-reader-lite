import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:fqapp/services/legado_source_store.dart';

const primary = LegadoBookSource(
  bookSourceUrl: 'https://books.test#old',
  bookSourceName: '甲',
  searchUrl: '/find?q={{key}}',
  ruleSearch: LegadoSearchRule(
    bookList: 'a',
    name: 'text',
    bookUrl: 'href',
    intro: 'html',
  ),
  ruleBookInfo: LegadoBookInfoRule(intro: 'div@html'),
  ruleContent: LegadoContentRule(content: 'main@html'),
);
final sibling = primary.copyWith(
  bookSourceName: '乙',
  searchUrl: '/b?q={{key}}',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LegadoSourceStore.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.resetForTest();
  });
  tearDown(store.resetForTest);

  test('旧书源保留原标识，异名规则分别持久化、切换和导出', () async {
    SharedPreferences.setMockInitialValues({
      'fq_legado_book_sources_v1': jsonEncode([primary.toJson()]),
      'fq_legado_active_source_url_v1': primary.bookSourceUrl,
    });
    await store.init();
    final result = await store.upsertAll([sibling, primary], matchByName: true);
    expect(result, (added: 1, updated: 1));
    expect(store.activeSource!.sourceKey, primary.sourceKey);
    final other = store.sources.last;
    expect(other.sourceId, isNot(primary.sourceId));
    expect(other.sourceKey, isNot(primary.sourceKey));
    await store.setSourceVariable(other.sourceKey, '乙的设置');
    await store.setDetails(
      other.sourceId,
      name: '常用',
      group: '小说',
      comment: '',
    );
    await store.setEnabled(primary.sourceId, false);
    await store.setActiveSource(other.sourceId);
    store.resetForTest();
    await store.init();
    expect(store.enabledSources.single.sourceId, other.sourceId);
    expect(store.activeSource!.bookSourceName, '常用');
    expect(await store.getSourceVariable(other.sourceKey), '乙的设置');
    expect(await store.getSourceVariable(primary.sourceKey), isEmpty);
    final updated = await store.upsertAll([
      sibling.copyWith(searchUrl: '/new'),
      primary,
    ], matchByName: true);
    expect(updated, (added: 0, updated: 2));
    expect(store.activeSource!.bookSourceName, '常用');
    expect(store.activeSource!.bookSourceGroup, '小说');
    expect(store.activeSource!.searchUrl, '/new');
    expect(store.enabledSources, hasLength(1));
    final output = LegadoSourceIo.exportToJsonString(store.sources);
    expect(output, isNot(contains('_fq')));
    final exported = LegadoBookSource.parseJsonText(output);
    expect(exported.map((s) => s.bookSourceUrl), [
      primary.bookSourceUrl,
      primary.bookSourceUrl,
    ]);
    expect(exported.map((s) => s.bookSourceName), ['甲', '常用']);
    await store.remove(primary.sourceId);
    expect(store.activeSource!.sourceKey, other.sourceKey);
    expect(await store.getSourceVariable(other.sourceKey), '乙的设置');
    expect(await store.upsertAll([sibling], matchByName: true), (
      added: 0,
      updated: 1,
    ));
    expect(store.sources.single.sourceId, other.sourceId);
  });

  test('同站同一本书有独立的阅读标识，请求仍使用原站点，正文保留独立水印', () async {
    await store.upsertAll([primary, sibling], matchByName: true);
    final requests = <Uri>[];
    final service = LegadoBookService(
      client: MockClient((req) async {
        requests.add(req.url);
        final data = switch (req.url.path) {
          '/book' => '<div><p>甲</p><br>乙&nbsp;文</div>',
          '/chapter' => '<main>第一段<br>笔%趣%阁www.bi q u ge.info<br>第二段</main>',
          _ => '<a href="/book">书名</a>',
        };
        return http.Response.bytes(utf8.encode(data), 200);
      }),
    );
    addTearDown(service.close);
    final other = store.sources.last;
    final a = (await service.search(store.sources.first, 'hello')).single;
    final b = (await service.search(other, 'hello')).single;
    expect(requests.map((u) => u.host), ['books.test', 'books.test']);
    expect(requests.map((u) => u.path), ['/find', '/b']);
    expect(b.bookUrl, a.bookUrl);
    expect(b.scopedBookId, isNot(a.scopedBookId));
    expect(b.sourceUrl, other.sourceId);
    final detail = await service.bookInfo(other, b);
    expect(detail.intro, isNot(contains('<')));
    expect(detail.intro, contains('甲'));
    expect(detail.intro, contains('乙'));
    expect(await LegadoReaderBridge.rememberBook(other, detail), isTrue);
    final saved = await LegadoReaderBridge.loadRememberedBook(
      detail.scopedBookId,
    );
    expect(store.findByUrl(saved!.sourceUrl)!.bookSourceName, '乙');
    expect(saved.scopedBookId, detail.scopedBookId);
    final chapter = await service.content(
      other,
      detail,
      const LegadoChapterItem(
        index: 0,
        title: '测试',
        url: 'https://books.test/chapter',
      ),
    );
    expect(chapter.paragraphs, ['第一段', '笔%趣%阁www.bi q u ge.info', '第二段']);
  });
}
