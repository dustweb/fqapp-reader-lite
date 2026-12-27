import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' as foundation;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/comic_reader_page.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/pages/plugin_novel_pages.dart';
import 'package:fqapp/services/audio_history.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/media_history_store.dart';
import 'package:fqapp/services/player_history.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/services/plugin_media.dart';
import 'package:fqapp/services/plugin_media_router.dart';
import 'package:fqapp/services/reader_history.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';
import 'support/controlled_player.dart';

class _Routes extends NavigatorObserver {
  MaterialPageRoute? page;
  @override
  void didPush(Route route, Route? previousRoute) {
    if (previousRoute != null && route is MaterialPageRoute) page = route;
  }

  Widget take(BuildContext context) {
    final current = page!;
    final widget = current.builder(context);
    navigator!.removeRoute(current);
    page = null;
    return widget;
  }
}

const _item = PluginDiscoverItem(
  bookId: 'original-book',
  title: '示例',
  author: '',
  category: '',
  intro: '',
  latestChapter: '',
  status: '',
  tags: [],
);
final _chapters = [
  for (final id in ['first', 'second'])
    PluginChapterItem.fromJson({'chapterId': id, 'title': id}),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = PluginManager.instance;
  final store = LibraryStore.instance;
  late Directory dir;
  late InstalledPlugin plugin;
  late InstalledPlugin legacy;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('plugin-media-history-');
    Hive.init(dir.path);
    SharedPreferences.setMockInitialValues({
      'fq_installed_plugins_v1': jsonEncode([
        for (final id in ['demo', 'legacy'])
          InstalledPlugin(
            id: id,
            name: id,
            version: '1',
            author: '',
            description: '',
            zipPath: '',
            capabilities: [
              'detail',
              'drama',
              'discover',
              if (id == 'demo') ...[
                'media',
                'chapters',
                'comic',
                'audio',
                'motion_comic',
              ],
            ],
            httpHosts: [],
            signedRequestHosts: [],
            trustLevel: 'unsigned',
            enabled: true,
          ).toJson(),
      ]),
    });
    manager.resetForTest();
    await manager.init();
    plugin = manager.plugins.first;
    legacy = manager.plugins.last;
    await store.init();
  });
  tearDown(() async {
    manager.resetForTest();
    await Hive.close();
    await dir.delete(recursive: true);
  });
  test(
    'long opaque IDs stay on the local shelf and do not break other backups',
    () async {
      final shelf = ShelfStore.instance;
      final raw = 'https://example.test/${'x' * 600}';
      final item = _item
          .toMediaItem(kind: 'manga', source: plugin.id)
          .copyWith(id: raw);
      final media = PluginMedia(plugin, raw, 'comic');
      final chapter = media.catalogue(_chapters).last;
      await shelf.init();
      await shelf.add(item);
      await ReaderHistory(scopedHistoryStore(store, 'manga')).save({
        'id': media.bookId,
        'kind': 'manga',
        'chapterId': chapter.itemId,
        ...media.historyFields(chapter.itemId),
      }, createHistory: true);
      await Hive.close();
      await store.init();
      await shelf.init();
      expect(shelf.contains('manga', raw, source: plugin.id), isTrue);
      expect(shelf.recordOf(item)?.item.id, raw);
      expect(await media.savedChapter(), 'second');
      final backup = LibraryBackup.capture(
        shelf: shelf.records(),
        history: store.historySnapshot(),
        watched: const {},
      );
      expect(backup.excludedLocalRecords, 2);
    },
  );
  for (final channel in ['audio', 'comic', 'drama', 'motion_comic']) {
    test(
      'reopening $channel after storage restart keeps original IDs and selects the saved chapter',
      () async {
        final media = PluginMedia(plugin, _item.bookId, channel);
        final chapters = media.catalogue(_chapters);
        final kind = pluginChannelToKind(channel);
        final entry = {
          'id': media.bookId,
          'kind': kind,
          'chapterId': chapters.last.itemId,
          'title': '示例',
          'time': 1,
          'position': 14,
          ...media.historyFields(chapters.last.itemId),
        };
        if (kind == 'audio') {
          await AudioHistory(store).save(entry);
        } else if (kind == 'manga') {
          await ReaderHistory(
            scopedHistoryStore(store, kind),
          ).save(entry, createHistory: true);
        } else {
          await PlayerHistory(store).save(entry);
        }
        await Hive.close();
        await store.init();
        final saved = store.historySnapshot().single;
        expect(historyContentId(saved), _item.bookId);
        expect(historySource(saved), plugin.id);
        expect(saved['pluginChannel'], channel);
        expect(saved['pluginChapterId'], 'second');
        expect(saved['id'], contains('plugin:'));
        final reopened = PluginMedia(plugin, historyContentId(saved), channel);
        final reordered = reopened.catalogue(_chapters.reversed.toList());
        expect(await reopened.savedChapter(), 'second');
        expect(reopened.selection(reordered, await reopened.savedChapter()), 0);
        final backup = LibraryBackup.capture(
          shelf: const [],
          history: [saved],
          watched: {
            if (kind == 'video') media.bookId: {chapters.last.itemId: 1},
          },
        );
        final restored = LibraryBackup.decode(backup.encode());
        expect(historyStatisticsId(saved), saved['id']);
        await store.clearHistory();
        await store.mergeBackup(
          history: restored.history,
          watched: restored.watched,
        );
        expect(await reopened.savedChapter(), 'second');
        expect((await store.historyEntry(saved['id']))?['position'], 14);
        final other = PluginMedia(legacy, _item.bookId, channel)
          ..catalogue(_chapters);
        expect(await other.savedChapter(), isNull);
      },
    );
  }

  testWidgets(
    'plugin cards route the original comic ID, use default voices and preserve explicit selection',
    (tester) async {
      DramaFeaturePreferences.instance.load(
        await SharedPreferences.getInstance(),
      );
      final routes = _Routes();
      await tester.pumpWidget(
        MaterialApp(navigatorObservers: [routes], home: const Scaffold()),
      );
      final context = tester.element(find.byType(Scaffold));
      Future<Widget> open(String channel, {String? selected}) async {
        unawaited(
          openPluginMediaCard(
            context,
            plugin: plugin,
            item: _item,
            channelId: channel,
            directory: _chapters,
            selectedChapterId: selected,
          ),
        );
        await tester.idle();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.idle();
        return routes.take(context);
      }

      final comic = await open('comic') as ComicReaderPage;
      expect(comic.shelfItem!.id, _item.bookId);
      expect(comic.shelfItem!.source, plugin.id);
      expect(comic.pluginMedia, isNotNull);
      unawaited(openBookDetail(context, comic.shelfItem!));
      await tester.idle();
      final detail = routes.take(context) as PluginNovelDetailPage;
      expect(detail.bookId, _item.bookId);
      expect(detail.channelId, 'comic');
      final audio = await open('audio') as AudioPage;
      expect(await audio.voicesLoader!(), isEmpty);
      expect(audio.resumeSession, isTrue);
      final video = await open('drama', selected: 'second') as PlayerPage;
      expect(video.startIndex, 1);
      final media = video.pluginMedia!;
      await tester.runAsync(
        () => PlayerHistory(store).save({
          'id': media.bookId,
          'kind': 'video',
          'chapterId': video.eps.last.itemId,
          ...media.historyFields(video.eps.last.itemId),
        }),
      );
      expect((await open('drama') as PlayerPage).startIndex, 1);
      expect(
        (await open('drama', selected: 'first') as PlayerPage).startIndex,
        0,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(foundation.TargetPlatform.windows),
  );
  for (final channel in ['drama', 'short_drama', 'motion_comic']) {
    testWidgets('Android Lite 旧插件 $channel 页面在横屏下也不会加载剧集', (tester) async {
      DramaFeaturePreferences.instance.load(
        await SharedPreferences.getInstance(),
      );
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      // The Lite router blocks drama. Exercise the shared player in isolation.
      final kind = pluginChannelToKind(channel);
      final media = PluginMedia(
        plugin,
        _item.bookId,
        kindToPluginChannel(kind),
      );
      final episodes = media.catalogue(_chapters);
      final requests = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerPage(
            bookId: media.bookId,
            kind: kind,
            title: _item.title,
            eps: episodes,
            pluginMedia: media,
            startIndex: media.selection(episodes, 'first'),
            historyStore: ControlledReaderStore(),
            playerFactory: ControlledNativePlayer.new,
            contentLoader: (chapter) async {
              requests.add(chapter.itemId);
              return {'video_url': 'https://example.invalid/episode.mp4'};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(DramaFeaturePreferences.hiddenReason), findsOneWidget);
      expect(find.byType(VideoPlayerChrome), findsNothing);
      await tester.dragFrom(const Offset(260, 240), const Offset(0, -290));
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      expect(find.byType(VideoPlayerChrome), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'legacy media cards still open details but never enter an unsupported player',
    (tester) async {
      DramaFeaturePreferences.instance.load(
        await SharedPreferences.getInstance(),
      );
      final routes = _Routes();
      await tester.pumpWidget(
        MaterialApp(navigatorObservers: [routes], home: const Scaffold()),
      );
      final context = tester.element(find.byType(Scaffold));
      unawaited(
        openPluginMediaCard(
          context,
          plugin: legacy,
          item: _item,
          channelId: 'drama',
        ),
      );
      expect(routes.take(context), isA<PluginNovelDetailPage>());
      await openPluginMediaCard(
        context,
        plugin: legacy,
        item: _item,
        channelId: 'drama',
        directory: _chapters,
      );
      expect(routes.page, isNull);
      await tester.pump();
      expect(find.textContaining('暂不支持'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(foundation.TargetPlatform.windows),
  );
  testWidgets(
    'Android Lite blocks comic and drama routes and plays the selected audio chapter',
    (tester) async {
      DramaFeaturePreferences.instance.load(
        await SharedPreferences.getInstance(),
      );
      final routes = _Routes();
      await tester.pumpWidget(
        MaterialApp(navigatorObservers: [routes], home: const Scaffold()),
      );
      for (final channel in [
        'comic',
        'drama',
        'short_drama',
        'motion_comic',
        'audio',
      ]) {
        unawaited(
          openPluginMediaCard(
            tester.element(find.byType(Scaffold)),
            plugin: plugin,
            item: _item,
            channelId: channel,
            directory: _chapters,
            selectedChapterId: 'second',
          ),
        );
        await tester.idle();
        if (channel != 'audio') {
          expect(routes.page, isNull, reason: channel);
          continue;
        }
        final audio =
            routes.take(tester.element(find.byType(Scaffold))) as AudioPage;
        expect(audio.startIndex, 1);
        expect(audio.resumeSession, isFalse);
        expect(await audio.voicesLoader!(), isEmpty);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(foundation.TargetPlatform.android),
  );
  testWidgets(
    'plugin listening offers a shelf action without native downloads or comments',
    (tester) async {
      final media = PluginMedia(plugin, _item.bookId, 'audio');
      final chapters = media.catalogue(_chapters);
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: AudioPage(
            pluginMedia: media,
            bookId: media.bookId,
            title: '示例',
            chapters: chapters,
            historyStore: ControlledReaderStore(),
            voicesLoader: () async => const [],
            playerFactory: () => ControlledNativePlayer(),
            sourceLoader: (id, {toneId}) async => throw StateError('offline'),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('audio_shelf')), findsOneWidget);
      expect(find.byKey(const ValueKey('audio_download')), findsNothing);
      expect(find.byKey(const ValueKey('audio_chapter_comment')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
  testWidgets(
    'plugin comic omits native downloads even when chapter loading fails',
    (tester) async {
      final media = PluginMedia(plugin, _item.bookId, 'comic');
      await tester.pumpWidget(
        MaterialApp(
          home: ComicReaderPage(
            pluginMedia: media,
            bookId: media.bookId,
            title: '示例',
            chapters: media.catalogue(_chapters),
            startIndex: 0,
            readerStore: ControlledReaderStore(),
            chapterLoader: (_) async => throw StateError('offline'),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const Key('comic_reader_shelf_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('comic_reader_download_button')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
