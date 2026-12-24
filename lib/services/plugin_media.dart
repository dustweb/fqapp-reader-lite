import '../models/plugin_media_identity.dart';
import '../models/chapter_media.dart';
import '../models/media_item.dart';
import 'audio_history.dart';
import 'library_store.dart';
import 'media_history_store.dart';
import 'player_history.dart';
import 'reader_history.dart';
import 'plugin_manager.dart';

/// Local IDs must never collide with native episode downloads or another
/// publisher. Only the plugin receives its original opaque IDs.
class PluginMedia {
  PluginMedia(this.plugin, this.book, this.channel);
  final InstalledPlugin plugin;
  final String book;
  final String channel;
  // Keep persistent keys bounded even for sources that use full URLs as IDs.
  late final String bookId = pluginMediaBookKey(
    plugin.storageNamespaceKey,
    channel,
    book,
  );
  final _ids = <String, String>{};

  List<Chapter> catalogue(List<PluginChapterItem> rows) {
    _ids.clear();
    final chapters = <Chapter>[];
    for (final row in rows) {
      final raw = row.chapterId;
      if (raw.trim().isEmpty) continue;
      final id = pluginMediaChapterKey(bookId, raw);
      if (_ids.containsKey(id)) continue;
      _ids[id] = raw;
      chapters.add(
        Chapter(itemId: id, title: row.title, volumeName: row.volume),
      );
    }
    return chapters;
  }

  int selection(List<Chapter> chapters, String? selected) => selected == null
      ? 0
      : chapters.indexWhere((chapter) => _ids[chapter.itemId] == selected);

  // Keep the storage key and playback chapter hashes local. Shelf/history
  // navigation needs the original IDs to rebind a fresh plugin instance.
  Map<String, dynamic> historyFields(String chapter) => {
    'contentId': book,
    'bookId': book,
    if (channel == 'drama' || channel == 'motion_comic') 'seriesId': book,
    'source': plugin.id,
    'pluginChannel': channel,
    'pluginNamespace': plugin.storageNamespaceKey,
    'pluginChapterId': _ids[chapter],
  };

  Future<String?> savedChapter({ReaderStore? store}) async {
    final base = store ?? LibraryStore.instance;
    try {
      final saved = await switch (channel) {
        'audio' => AudioHistory(base).load(bookId),
        'comic' => ReaderHistory(
          scopedHistoryStore(base, 'manga'),
        ).load(bookId),
        _ => PlayerHistory(base).load(bookId),
      };
      if (saved == null) return null;
      if (saved['source'] != null && saved['source'] != plugin.id) return null;
      if (saved['pluginChannel'] != null && saved['pluginChannel'] != channel) {
        return null;
      }
      final raw = saved['pluginChapterId'];
      if (raw is String) return raw;
      return _ids[saved['chapterId'] ?? saved['episodeId']];
    } catch (_) {
      // History is optional and may still be initializing.
      return null;
    }
  }

  Future<Map<String, dynamic>> _load(String id) async {
    final chapter = _ids[id];
    if (chapter == null) throw StateError('无效的插件章节');
    return PluginManager.instance.media(plugin, book, chapter, channel);
  }

  String checkedUrl(Object? value) {
    final uri = value is String ? Uri.tryParse(value) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.host.isEmpty ||
        uri.port != 443 ||
        uri.hasFragment ||
        !plugin.httpHosts.any((host) => host.toLowerCase() == uri.host)) {
      throw StateError('插件媒体地址不可用');
    }
    return uri.toString();
  }

  Future<Map<String, dynamic>> video(Chapter chapter) async {
    final data = await _load(chapter.itemId);
    return {'video_url': checkedUrl(data['url'])};
  }

  Future<AudioSource> audio(String id, {String? toneId}) async {
    final data = await _load(id);
    return AudioSource(
      itemId: id,
      url: checkedUrl(data['url']),
      toneId: toneId ?? '0',
    );
  }

  Future<List<ComicImage>> images(Chapter chapter) async {
    final images = (await _load(chapter.itemId))['images'];
    if (images is! List || images.isEmpty) throw StateError('本章暂无图片');
    return [for (final url in images) ComicImage(url: checkedUrl(url))];
  }
}
