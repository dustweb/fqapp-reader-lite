import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../services/drama_feature_preferences.dart';
import '../services/home_continue_preferences.dart';
import '../services/legado_book_service.dart';
import '../services/legado_reader_bridge.dart';
import '../services/legado_source_store.dart';
import '../services/library_store.dart';
import '../services/plugin_manager.dart';
import '../services/plugin_media_router.dart';
import '../services/shell_layout.dart';
import '../widgets/desktop_app_frame.dart';
import '../widgets/home/home_reading_row.dart';
import '../widgets/windows_hongguo_home.dart';
import 'cached_book_reader.dart';
import 'detail_page.dart';
import 'home_provider.dart';
import 'legado_book_pages.dart';
import 'plugin_source_pages.dart';
import 'search_page.dart';

class WindowsImmersivePage extends ConsumerStatefulWidget {
  const WindowsImmersivePage({super.key});

  @override
  ConsumerState<WindowsImmersivePage> createState() =>
      _WindowsImmersivePageState();
}

class _WindowsImmersivePageState extends ConsumerState<WindowsImmersivePage> {
  List<Map<String, dynamic>> _history = const [];
  bool _dirty = true;
  bool _visible = false;
  Listenable? _historyChanges;

  void _historyChanged() {
    _dirty = true;
    if (_visible) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    final current = ModalRoute.isCurrentOf(context) ?? true;
    _visible = active && current;
    final store = LibraryStore.instance;
    if (_historyChanges == null && store.isInitialized) {
      _historyChanges = store.historyListenable..addListener(_historyChanged);
      _dirty = true;
    }
  }

  @override
  void dispose() {
    _historyChanges?.removeListener(_historyChanged);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(HomeContinuePreferences.instance.load());
  }

  Future<void> _resume(MediaItem item) async {
    if (await openRecentBook(context, item) || !mounted) return;
    await openBookDetail(context, item, resume: true);
  }

  void _push(Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  Future<List<SourcePoster>> _legadoPosters(LegadoBookSource source) async {
    final service = LegadoBookService.instance;
    final channels = await service.parseExploreChannels(source);
    if (!mounted ||
        channels.isEmpty ||
        LegadoSourceStore.instance.activeSource != source) {
      return [];
    }
    final books = await service.explore(source, channels.first.url);
    return [
      for (final book in books)
        (
          item: LegadoReaderBridge.toShelfMediaItem(source, book),
          open: () => _push(LegadoBookDetailPage(source: source, book: book)),
        ),
    ];
  }

  Future<List<SourcePoster>> _pluginPosters(
    InstalledPlugin plugin,
    bool drama,
  ) async {
    final channel = plugin.hasCapability('home') ? 'recommend' : 'novel';
    final items = await PluginManager.instance.home(plugin, channel: channel);
    return [
      for (final raw in visiblePluginItems(items))
        if (drama ||
            ![
              raw.category,
              ...raw.tags,
            ].any(DramaFeaturePreferences.isDramaLabel))
          (
            item: raw.toMediaItem(source: plugin.id),
            open: () => openPluginMediaCard(
              context,
              plugin: plugin,
              item: raw,
              channelId: 'novel',
            ),
          ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final store = LibraryStore.instance;
    if (_visible && _dirty && store.isInitialized) {
      _history = store.historySnapshot();
      _dirty = false;
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        ShellLayoutStore.instance,
        DramaFeaturePreferences.visibility,
        HomeContinuePreferences.instance.dismissedId,
        PluginManager.instance,
        LegadoSourceStore.instance,
      ]),
      builder: (context, _) {
        final layout = ShellLayoutStore.instance.value;
        final tabs = layout.visibleIds(DramaFeaturePreferences.visible);
        final drama = tabs.contains(ShellTab.drama.id);
        final home = tabs.contains(ShellTab.home.id);
        final legado = LegadoSourceStore.instance.activeSource;
        final plugin = legado == null
            ? PluginManager.instance.activePlugin
            : null;
        final sourceName = legado?.bookSourceName ?? plugin?.name;
        bool supports(SearchCategory category) {
          if (legado != null) {
            return category == SearchCategory.book && legado.supportsExplore;
          }
          if (plugin == null) return true;
          final id = kindToPluginChannel(category.kind!);
          return plugin.supportsHome &&
              kPluginMediaChannels.any(
                (channel) => channel.id == id && channel.isSupportedBy(plugin),
              );
        }

        final categories = [
          SearchCategory.book,
          SearchCategory.audio,
          if (drama) ...[SearchCategory.video, SearchCategory.manju],
          SearchCategory.manga,
        ].where(supports).toList(growable: false);
        final history = _history;
        final entry = history
            .where(
              (e) =>
                  e['kind'] == null ||
                  e['kind'] == 'book' ||
                  e['kind'] == 'audio',
            )
            .firstOrNull;
        final reading = entry == null ? null : ReadingNow.fromHistory(entry);
        final video = drama
            ? history
                  .where((e) => isVideoKind(e['kind'].toString()))
                  .firstOrNull
            : null;
        final recent = <(String, MediaItem)>[
          if (layout.continueReading &&
              reading != null &&
              !HomeContinuePreferences.instance.isDismissed(reading.item))
            (reading.verb, reading.item),
          if (layout.continueReading && video != null)
            ('继续观看', ReadingNow.fromHistory(video).item),
        ];
        return WindowsHongguoHome(
          key: ValueKey((drama, legado, plugin?.id, plugin?.version)),
          sourceName: sourceName,
          loadPosters: legado != null
              ? (legado.supportsExplore ? () => _legadoPosters(legado) : null)
              : plugin != null && plugin.supportsHome
              ? () => _pluginPosters(plugin, drama)
              : null,
          showDrama: drama,
          history: history,
          channels: [for (final c in categories) c.title],
          onChannel: (i) {
            final category = categories[i];
            if (category == SearchCategory.video) {
              desktopTab.value = ShellTab.drama.id;
            } else if (legado != null) {
              openSourceDiscovery(context, rankings: false);
            } else if (plugin != null) {
              _push(
                Scaffold(
                  appBar: AppBar(
                    title: Text('${plugin.name} · ${category.title}'),
                  ),
                  body: PluginSourceHomeBody(
                    plugin: plugin,
                    initialChannelId: kindToPluginChannel(category.kind!),
                    showChannelStrip: false,
                  ),
                ),
              );
            } else if (home) {
              final index = HomeNotifier.tabs.indexOf(category.title);
              ref.read(homeProvider.notifier).selectTab(index);
              desktopTab.value = ShellTab.home.id;
            } else {
              _push(SearchPage(initialCategory: category));
            }
          },
          onSearch: (legado?.supportsSearch ?? plugin?.supportsSearch ?? true)
              ? () => openBookSourceSearch(context)
              : null,
          onRank: legado == null && (plugin?.supportsRankings ?? true)
              ? () => openSourceDiscovery(context, rankings: true)
              : null,
          onCategory:
              (legado?.supportsExplore ?? plugin?.supportsCategories ?? true)
              ? () => openSourceDiscovery(context, rankings: false)
              : null,
          onOpen: (item) => openBookDetail(context, item),
          browseLabel: home ? '浏览综合首页' : '打开书架',
          onBrowseAll: () =>
              desktopTab.value = home ? ShellTab.home.id : ShellTab.shelf.id,
          recent: recent,
          onResume: _resume,
        );
      },
    );
  }
}
