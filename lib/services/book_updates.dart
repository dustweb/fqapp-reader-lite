import '../models/book_detail.dart';
import '../models/media_item.dart';
import 'api_client.dart';
import 'plugin_manager.dart';

typedef BookDirectoryLoader = Future<List<Chapter>> Function(String bookId);
typedef BookChapterCountLoader = Future<int> Function(String bookId);

Future<List<Chapter>> loadBookDirectory(
  String bookId, {
  String source = 'fanqie',
}) async {
  if (!PluginManager.instance.usesCore(source)) {
    final plugin = PluginManager.instance.resolvePluginForItemSource(source);
    if (plugin == null || !plugin.supportsChapters) {
      throw StateError('原书源不可用或不支持目录，请检查插件');
    }
    final list = await PluginManager.instance.chapters(plugin, bookId);
    return list
        .map(
          (c) => Chapter(
            itemId: c.chapterId,
            title: c.title,
            volumeName: c.volume,
          ),
        )
        .toList(growable: false);
  }
  return (await ApiClient.instance.directoryChapters(
    bookId,
  )).expand((volume) => volume).toList(growable: false);
}

Future<int> loadBookChapterCount(
  String bookId, {
  String source = 'fanqie',
}) async {
  if (!PluginManager.instance.usesCore(source)) {
    final plugin = PluginManager.instance.resolvePluginForItemSource(source);
    if (plugin == null || !plugin.supportsDetail) return 0;
    final detail = await PluginManager.instance.detail(plugin, bookId);
    return detail.chapterCount;
  }
  return BookDetail.fromPayload(
    await ApiClient.instance.detail(bookId),
  ).serialCount;
}
