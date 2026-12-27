import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/shuqi_detail_page.dart';
import 'package:fqapp/services/secure_key_provider.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureKeys = MethodChannel('fqapp/secure_keys');
  setUp(() {
    setSingleChapterPrefs({'reader_page_mode': 'scroll'});
    SecureKeyProvider.instance.resetForTest();
    // Opening Shuqi now initializes the encrypted chapter catalogue. Resolve
    // its platform dependency instead of leaving a native-key timeout pending.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureKeys, (call) async {
          if (call.method == 'read') return base64Encode(List.filled(32, 7));
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureKeys, null);
    SecureKeyProvider.instance.resetForTest();
  });
  testWidgets('a toc failure keeps the book detail and offers a retry', (
    tester,
  ) async {
    var tocCalls = 0;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ShuqiDetailPage(
          bookId: '34078',
          bookLoader: (_) async => {
            'data': {
              'bookId': '34078',
              'name': '凡人修仙传',
              'author': '忘语',
              'intro': '一个普通山村小子',
              'kind': '玄幻',
              'coverUrl': '',
              'wordCount': '2451万字',
              'lastChapter': '第2451章',
              'status': '完结',
              'chapterTotalNum': 2451,
            },
          },
          tocLoader: (_) async {
            tocCalls++;
            if (tocCalls != 2) throw StateError('toc down');
            return {
              'data': {
                'path': 'h5',
                'total': 1,
                'chapters': [
                  {'chapterId': '2180322', 'title': '第1章 山边小村', 'isVip': false},
                ],
              },
            };
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);

    // 详情已经拿到，不能因为目录失败而整页报错。
    expect(find.text('忘语'), findsOneWidget);
    expect(find.text('一个普通山村小子'), findsOneWidget);
    expect(find.text('加载失败，请稍后重试'), findsOneWidget);
    // 「开始阅读」在目录为空时禁用，但详情本身仍然可见。
    expect(find.text('目录未加载'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '重试'));
    await pumpReaderAndSettle(tester);

    expect(tocCalls, 2);
    expect(find.text('加载失败，请稍后重试'), findsNothing);
    expect(find.text('第1章 山边小村'), findsOneWidget);
    expect(find.text('共 1 章'), findsOneWidget);

    // 再次下拉时目录请求失败，已有章节仍然可读。
    final indicator = tester.state<RefreshIndicatorState>(
      find.byType(RefreshIndicator),
    );
    final refresh = indicator.show();
    await pumpReaderAndSettle(tester);
    await refresh;
    expect(tocCalls, 3);
    expect(find.text('第1章 山边小村'), findsOneWidget);
    expect(find.text('目录未加载'), findsNothing);
    expect(find.text('刷新失败，已保留原有内容'), findsOneWidget);
  });

  testWidgets('刷新返回无效书旗目录时保留章节并提示', (tester) async {
    var calls = 0;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ShuqiDetailPage(
          bookId: '34078',
          readerStore: MemoryReaderStore(),
          bookLoader: (_) async => {
            'data': {'name': '测试书'},
          },
          tocLoader: (_) async => ++calls == 1
              ? {
                  'data': {
                    'path': 'h5',
                    'chapters': [
                      {'chapterId': '1', 'title': '原章节'},
                    ],
                  },
                }
              : {'code': 0, 'data': null},
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.text('原章节'), findsOneWidget);
    final refresh = tester
        .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
        .show();
    await pumpReaderAndSettle(tester);
    await refresh;
    expect(find.text('原章节'), findsOneWidget);
    expect(find.text('刷新失败，已保留原有内容'), findsOneWidget);
  });

  testWidgets('点击阅读等待历史时目录刷新，按章节 ID 在新目录打开', (tester) async {
    final store = _DelayedHistory();
    final gate = Completer<void>();
    var calls = 0;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ShuqiDetailPage(
          bookId: '34078',
          readerStore: store,
          bookLoader: (_) async => {
            'data': {'name': '测试书'},
          },
          chapterLoader: (_) async => '正文',
          tocLoader: (_) async {
            if (++calls > 1) await gate.future;
            return {
              'data': {
                'path': 'h5',
                'chapters': [
                  if (calls > 1) {'chapterId': '0', 'title': '新增序章'},
                  {'chapterId': '1', 'title': '原章节'},
                ],
              },
            };
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    final refresh = tester
        .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
        .show();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(calls, 2);
    store.delayNext = true;
    await tester.tap(find.text('开始阅读'));
    await tester.pump();
    expect(store.delayNext, isFalse);
    gate.complete();
    await tester.pump();
    await tester.pump();
    await refresh;
    store.historyGate.complete({
      'id': 'shuqi:34078',
      'kind': 'book',
      'chapterId': '1',
      'episode': 0,
    });
    await pumpReaderAndSettle(tester);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.startIndex, 1);
    expect(reader.chapters[reader.startIndex].itemId, '1');
    await pumpReaderWidget(tester, const SizedBox.shrink());
    await pumpReaderAndSettle(tester);
  });

  testWidgets('Shuqi resumes saved progress and respects catalogue choices', (
    tester,
  ) async {
    final history = MemoryReaderStore(
      entry: {
        'id': 'shuqi:34078',
        'bookId': 'shuqi:34078',
        'contentId': '34078',
        'source': 'shuqi',
        'kind': 'book',
        'chapterId': '2180323',
        'episode': 0,
        'positionVersion': 2,
        'textOffset': 300,
      },
    );
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ShuqiDetailPage(
          bookId: '34078',
          readerStore: history,
          chapterLoader: (chapter) async => List.generate(
            80,
            (i) => '${chapter.title} 第 $i 段用于验证阅读进度恢复的正文。',
          ).join('\n'),
          bookLoader: (_) async => {
            'data': {
              'bookId': '34078',
              'name': '凡人修仙传',
              'author': '忘语',
              'coverUrl': '',
            },
          },
          tocLoader: (_) async => {
            'data': {
              'path': 'h5',
              'total': 2,
              'chapters': [
                {'chapterId': '2180322', 'title': '第1章 山边小村', 'isVip': false},
                {'chapterId': '2180323', 'title': '第2章 山中修行', 'isVip': false},
              ],
            },
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);

    expect(find.text('继续阅读'), findsOneWidget);
    await tester.tap(find.text('继续阅读'));
    await pumpReaderAndSettle(tester);

    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.localOnly, isTrue);
    expect(reader.canRefreshChapter, isTrue);
    expect(
      reader.startIndex,
      1,
      reason: 'the chapter ID survives index changes',
    );
    expect(reader.readerStore, same(history));
    final position = tester
        .widget<ListView>(find.byKey(const ValueKey('reader-paragraph-list')))
        .controller!;
    expect(position.offset, greaterThan(0));
    expect(history.entry!['textOffset'], 300);
    expect(history.entry!['source'], 'shuqi');
    expect(history.entry!['contentId'], '34078');
    position.jumpTo(700);
    await tester.pump(const Duration(seconds: 2));
    expect(history.entry!['position'], 700);
    expect(history.seconds, 0);

    Navigator.of(tester.element(find.byType(ReaderPage))).pop();
    await pumpReaderAndSettle(tester);
    expect(find.text('继续阅读'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shuqi-chapter-0')));
    await pumpReaderAndSettle(tester);
    final selected = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(selected.startIndex, 0);
    expect(history.entry!['chapterId'], '2180322');

    await pumpReaderWidget(tester, const SizedBox.shrink());
    await pumpReaderAndSettle(tester);
    expect(history.seconds, 0);
  });
}

class _DelayedHistory extends MemoryReaderStore {
  bool delayNext = false;
  final historyGate = Completer<Map<String, dynamic>?>();

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) {
    if (!delayNext) return super.historyEntry(id);
    delayNext = false;
    return historyGate.future;
  }
}
