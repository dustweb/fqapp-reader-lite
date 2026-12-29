import 'package:material_ui/material_ui.dart';

import '../models/plugin_media_identity.dart';
import '../models/media_item.dart';
import '../pages/audio_page.dart';
import '../pages/comic_reader_page.dart';
import '../pages/player_page.dart';
import '../pages/plugin_novel_pages.dart';
import 'plugin_media.dart';
import 'drama_feature_preferences.dart';
import 'plugin_manager.dart';

/// 插件的混合结果没有 kind。分类常是题材，媒介类型可能在任意一个标签中。
bool allowsPluginMedia(String category, List<String> tags) =>
    DramaFeaturePreferences.allowsLabel(category) &&
    tags.every(DramaFeaturePreferences.allowsLabel);

List<PluginDiscoverItem> visiblePluginItems(List<PluginDiscoverItem> items) {
  if (DramaFeaturePreferences.visible) return items;
  return items
      .where((item) => allowsPluginMedia(item.category, item.tags))
      .toList(growable: false);
}

List<PluginRankItem> visiblePluginRanks(List<PluginRankItem> items) {
  if (DramaFeaturePreferences.visible) return items;
  return items
      .where((item) => allowsPluginMedia(item.category, item.tags))
      .toList(growable: false);
}

/// Maps plugin media channel IDs to the app's native [MediaItem.kind] values.
String pluginChannelToKind(String channelId) => switch (channelId) {
  'audio' => 'audio',
  'drama' || 'short_drama' => 'video',
  'motion_comic' => 'manju',
  'comic' => 'manga',
  _ => 'book',
};

/// Maps the app's native [MediaItem.kind] values back to plugin media channels.
String kindToPluginChannel(String kind) => pluginMediaChannels[kind] ?? 'novel';

/// Direct player & detail routing for WASM book source plugin cards:
/// - `audio` -> [AudioPage]
/// - `drama` / `motion_comic` -> [PlayerPage]
/// - `comic` -> [ComicReaderPage]
/// - `novel` (or fallback when media chapters unavailable) -> [PluginNovelDetailPage]
Future<void> openPluginMediaCard(
  BuildContext context, {
  required InstalledPlugin plugin,
  required PluginDiscoverItem item,
  required String channelId,
  List<PluginChapterItem>? directory,
  String? selectedChapterId,
}) async {
  final kind = pluginChannelToKind(channelId);
  bool canOpen() =>
      DramaFeaturePreferences.allowsKind(kind) &&
      allowsPluginMedia(item.category, item.tags);
  if (!canOpen()) return;
  final media = item.toMediaItem(kind: kind, source: plugin.id);

  Future<void> showDetail() async {
    if (!plugin.supportsDetail) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('当前书源「${plugin.name}」未声明「详情」能力')));
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PluginNovelDetailPage(
          plugin: plugin,
          bookId: item.bookId,
          initialTitle: item.title,
          initialItem: item,
          channelId: channelId,
        ),
      ),
    );
  }

  if (kind == 'book') return showDetail();

  final channel = kindToPluginChannel(kind);
  bool available() =>
      plugin.enabled &&
      !plugin.isRevoked &&
      PluginManager.instance.plugins.contains(plugin);
  if (!available() ||
      !plugin.hasCapability('media') ||
      !plugin.hasCapability(channel) ||
      !plugin.supportsChapters) {
    if (available() && directory == null && plugin.supportsDetail) {
      await showDetail();
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('该插件暂不支持此媒体播放或阅读')));
    return;
  }
  final loader = PluginMedia(plugin, item.bookId, channel);
  List<Chapter> chapters = const [];
  if (directory != null) {
    chapters = loader.catalogue(directory);
  } else {
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    navigator.push(route);
    var cancelled = false;
    try {
      final raw = await PluginManager.instance.chapters(plugin, item.bookId);
      chapters = loader.catalogue(raw);
    } catch (_) {
      // Keep the detail fallback below when discovery lacks a catalogue.
    } finally {
      if (navigator.mounted && route.isActive) {
        navigator.removeRoute(route);
      } else {
        cancelled = true;
      }
    }
    if (cancelled) return;
  }
  if (!context.mounted ||
      !canOpen() ||
      !PluginManager.instance.plugins.contains(plugin)) {
    return;
  }
  final saved = selectedChapterId == null && chapters.isNotEmpty
      ? await loader.savedChapter()
      : null;
  if (!context.mounted ||
      !canOpen() ||
      !available() ||
      ModalRoute.isCurrentOf(context) == false) {
    return;
  }
  final chosen = loader.selection(chapters, selectedChapterId ?? saved);
  final start = selectedChapterId == null && chosen < 0 ? 0 : chosen;
  if (start < 0) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('该章节已变更，请刷新目录')));
    return;
  }

  // If no episodes/chapters could be loaded, gracefully degrade to detail page
  // (or show a clear message) instead of crashing or opening an empty player.
  if (chapters.isEmpty) {
    if (directory == null && plugin.supportsDetail) {
      await showDetail();
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('未能从「${plugin.name}」获取到「${item.title}」的播放目录')),
    );
    return;
  }

  final Widget playerPage = switch (kind) {
    'audio' => AudioPage(
      bookId: loader.bookId,
      pluginMedia: loader,
      title: media.title,
      cover: media.cover,
      chapters: chapters,
      startIndex: start,
      resumeSession: selectedChapterId == null,
      voicesLoader: () async => const [],
      sourceLoader: loader.audio,
      directoryLoader: (_) async => chapters,
    ),
    'video' || 'manju' => PlayerPage(
      author: media.author,
      bookId: loader.bookId,
      pluginMedia: loader,
      kind: kind,
      title: media.title,
      cover: media.cover,
      eps: chapters,
      startIndex: start,
      // Generic playback avoids native drama comments and download actions.
      shortSeries: false,
      contentLoader: loader.video,
    ),
    'manga' => ComicReaderPage(
      bookId: loader.bookId,
      pluginMedia: loader,
      title: media.title,
      cover: media.cover,
      chapters: chapters,
      startIndex: start,
      shelfItem: media,
      chapterLoader: loader.images,
    ),
    _ => PluginNovelDetailPage(
      plugin: plugin,
      bookId: item.bookId,
      initialTitle: item.title,
      initialItem: item,
      channelId: channelId,
    ),
  };

  await Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => playerPage),
  );
}
