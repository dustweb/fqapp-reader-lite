import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/comic_reader_page.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/widgets/desktop_chapter_sidebar.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart' show gappedVideoDirectory;

void main() {
  setUp(() {
    const nativeChannel = MethodChannel('fqapp/native_player');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // Navigation may mount a PlayerPage while real reader I/O is being drained.
    // This suite inspects route intent; no native player plugin is installed.
    messenger.setMockMethodCallHandler(nativeChannel, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(nativeChannel, null);
    });
  });

  testWidgets('短剧刷新失败返回单集兜底时仍可打开原有完整目录', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var calls = 0;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _item('video').copyWith(episodeId: 'first'),
          readerStore: MemoryReaderStore(),
          detailLoader: (id, {String tab = '短剧'}) async => {},
          directoryLoader: (id, {String tab = '短剧'}) async {
            if (++calls == 1) return [_chapters];
            throw StateError('offline');
          },
          seriesLoader: (_) async => SeriesDetail.empty,
          extrasLoader: (_) async => const DetailExtras(),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    final indicator = tester.state<RefreshIndicatorState>(
      find.byType(RefreshIndicator),
    );
    final refresh = indicator.show();
    await pumpReaderAndSettle(tester);
    await refresh;
    expect(calls, 2);
    final button = find.byKey(const Key('detail_directory_button'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await pumpReaderAndSettle(tester);
    expect(
      find.byKey(const Key('detail_directory_chapter_second')),
      findsOneWidget,
    );
  });

  for (final recent in [true, false]) {
    testWidgets(
      '${recent ? "recent audio" : "detail continue"} restores both the chapter ID and position',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final observer = _RouteObserver();
        final store = ControlledReaderStore(
          entry: {
            'id': 'audio:book',
            'kind': 'audio',
            'chapterId': 'second',
            'episode': 0,
            'position': 37.5,
            'duration': 120.0,
          },
        );
        await pumpReaderWidget(
          tester,
          MaterialApp(
            navigatorObservers: [observer],
            home: DetailPage(
              item: _item('audio'),
              readerStore: store,
              resumePlayback: recent,
              detailLoader: (id, {String tab = '小说'}) async => {},
              directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
              extrasLoader: (_) async => const DetailExtras(),
            ),
          ),
        );
        if (!recent) {
          await pumpReaderAndSettle(tester);
          expect(find.textContaining('继续收听'), findsOneWidget);
          await tester.tap(find.byKey(const Key('detail_read_button')));
        }
        await tester.idle();
        final route = observer.lastRoute! as MaterialPageRoute;
        final page =
            route.builder(tester.element(find.byType(MaterialApp)))
                as AudioPage;
        expect(page.startIndex, 1);
        expect(page.resumeSession, isTrue);
        expect(page.resumePausedSession, isTrue);
        final player = ControlledNativePlayer();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          MaterialApp(
            home: AudioPage(
              bookId: page.bookId,
              title: page.title,
              chapters: page.chapters,
              historyStore: page.historyStore,
              startIndex: page.startIndex,
              startPosition: page.startPosition,
              resumeSession: page.resumeSession,
              sourceLoader: (id, {toneId}) async => AudioSource(
                itemId: id,
                url: 'https://example.invalid/$id.mp3',
                toneId: toneId ?? '0',
              ),
              voicesLoader: () async => const [],
              playerFactory: () => player,
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(player.position, const Duration(milliseconds: 37500));
      },
    );
  }

  testWidgets('recent video cannot replace home during the back animation', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final nav = GlobalKey<NavigatorState>();
    final directory = Completer<List<List<Chapter>>>();
    final observer = _RouteObserver();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        navigatorKey: nav,
        navigatorObservers: [observer],
        home: const Scaffold(body: Text('home')),
      ),
    );
    nav.currentState!.push(
      MaterialPageRoute(
        builder: (_) => DetailPage(
          item: _item('video'),
          readerStore: ControlledReaderStore(),
          resumePlayback: true,
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) => directory.future,
          extrasLoader: (_) async => const DetailExtras(),
          seriesLoader: (_) async => SeriesDetail.empty,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.byType(DetailPage), findsOneWidget);
    final detailRoute = observer.lastRoute;
    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    directory.complete([_chapters]);
    await tester.idle();
    expect(
      observer.lastRoute,
      same(detailRoute),
      reason: 'No replacement after pop',
    );
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
  });

  for (final action in ['directory', 'resume', 'recent']) {
    testWidgets('Windows gapped video $action keeps ordinal 99 and entry ID', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      SharedPreferences.setMockInitialValues({});
      const nativeChannel = MethodChannel('fqapp/native_player');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(nativeChannel, (_) async => null);
      await tester.binding.setSurfaceSize(const Size(1366, 900));
      addTearDown(() async {
        await pumpReaderWidget(tester, const SizedBox.shrink());
        await tester.pump();
        messenger.setMockMethodCallHandler(nativeChannel, null);
        debugDefaultTargetPlatformOverride = null;
        await tester.binding.setSurfaceSize(null);
      });
      final raw = gappedVideoDirectory();
      final entries = (raw['data'] as Map)['episodes'] as List;
      expect(entries[16]['number'], 18);
      final episodes = parseDirectory(raw).expand((volume) => volume).toList();
      final store = ControlledReaderStore(
        entry: action != 'directory'
            ? {
                'id': '7711747072818416665',
                'kind': 'manju',
                'episodeId': episodes[98].itemId,
                'episode': 0, // Deliberately stale position: the ID must win.
                'position': 37.0,
              }
            : null,
      );
      final observer = _RouteObserver();
      await pumpReaderWidget(
        tester,
        MaterialApp(
          navigatorObservers: [observer],
          home: DetailPage(
            item: MediaItem(
              id: '7711747072818416665',
              title: '废土黑作坊 第二季',
              cover: '',
              author: '',
              badge: '',
              ep: '120',
              kind: 'manju',
            ),
            readerStore: store,
            resumePlayback: action == 'recent',
            detailLoader: (id, {String tab = '小说'}) async => {},
            directoryLoader: (id, {String tab = '小说'}) async => [episodes],
            extrasLoader: (_) async => const DetailExtras(),
            seriesLoader: (_) async => SeriesDetail.empty,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      final context = tester.element(find.byType(MaterialApp));
      if (action == 'directory') {
        await tester.tap(find.text('目录'));
        await pumpReaderAndSettle(tester);
        await tester.enterText(
          find.descendant(
            of: find.byType(DesktopChapterSidebar),
            matching: find.byType(TextField),
          ),
          '第99集',
        );
        await pumpReaderAndSettle(tester);
        await tester.tap(
          find.byWidgetPredicate(
            (widget) => widget is Text && widget.data == '第99集',
          ),
        );
      } else if (action == 'recent') {
        expect(find.byType(DetailPage), findsNothing);
        expect(find.byType(PlayerPage), findsOneWidget);
      } else {
        expect(find.text('继续观看 · 第99集'), findsOneWidget);
        await tester.tap(find.byKey(const Key('detail_read_button_desktop')));
      }
      await tester.idle();
      final page =
          (observer.lastRoute! as MaterialPageRoute).builder(context)
              as PlayerPage;
      expect(page.startIndex, 98);
      expect(page.eps[page.startIndex].itemId, episodes[98].itemId);
      expect(page.eps[page.startIndex].title, '第99集');

      // Continue the captured production route through source resolution to
      // the native create boundary, without opening a decoder or remote media.
      await pumpReaderWidget(tester, const SizedBox.shrink());
      final players = <ControlledNativePlayer>[];
      final requested = <String>[];
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: PlayerPage(
            bookId: page.bookId,
            kind: page.kind,
            title: page.title,
            eps: page.eps,
            startIndex: page.startIndex,
            historyStore: store,
            playerFactory: () {
              final player = ControlledNativePlayer();
              players.add(player);
              return player;
            },
            contentLoader: (chapter) async {
              requested.add(chapter.itemId);
              return {
                'video_url': 'https://example.invalid/${chapter.itemId}.mp4',
              };
            },
          ),
        ),
      );
      await _flushGappedVideo(tester);
      expect(requested.first, episodes[98].itemId);
      expect(
        players.single.calls,
        contains('create:https://example.invalid/entry-98.mp4'),
      );
      if (action != 'directory') {
        expect(players.single.createdStartMs, contains(37000));
      } else {
        await tester.tap(find.byTooltip('上一集'));
        await _flushGappedVideo(tester);
        expect(
          players.last.calls,
          contains('create:https://example.invalid/entry-97.mp4'),
        );
        await tester.tap(find.byTooltip('下一集'));
        await _flushGappedVideo(tester);
        expect(
          players.last.calls,
          contains('create:https://example.invalid/entry-98.mp4'),
        );
        players.last.emitCompleted();
        await _flushGappedVideo(tester);
        expect(
          players.last.calls,
          contains('create:https://example.invalid/entry-99.mp4'),
        );
        tester
            .widget<VideoPlayerChrome>(find.byType(VideoPlayerChrome))
            .onSelectEpisode(16);
        await _flushGappedVideo(tester);
        expect(
          players.last.calls,
          contains('create:https://example.invalid/entry-16.mp4'),
        );
      }
    });
  }

  for (final platform in [
    TargetPlatform.linux,
    TargetPlatform.android,
    TargetPlatform.windows,
  ]) {
    final blocked = platform == TargetPlatform.linux;
    for (final style
        in blocked ? AppThemeStyle.values : [AppThemeStyle.archive]) {
      for (final kind in ['video', 'manju']) {
        for (final action in ['primary', 'episode']) {
          // Controls sample both actions/kinds without repeating the Linux matrix.
          if (!blocked && (kind == 'video') != (action == 'primary')) continue;
          testWidgets(
            'D4 Detail ${platform.name} ${style.name} $kind $action',
            (tester) async {
              final previousPlatform = debugDefaultTargetPlatformOverride;
              try {
                debugDefaultTargetPlatformOverride = platform;
                SharedPreferences.setMockInitialValues({});
                tester.view.physicalSize = const Size(390, 844);
                tester.view.devicePixelRatio = 1;
                await tester.binding.setSurfaceSize(const Size(390, 844));
                final observer = _RouteObserver();
                await pumpReaderWidget(
                  tester,
                  MaterialApp(
                    theme: ThemeData(
                      extensions: [AppStyleTokens.forStyle(style)],
                    ),
                    navigatorObservers: [observer],
                    home: DetailPage(
                      item: _item(kind),
                      readerStore: MemoryReaderStore(),
                      chapterCache: MemoryChapterCache(),
                      detailLoader: (id, {String tab = '小说'}) async => {},
                      directoryLoader: (id, {String tab = '小说'}) async => [
                        _chapters,
                      ],
                      seriesLoader: (_) async => SeriesDetail.empty,
                      extrasLoader: (_) async => const DetailExtras(),
                    ),
                  ),
                );
                await pumpReaderAndSettle(tester);
                expect(tester.takeException(), isNull);
                expect(observer.pushes, 1);
                final context = tester.element(find.byType(DetailPage));
                expect(MediaQuery.sizeOf(context).width, 390);
                var target = find.byKey(const Key('detail_read_button'));
                if (action == 'episode') {
                  if (style != AppThemeStyle.archive) {
                    target = find.byKey(
                      const ValueKey('detail_preview_chapter_second'),
                    );
                    await tester.ensureVisible(target);
                    await pumpReaderAndSettle(tester);
                  } else {
                    await _revealSecondChapter(tester);
                    target = find.byKey(
                      const ValueKey('detail-directory-entry-1'),
                    );
                  }
                }
                expect(target.hitTestable(), findsOneWidget);
                await tester.tap(target);
                await tester.idle();
                expect(tester.takeException(), isNull);
                if (blocked) {
                  // Inspect intent before a pump could mount the native player.
                  expect(
                    observer.pushes,
                    1,
                    reason: 'D4 Linux must reject playback before navigation',
                  );
                  await tester.pump(const Duration(milliseconds: 200));
                  expect(find.byType(DetailPage), findsOneWidget);
                  expect(
                    find.descendant(
                      of: find.byType(SnackBar),
                      matching: find.text('当前平台暂不支持视频播放'),
                    ),
                    findsOneWidget,
                  );
                  expect(tester.takeException(), isNull);
                } else {
                  expect(observer.pushes, 2);
                  final page =
                      (observer.lastRoute! as MaterialPageRoute).builder(
                            context,
                          )
                          as PlayerPage;
                  expect(page.kind, kind);
                  expect(page.startIndex, action == 'episode' ? 1 : 0);
                }
              } finally {
                await pumpReaderWidget(tester, const SizedBox.shrink());
                debugDefaultTargetPlatformOverride = previousPlatform;
                tester.view.resetPhysicalSize();
                tester.view.resetDevicePixelRatio();
                await tester.binding.setSurfaceSize(null);
              }
            },
          );
        }
      }
    }
  }

  for (final savedKind in ['video', 'manju']) {
    testWidgets(
      'manju detail resumes $savedKind history through the video API',
      (tester) async {
        final observer = _RouteObserver();
        final requests = <String>[];
        final store = MemoryReaderStore(
          entry: {
            'id': 'series',
            'kind': savedKind,
            'episodeId': 'second',
            'episode': 0,
            'position': 37.0,
          },
        );
        await pumpReaderWidget(
          tester,
          MaterialApp(
            navigatorObservers: [observer],
            home: DetailPage(
              item: MediaItem(
                id: 'episode',
                seriesId: 'series',
                title: '测试漫剧',
                cover: '',
                author: '',
                badge: '',
                ep: '2',
                kind: 'manju',
              ),
              readerStore: store,
              detailLoader: (id, {String tab = '小说'}) async {
                requests.add('$tab:$id');
                return {};
              },
              directoryLoader: (id, {String tab = '小说'}) async {
                requests.add('$tab:$id');
                return [_chapters];
              },
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        expect(requests, ['短剧:series', '短剧:series']);
        // 主按钮现在写明要读的集数（`继续观看 · 第2集`）。
        expect(find.textContaining('继续观看'), findsOneWidget);
        final context = tester.element(find.byType(DetailPage));
        await tester.tap(find.byKey(const Key('detail_read_button')));
        await tester.idle();
        final page =
            (observer.lastRoute! as MaterialPageRoute).builder(context)
                as PlayerPage;
        expect(page.kind, 'manju');
        expect(page.bookId, 'series');
        expect(page.startIndex, 1);
        expect(page.historyStore, same(store));
        await pumpReaderWidget(tester, const SizedBox.shrink());
      },
    );
  }

  testWidgets('a long directory error can be scrolled to retry', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var attempts = 0;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          // 目录失败时会去查本地整本缓存；注入空缓存，让这条路径不碰真实存储。
          chapterCache: MemoryChapterCache(),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async {
            if (++attempts == 1) {
              throw StateError(List.filled(60, '目录请求失败，连接中断。').join('\n'));
            }
            return [_chapters];
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('重试'));
    await pumpReaderAndSettle(tester);
    expect(find.text('重试').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('重试'));
    await tester.tap(find.text('重试'));
    await pumpReaderAndSettle(tester);
    expect(find.text('第一章'), findsOneWidget);
    expect(attempts, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('selecting a chapter supersedes a pending continue action', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = _PendingHistory();
    final observer = _RouteObserver();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        navigatorObservers: [observer],
        home: DetailPage(
          item: _book,
          readerStore: store,
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    await _expectSelectionWins(tester, observer, store, 'book');
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('a failed directory stays retryable when metadata succeeds', (
    tester,
  ) async {
    var attempts = 0;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          // 目录失败时会去查本地整本缓存；注入空缓存，让这条路径不碰真实存储。
          chapterCache: MemoryChapterCache(),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async {
            if (++attempts == 1) throw StateError('directory unavailable');
            return [_chapters];
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('暂无目录'), findsNothing);
    // The bottom glass dock overlays the viewport bottom; scroll to the end so
    // the retry clears it before tapping.
    for (var i = 0; i < 3; i++) {
      await tester.drag(
        find.byKey(const Key('detail_scroll')),
        const Offset(0, -200),
      );
      await tester.pump();
    }
    await tester.tap(find.text('重试'));
    await pumpReaderAndSettle(tester);
    expect(find.text('第一章'), findsOneWidget);
    expect(find.byKey(const Key('detail_read_button')), findsOneWidget);
    expect(attempts, 2);
  });

  testWidgets('目录失败但本地有整本缓存时，下载弹层给出离线缓存', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final cache = MemoryChapterCache();
    await cache.saveBook(
      CachedBook(id: 'book', title: '测试书', chapters: _chapters),
    );
    await cache.write(
      bookId: 'book',
      chapterId: 'first',
      title: '第一章',
      text: '离线正文',
    );
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          chapterCache: cache,
          readerStore: MemoryReaderStore(),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async =>
              throw StateError('directory unavailable'),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.text('重试'), findsOneWidget);
    // 改版后不再有额外的「从缓存阅读」按钮：它收进底栏「下载」弹层。
    expect(find.text('从缓存阅读'), findsNothing);
    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await pumpReaderAndSettle(tester);
    expect(find.byKey(const Key('detail_download_sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('detail_download_cached')));
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderPage, skipOffstage: false), findsOneWidget);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('目录失败且本地没有缓存时，只留重试', (tester) async {
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          chapterCache: MemoryChapterCache(),
          readerStore: MemoryReaderStore(),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async =>
              throw StateError('directory unavailable'),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('从缓存阅读'), findsNothing);
    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await pumpReaderAndSettle(tester);
    expect(find.text('暂无本地缓存'), findsOneWidget);
  });

  testWidgets('离线时目录还没回来就先给出「从缓存阅读」', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final cache = MemoryChapterCache();
    await cache.saveBook(
      CachedBook(id: 'book', title: '测试书', chapters: _chapters),
    );
    await cache.write(
      bookId: 'book',
      chapterId: 'first',
      title: '第一章',
      text: '离线正文',
    );
    // 目录请求悬着不返回：弱网下页面停在 loading，错误卡片根本不会出现。
    final pending = Completer<List<List<Chapter>>>();
    addTearDown(() {
      if (!pending.isCompleted) pending.complete(const []);
    });
    final observer = _RouteObserver();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        navigatorObservers: [observer],
        home: DetailPage(
          item: _book,
          chapterCache: cache,
          readerStore: MemoryReaderStore(),
          connectivity: () async => (online: false, metered: false),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) => pending.future,
        ),
      ),
    );
    // loading 期间 spinner 一直在动，pumpAndSettle 会超时，只能手动 pump。
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(find.text('正在加载书籍与目录'), findsOneWidget);
    expect(find.text('从缓存阅读'), findsNothing);
    // 加载中底栏仍在：下载弹层里的离线缓存就是原来的入口。
    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('detail_download_cached')));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    final context = tester.element(find.byType(DetailPage));
    expect(
      (observer.lastRoute! as MaterialPageRoute).builder(context),
      isA<ReaderPage>(),
    );
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('详情部分失败时，下拉期间点击旧重试不会清空目录或重新请求', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final pending = Completer<void>();
    var calls = 0;
    var directories = 0;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          readerStore: MemoryReaderStore(),
          detailLoader: (id, {String tab = '小说'}) async {
            if (++calls == 1) throw StateError('missing metadata');
            await pending.future;
            return {};
          },
          directoryLoader: (id, {String tab = '小说'}) async {
            directories++;
            return [_chapters];
          },
          extrasLoader: (_) async => const DetailExtras(),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    final retry = find.text('重试');
    await tester.ensureVisible(retry);
    final refresh = tester
        .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
        .show();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(calls, 2);
    await tester.tap(retry);
    await tester.pump();
    expect(calls, 2);
    expect(directories, 2);
    expect(find.text('第一章'), findsOneWidget);
    pending.complete();
    await pumpReaderAndSettle(tester);
    await refresh;
    expect(retry, findsNothing);
    expect(find.text('第一章'), findsOneWidget);
  });

  testWidgets('metadata failure keeps the directory usable', (tester) async {
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          detailLoader: (id, {String tab = '小说'}) async =>
              throw StateError('missing metadata'),
          directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.text('第一章'), findsOneWidget);
    expect(find.byKey(const Key('detail_read_button')), findsOneWidget);
    // 简介自己失败、目录仍在：简介区给出自己的内联重试，不再整页静默。
    expect(find.text('重试'), findsOneWidget);
  });

  for (final listen in [false, true]) {
    testWidgets(
      'book resumes the latest ${listen ? 'reading' : 'listening'} location',
      (tester) async {
        final observer = _RouteObserver();
        SharedPreferences.setMockInitialValues({});
        final store = _PairedHistory(listen);
        await pumpReaderWidget(
          tester,
          MaterialApp(
            navigatorObservers: [observer],
            home: DetailPage(
              item: _book,
              readerStore: store,
              detailLoader: (id, {String tab = '小说'}) async => {},
              directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        final context = tester.element(find.byType(DetailPage));
        await tester.tap(
          find.byKey(Key(listen ? 'detail_action_听书' : 'detail_read_button')),
        );
        await tester.idle();
        final page = (observer.lastRoute! as MaterialPageRoute).builder(
          context,
        );
        if (listen) {
          expect((page as AudioPage).startIndex, 0);
          expect(page.startFraction, 0.5);
        } else {
          expect((page as ReaderPage).startIndex, 1);
        }
        await pumpReaderWidget(tester, const SizedBox.shrink());
      },
    );
  }

  testWidgets('continue follows the saved chapter ID', (tester) async {
    final observer = _RouteObserver();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: DetailPage(
          item: _book,
          readerStore: MemoryReaderStore(
            entry: {'id': 'book', 'chapterId': 'second', 'episode': 0},
          ),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(DetailPage));
    await tester.tap(find.byKey(const Key('detail_read_button')));
    final page = (observer.lastRoute! as MaterialPageRoute).builder(context);
    expect(page, isA<ReaderPage>());
    expect((page as ReaderPage).startIndex, 1);
    // Inspect the navigation result before mounting the network-backed reader.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a book resumes listening from the audio-scoped record', (
    tester,
  ) async {
    final observer = _RouteObserver();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: DetailPage(
          item: _book,
          readerStore: _HistoryById({
            'book': {'id': 'book', 'kind': 'book', 'chapterId': 'first'},
            'audio:book': {
              'id': 'audio:book',
              'kind': 'audio',
              'chapterId': 'second',
              'episode': 0,
              'position': 240.0,
            },
          }),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(DetailPage));
    await tester.tap(find.byKey(const Key('detail_action_听书')));
    await tester.idle();
    final page = (observer.lastRoute! as MaterialPageRoute).builder(context);
    expect(page, isA<AudioPage>());
    expect((page as AudioPage).startIndex, 1);
    // Inspect the navigation result before mounting the audio player.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final media in [
    (kind: 'audio', tab: '听书', action: '开始收听'),
    (kind: 'manga', tab: '漫画', action: '开始阅读'),
  ]) {
    testWidgets(
      '${media.kind} opens its native page with the selected chapter',
      (tester) async {
        final observer = _RouteObserver();
        final tabs = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [observer],
            home: DetailPage(
              item: _item(media.kind),
              detailLoader: (id, {String tab = '小说'}) async {
                tabs.add(tab);
                throw StateError('optional metadata unavailable');
              },
              directoryLoader: (id, {String tab = '小说'}) async {
                tabs.add(tab);
                return [_chapters];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tabs, [media.tab, media.tab]);
        expect(find.text(media.action), findsOneWidget);
        final context = tester.element(find.byType(DetailPage));
        await _revealSecondChapter(tester);
        await tester.tap(find.text('第二章'));
        final page = (observer.lastRoute! as MaterialPageRoute).builder(
          context,
        );
        _expectChapterPage(page, media.kind, 1);
        if (page is AudioPage) {
          expect(page.resumeSession, isFalse);
          expect(page.resumePausedSession, isFalse);
        }
        await pumpReaderWidget(tester, const SizedBox.shrink());
      },
    );

    for (final savedKind in [media.kind, 'book']) {
      testWidgets(
        '${media.kind} checks the saved $savedKind kind before resuming',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final observer = _RouteObserver();
          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [observer],
              home: DetailPage(
                item: _item(media.kind),
                readerStore: _HistoryById({
                  'book': {
                    'id': 'book',
                    'kind': savedKind,
                    'chapterId': 'second',
                    'episode': 0,
                    'position': 240.0,
                  },
                }),
                detailLoader: (id, {String tab = '小说'}) async => {},
                directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
              ),
            ),
          );
          await tester.pumpAndSettle();
          final context = tester.element(find.byType(DetailPage));
          await tester.tap(find.byKey(const Key('detail_read_button')));
          await tester.idle();
          final page = (observer.lastRoute! as MaterialPageRoute).builder(
            context,
          );
          _expectChapterPage(page, media.kind, savedKind == media.kind ? 1 : 0);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets(
      '${media.kind} ignores a resume read after explicit selection',
      (tester) async {
        final store = _PendingHistory();
        final observer = _RouteObserver();
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [observer],
            home: DetailPage(
              item: _item(media.kind),
              readerStore: store,
              detailLoader: (id, {String tab = '小说'}) async => {},
              directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _expectSelectionWins(tester, observer, store, media.kind);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('the download sheet caches the whole book', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final cache = MemoryChapterCache(chapterCapacity: 1);
    final fetched = <String>[];
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
          readerStore: MemoryReaderStore(),
          chapterCache: cache,
          chapterLoader: (chapter) async {
            fetched.add(chapter.itemId);
            return ChapterContent.fromPlainText(
              '正文${chapter.itemId}',
              illustrationsChecked: true,
            ).toCacheText();
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const Key('detail_download_all')));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
    await pumpReaderAndSettle(tester);
    expect(fetched, ['first', 'second']);
    expect(await cache.cachedChapterIds('book'), {'first', 'second'});
    // A download is pinned: the cache's one-chapter automatic budget neither
    // truncates nor evicts it.
    expect(cache.pinned['book'], {'first', 'second'});
    expect(find.textContaining('缓存完成'), findsOneWidget);
    // The progress readout leaves the header once the batch ends.
    expect(find.byKey(const Key('detail_download_progress')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a running download stops it', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final cache = MemoryChapterCache();
    final pending = Completer<String>();
    final fetched = <String>[];
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
          readerStore: MemoryReaderStore(),
          chapterCache: cache,
          chapterLoader: (chapter) {
            fetched.add(chapter.itemId);
            return pending.future;
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const Key('detail_download_all')));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
    await tester.pump();
    await tester.pump();
    // A progress readout replaces the static icon while the batch runs.
    expect(find.byKey(const Key('detail_download_progress')), findsOneWidget);
    // 再次点「下载」打开弹层，整本下载在运行中直接停止，不弹确认弹窗。
    await tester.tap(find.byKey(const Key('detail_action_下载')));
    await pumpReaderAndSettle(tester);
    expect(find.text('下载中 0/2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('detail_download_all')));
    await tester.pump();
    expect(
      find.byKey(const Key('detail_download_confirm_dialog')),
      findsNothing,
    );
    pending.complete('不应在停止后保存的正文');
    await pumpReaderAndSettle(tester);
    expect(await cache.cachedChapterIds('book'), isEmpty);
    expect(find.textContaining('已停止缓存'), findsOneWidget);
    expect(find.byKey(const Key('detail_download_progress')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('autoOpenReader opens the reader directly for books', (
    tester,
  ) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final observer = _RouteObserver();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        navigatorObservers: [observer],
        home: DetailPage(
          item: _book,
          autoOpenReader: true,
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
          readerStore: MemoryReaderStore(),
          // The auto-opened reader mounts for real: a memory cache keeps
          // its chapter load off Hive (uninitialized in tests).
          chapterCache: MemoryChapterCache(),
        ),
      ),
    );
    // Flush the detail load + the auto-open replacement. Each pump advances
    // the fake clock so the replacement route's transition finishes; the
    // reader's own chapter load fails into its error view (live API here).
    for (
      var i = 0;
      i < 20 && find.byType(DetailPage).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.idle();
    }
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.byType(DetailPage), findsNothing);
    final context = tester.element(find.byType(ReaderPage));
    final page =
        (observer.lastRoute! as MaterialPageRoute).builder(context)
            as ReaderPage;
    expect(page.bookId, 'book');
    expect(page.startIndex, 0);
    expect(page.chapters.length, 2);
  });

  testWidgets('autoOpenReader stays on detail for audio and empty catalogues', (
    tester,
  ) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _item('audio'),
          autoOpenReader: true,
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [_chapters],
          readerStore: MemoryReaderStore(),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.byType(DetailPage), findsOneWidget);
    expect(find.byType(AudioPage), findsNothing);
    expect(find.byType(ReaderPage), findsNothing);

    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: DetailPage(
          item: _book,
          autoOpenReader: true,
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async =>
              const <List<Chapter>>[],
          readerStore: MemoryReaderStore(),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(find.byType(DetailPage), findsOneWidget);
    expect(find.byType(ReaderPage), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _flushGappedVideo(WidgetTester tester) async {
  for (var step = 0; step < 10; step++) {
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

final _book = MediaItem(
  id: 'book',
  title: '测试书',
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: 'book',
);
final _chapters = <Chapter>[
  Chapter(itemId: 'first', title: '第一章', volumeName: ''),
  Chapter(itemId: 'second', title: '第二章', volumeName: ''),
];

MediaItem _item(String kind) => MediaItem(
  id: 'book',
  title: '测试作品',
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: kind,
);

class _RouteObserver extends NavigatorObserver {
  Route<dynamic>? lastRoute;
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
    lastRoute = route;
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    // pushReplacement (direct reader) swaps the route without a push.
    if (newRoute != null) lastRoute = newRoute;
  }
}

class _HistoryById extends MemoryReaderStore {
  _HistoryById(this.entries);
  final Map<String, Map<String, dynamic>> entries;

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async => entries[id];
}

class _PairedHistory extends MemoryReaderStore {
  _PairedHistory(this.readLast);
  final bool readLast;
  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async => switch (id) {
    'book' => {
      'kind': 'book',
      'id': id,
      'chapterId': 'first',
      'episode': 0,
      'chapterCount': 2,
      'progress': 0.25,
      'time': readLast ? 30 : 10,
    },
    'audio:book' => {
      'kind': 'audio',
      'id': id,
      'chapterId': 'second',
      'episode': 1,
      'position': 30.0,
      'duration': 120.0,
      'time': 20,
    },
    _ => null,
  };
}

class _PendingHistory extends MemoryReaderStore {
  final pending = Completer<Map<String, dynamic>?>();
  final reads = <String>[];

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) {
    reads.add(id);
    return pending.future;
  }
}

void _expectChapterPage(Widget page, String kind, int index) {
  final (actualKind, bookId, startIndex, chapters) = switch (page) {
    ReaderPage() => ('book', page.bookId, page.startIndex, page.chapters),
    AudioPage() => ('audio', page.bookId, page.startIndex, page.chapters),
    ComicReaderPage() => ('manga', page.bookId, page.startIndex, page.chapters),
    _ => fail('Unexpected chapter page ${page.runtimeType}'),
  };
  expect(actualKind, kind);
  expect(bookId, 'book');
  expect(startIndex, index);
  expect(chapters[startIndex].itemId, _chapters[index].itemId);
}

Future<void> _expectSelectionWins(
  WidgetTester tester,
  _RouteObserver observer,
  _PendingHistory store,
  String kind,
) async {
  await _revealSecondChapter(tester);
  final context = tester.element(find.byType(DetailPage));
  // Ignore the history refresh triggered by loading the directory.
  final beforeTap = store.reads.length;
  await tester.tap(find.byKey(const Key('detail_read_button')));
  await tester.idle();
  final key = kind == 'book' ? 'book' : '$kind:book';
  expect(store.reads.skip(beforeTap), contains(key));
  expect(observer.pushes, 1);

  await tester.tap(find.text('第二章'));
  final selected = observer.lastRoute! as MaterialPageRoute;
  expect(observer.pushes, 2);
  _expectChapterPage(selected.builder(context), kind, 1);

  store.pending.complete({'kind': kind, 'chapterId': 'first', 'episode': 0});
  await tester.idle();
  expect(observer.pushes, 2);
  expect(observer.lastRoute, same(selected));
  expect(selected.isCurrent, isTrue);
  _expectChapterPage(selected.builder(context), kind, 1);
}

Future<void> _revealSecondChapter(WidgetTester tester) async {
  // The ported page lists the whole catalogue inline; entry 1 is 第二章 because
  // this fixture has no volume names.
  final row = find.byKey(
    const ValueKey('detail-directory-entry-1'),
    skipOffstage: false,
  );
  await tester.ensureVisible(row);
  await tester.pump();
  // ensureVisible parks the row under the frosted header; drag it back down.
  if (tester.getCenter(row).dy < 130) {
    await tester.drag(
      find.byKey(const Key('detail_scroll')),
      const Offset(0, 160),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}
