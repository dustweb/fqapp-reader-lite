import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/widgets/chapter_cache_sheet.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

void main() {
  final paths = <String>[];
  setUpAll(() {
    final client = MockClient((request) async {
      final path = request.url.path;
      paths.add(path);
      final illustrated = path.endsWith('/novel');
      return http.Response(
        jsonEncode({
          'code': 0,
          'data': {
            'content_decrypted': true,
            'content': illustrated ? '<p>版权信息页</p>' : '旧接口的纯文本',
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    http.runWithClient(() => ApiClient.instance, () => client);
  });
  tearDownAll(disposeReaderPortTestConfiguration);

  testWidgets('阅读器缓存面板收到仅含章名的图文响应时不回退纯文本', (tester) async {
    final cache = MemoryChapterCache();
    await cache.write(
      bookId: '930',
      chapterId: '0',
      title: '版权信息页',
      text: parseChapterContent('<p>已缓存的正文</p>').toCacheText(),
    );
    await _open(tester, ['版权信息页'], null, cache: cache);
    final action = find.byKey(const ValueKey('reader-cache'));
    if (action.evaluate().isEmpty) {
      final surface = find.byKey(const ValueKey('reader-page-surface'));
      await tester.tapAt(tester.getCenter(surface));
      await pumpReaderAndSettle(tester);
    }
    await tester.tap(action);
    await pumpReaderAndSettle(tester);

    final finder = find.byType(ChapterCacheSheet);
    final sheet = tester.widget<ChapterCacheSheet>(finder);
    paths.clear();
    await tester.runAsync(() async {
      await expectLater(
        sheet.loader(sheet.book.chapters.single),
        throwsA(isA<EmptyChapterException>()),
      );
    });
    expect(paths, ['/api/v1/chapters/0/novel']);
  });

  testWidgets('skip is opt-in and stops at a real preface across volumes', (
    tester,
  ) async {
    final cache = MemoryChapterCache();
    final calls = <String>[];
    await _open(tester, ['版权信息页', '分册页', '序言', '第一章'], (chapter) async {
      calls.add(chapter.itemId);
      final body = chapter.title == '序言' ? '<p>作者的话</p>' : '';
      return parseChapterContent('<p>${chapter.title}</p>$body').toCacheText();
    }, cache: cache);
    expect(calls, ['0']);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    await _tap(tester, '跳过空章节');
    expect(calls, containsAllInOrder(['0', '1', '2']));
    expect(find.byKey(const ValueKey('reader-page-surface')), findsOneWidget);
    expect(find.text('跳过空章节'), findsNothing);
    expect(cache.content['930']?.keys, ['2']);
  });

  testWidgets('next still advances once and the last blank has no skip', (
    tester,
  ) async {
    await _open(tester, [
      '版权信息页',
      '分册页',
      '尾页',
    ], (chapter) async => chapter.title);
    await _tap(tester, '下一章');
    expect(find.text('分册页'), findsOneWidget);
    await _tap(tester, '跳过空章节');
    expect(find.text('尾页'), findsOneWidget);
    expect(find.text('跳过空章节'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('上一章'), findsOneWidget);
  });

  testWidgets('one tap scans at most ten chapters', (tester) async {
    final calls = <String>[];
    await _open(tester, List.generate(13, (i) => '分册页$i'), (chapter) async {
      calls.add(chapter.itemId);
      return '';
    });
    await _tap(tester, '跳过空章节');
    expect(calls, List.generate(11, (i) => '$i'));
    expect(find.text('分册页10'), findsOneWidget);
    expect(find.text('跳过空章节'), findsOneWidget);
  });

  for (final (error, message) in [
    (const ApiException('denied', statusCode: 403), '当前没有本章的阅读权限'),
    (const ApiException('limited', upstreamCode: 429), '请求过于频繁，请稍后重试'),
    (TimeoutException('timeout'), '加载超时，请检查网络后重试'),
    (const FormatException(), '内容解析失败，请稍后重试'),
  ]) {
    testWidgets('skip stops on $message', (tester) async {
      final calls = <String>[];
      await _open(tester, ['版权信息页', '序言', '第一章'], (chapter) async {
        calls.add(chapter.itemId);
        if (chapter.itemId == '1') throw error;
        return chapter.title;
      });
      await _tap(tester, '跳过空章节');
      expect(calls, ['0', '1']);
      expect(find.text(message), findsOneWidget);
      expect(find.text('跳过空章节'), findsNothing);
      expect(find.text('重试'), findsOneWidget);
    });
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await pumpReaderAndSettle(tester);
}

Future<void> _open(
  WidgetTester tester,
  List<String> titles,
  ChapterTextLoader? loader, {
  MemoryChapterCache? cache,
}) async {
  setSingleChapterPrefs({'reader_page_mode': 'scroll'});
  final style = AppThemeStyleStore();
  await style.select(AppThemeStyle.classic);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpReaderAndSettle(tester);
    style.dispose();
  });
  await pumpReaderWidget(
    tester,
    AppUiHost(
      store: style,
      home: ReaderPage(
        bookId: '930',
        title: '多卷合集',
        chapters: [
          for (var i = 0; i < titles.length; i++)
            Chapter(
              itemId: '$i',
              title: titles[i],
              volumeName: i == 0 ? '总册' : '第一册',
            ),
        ],
        startIndex: 0,
        chapterLoader: loader,
        chapterCache: cache ?? MemoryChapterCache(),
        readerStore: MemoryReaderStore(),
        readerDevice: _Device(),
      ),
    ),
  );
  await pumpReaderAndSettle(tester);
}

class _Device extends ReaderDevice {
  @override
  Stream<ReaderDeviceStatus> get changes => const Stream.empty();
  @override
  Future<ReaderDeviceStatus?> start({
    required bool followSystem,
    required double brightness,
  }) async => ReaderDeviceStatus(time: DateTime(2026), battery: 64);
  @override
  Future<void> keepScreenOn(bool on) async {}
  @override
  Future<void> setImmersive(
    bool enabled, {
    bool showStatusBar = false,
    bool showNavigationBar = false,
    bool avoidCutout = false,
  }) async {}
  @override
  Future<void> close() async {}
}
