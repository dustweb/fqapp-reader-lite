import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backend_service.dart';
import 'plugin_host_ffi.dart';
import 'plugin_store_client.dart';

class PluginInspection {
  const PluginInspection({
    required this.id,
    required this.name,
    required this.version,
    required this.author,
    required this.description,
    required this.apiVersion,
    required this.capabilities,
    required this.httpHosts,
    required this.signedRequestHosts,
    required this.storage,
    required this.trustLevel,
    required this.wasmSize,
    this.publisher = 'unsigned',
  });

  final String id;
  final String name;
  final String version;
  final String author;
  final String description;
  final String apiVersion;
  final List<String> capabilities;
  final List<String> httpHosts;
  final List<String> signedRequestHosts;
  final bool storage;
  final String trustLevel;
  final int wasmSize;
  final String publisher;

  bool get isOfficial => trustLevel == 'official';
  bool get isUnsignedThirdParty =>
      !isOfficial && (publisher.isEmpty || publisher == 'unsigned');
  bool get usesSignedRequests => signedRequestHosts.isNotEmpty;

  static PluginInspection fromNative(Map<String, dynamic> raw) {
    final manifest = (raw['manifest'] as Map).cast<String, dynamic>();
    final perms = ((manifest['permissions'] as Map?) ?? const {})
        .cast<String, dynamic>();
    List<String> strList(dynamic v) => v is List
        ? v.map((e) => e.toString()).toList(growable: false)
        : const [];
    return PluginInspection(
      id: (manifest['id'] ?? '').toString(),
      name: (manifest['name'] ?? '').toString(),
      version: (manifest['version'] ?? '').toString(),
      author: (manifest['author'] ?? '').toString(),
      description: (manifest['description'] ?? '').toString(),
      apiVersion: (manifest['apiVersion'] ?? '').toString(),
      capabilities: strList(manifest['capabilities']),
      httpHosts: strList(perms['httpHosts']),
      signedRequestHosts: strList(perms['signedRequestHosts']),
      storage: perms['storage'] == true,
      trustLevel: (raw['trustLevel'] ?? 'unsigned_third_party').toString(),
      wasmSize: (raw['wasmSize'] as num?)?.toInt() ?? 0,
      publisher: (manifest['publisher'] ?? raw['publisher'] ?? 'unsigned')
          .toString(),
    );
  }
}

class InstalledPlugin {
  const InstalledPlugin({
    required this.id,
    required this.name,
    required this.version,
    required this.author,
    required this.description,
    required this.zipPath,
    required this.capabilities,
    required this.httpHosts,
    required this.signedRequestHosts,
    required this.trustLevel,
    required this.enabled,
    this.publisher = 'unsigned',
    this.revokedReason,
  });

  final String id;
  final String name;
  final String version;
  final String author;
  final String description;
  final String zipPath;
  final List<String> capabilities;
  final List<String> httpHosts;
  final List<String> signedRequestHosts;
  final String trustLevel;
  final bool enabled;
  final String publisher;
  final String? revokedReason;

  /// Storage & session isolation namespace key scoped by both source ID and
  /// publisher identity (`<id>::<publisher_or_unsigned>`).
  String get storageNamespaceKey {
    final normPub = publisher.trim().isEmpty ? 'unsigned' : publisher.trim();
    return '$id::$normPub';
  }

  String get publisherTrustLabel {
    if (isOfficial) return '官方签名';
    if (publisher.trim().isNotEmpty && publisher.trim() != 'unsigned') {
      return '第三方签名';
    }
    return '未签名第三方';
  }

  bool get isOfficial => trustLevel == 'official';
  bool hasCapability(String cap) => capabilities.contains(cap);
  bool get supportsDiscover => hasCapability('discover');
  bool get supportsHome => hasCapability('home') || hasCapability('discover');
  bool get supportsSearch => hasCapability('search');
  bool get supportsCategories =>
      hasCapability('categories') || hasCapability('discover');
  bool get supportsRankings => hasCapability('rankings');
  bool get supportsDetail => hasCapability('detail');
  bool get supportsChapters => hasCapability('chapters');
  bool get supportsContent => hasCapability('content');
  bool get supportsBookReviews =>
      hasCapability('bookReviews') || hasCapability('comments');
  bool get supportsChapterReviews => hasCapability('chapterReviews');
  bool get supportsCommentReplies => hasCapability('commentReplies');
  bool get supportsNovelFullChain =>
      supportsSearch && supportsDetail && supportsChapters && supportsContent;
  bool get supportsAudio => hasCapability('audio');
  bool get supportsDrama => hasCapability('drama');
  bool get supportsMotionComic => hasCapability('motion_comic');
  bool get supportsComic => hasCapability('comic');
  bool get supportsAllFiveMediaTypes =>
      supportsNovelFullChain &&
      supportsAudio &&
      supportsDrama &&
      supportsMotionComic &&
      supportsComic;
  bool get isRevoked => revokedReason != null && revokedReason!.isNotEmpty;

  List<String> get capabilityLabels {
    final labels = <String>[];
    if (supportsHome) labels.add('首页');
    if (supportsSearch) labels.add('搜索');
    if (supportsCategories) labels.add('分类');
    if (supportsRankings) labels.add('榜单');
    if (supportsDetail) labels.add('详情');
    if (supportsChapters && supportsContent) labels.add('正文');
    if (supportsBookReviews) labels.add('评论');
    if (hasCapability('audio')) labels.add('听书');
    if (hasCapability('drama')) labels.add('短剧');
    if (hasCapability('motion_comic')) labels.add('漫剧');
    if (hasCapability('comic')) labels.add('漫画');
    return labels;
  }

  InstalledPlugin copyWith({bool? enabled, String? revokedReason}) =>
      InstalledPlugin(
        id: id,
        name: name,
        version: version,
        author: author,
        description: description,
        zipPath: zipPath,
        capabilities: capabilities,
        httpHosts: httpHosts,
        signedRequestHosts: signedRequestHosts,
        trustLevel: trustLevel,
        enabled: enabled ?? this.enabled,
        publisher: publisher,
        revokedReason: revokedReason ?? this.revokedReason,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'author': author,
    'description': description,
    'zipPath': zipPath,
    'capabilities': capabilities,
    'httpHosts': httpHosts,
    'signedRequestHosts': signedRequestHosts,
    'trustLevel': trustLevel,
    'enabled': enabled,
    'publisher': publisher,
  };

  static InstalledPlugin fromJson(Map<String, dynamic> j) {
    List<String> strList(dynamic v) => v is List
        ? v.map((e) => e.toString()).toList(growable: false)
        : const [];
    return InstalledPlugin(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      version: (j['version'] ?? '').toString(),
      author: (j['author'] ?? '').toString(),
      description: (j['description'] ?? '').toString(),
      zipPath: (j['zipPath'] ?? '').toString(),
      capabilities: strList(j['capabilities']),
      httpHosts: strList(j['httpHosts']),
      signedRequestHosts: strList(j['signedRequestHosts']),
      trustLevel: (j['trustLevel'] ?? 'unsigned_third_party').toString(),
      enabled: j['enabled'] == true,
      publisher: (j['publisher'] ?? 'unsigned').toString(),
    );
  }
}

class PluginDiscoverItem {
  const PluginDiscoverItem({
    required this.bookId,
    required this.title,
    required this.author,
    required this.category,
    required this.intro,
    required this.latestChapter,
    required this.status,
    required this.tags,
  });

  final String bookId;
  final String title;
  final String author;
  final String category;
  final String intro;
  final String latestChapter;
  final String status;
  final List<String> tags;

  static PluginDiscoverItem fromJson(Map<String, dynamic> j) =>
      PluginDiscoverItem(
        bookId: (j['bookId'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        author: (j['author'] ?? '').toString(),
        category: (j['category'] ?? '').toString(),
        intro: (j['intro'] ?? '').toString(),
        latestChapter: (j['latestChapter'] ?? '').toString(),
        status: (j['status'] ?? 'unknown').toString(),
        tags: (j['tags'] is List)
            ? (j['tags'] as List)
                  .map((e) => e.toString())
                  .toList(growable: false)
            : const [],
      );
}

class PluginDiscoverResult {
  const PluginDiscoverResult({
    required this.items,
    required this.fuel,
    required this.elapsedMs,
    required this.queryKey,
  });

  final List<PluginDiscoverItem> items;
  final int fuel;
  final double elapsedMs;
  final String queryKey;
}

class PluginBookDetail {
  const PluginBookDetail({
    required this.bookId,
    required this.title,
    required this.author,
    required this.intro,
    required this.category,
    required this.status,
    required this.wordCount,
    required this.chapterCount,
    required this.latestChapter,
  });

  final String bookId;
  final String title;
  final String author;
  final String intro;
  final String category;
  final String status;
  final int wordCount;
  final int chapterCount;
  final String latestChapter;

  static PluginBookDetail fromJson(Map<String, dynamic> j) => PluginBookDetail(
    bookId: (j['bookId'] ?? '').toString(),
    title: (j['title'] ?? '').toString(),
    author: (j['author'] ?? '').toString(),
    intro: (j['intro'] ?? '').toString(),
    category: (j['category'] ?? '').toString(),
    status: (j['status'] ?? 'unknown').toString(),
    wordCount: (j['wordCount'] as num?)?.toInt() ?? 0,
    chapterCount: (j['chapterCount'] as num?)?.toInt() ?? 0,
    latestChapter: (j['latestChapter'] ?? '').toString(),
  );
}

class PluginChapterItem {
  const PluginChapterItem({
    required this.chapterId,
    required this.title,
    required this.index,
    required this.volume,
  });

  final String chapterId;
  final String title;
  final int index;
  final String volume;

  static PluginChapterItem fromJson(Map<String, dynamic> j) =>
      PluginChapterItem(
        chapterId: (j['chapterId'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        index: (j['index'] as num?)?.toInt() ?? 0,
        volume: (j['volume'] ?? '').toString(),
      );
}

class PluginChapterContent {
  const PluginChapterContent({
    required this.bookId,
    required this.chapterId,
    required this.title,
    required this.paragraphs,
  });

  final String bookId;
  final String chapterId;
  final String title;
  final List<String> paragraphs;

  static PluginChapterContent fromJson(Map<String, dynamic> j) {
    final blocks = (j['blocks'] as List?) ?? const [];
    final paras = <String>[];
    for (final b in blocks) {
      if (b is Map) {
        final text = (b['text'] ?? '').toString().trim();
        if (text.isNotEmpty) paras.add(text);
      }
    }
    return PluginChapterContent(
      bookId: (j['bookId'] ?? '').toString(),
      chapterId: (j['chapterId'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      paragraphs: paras,
    );
  }
}

class PluginCategoryItem {
  const PluginCategoryItem({
    required this.id,
    required this.name,
    this.count = 0,
    this.cover = '',
  });

  final String id;
  final String name;
  final int count;
  final String cover;

  static PluginCategoryItem fromJson(Map<String, dynamic> j) =>
      PluginCategoryItem(
        id: (j['id'] ?? j['categoryId'] ?? '').toString(),
        name: (j['name'] ?? j['title'] ?? '').toString(),
        count: (j['count'] as num?)?.toInt() ?? 0,
        cover: (j['cover'] ?? '').toString(),
      );
}

class PluginRankItem {
  const PluginRankItem({
    required this.rank,
    required this.bookId,
    required this.title,
    required this.author,
    this.score = '',
    this.category = '',
    this.intro = '',
  });

  final int rank;
  final String bookId;
  final String title;
  final String author;
  final String score;
  final String category;
  final String intro;

  static PluginRankItem fromJson(Map<String, dynamic> j, int fallbackRank) =>
      PluginRankItem(
        rank: (j['rank'] as num?)?.toInt() ?? fallbackRank,
        bookId: (j['bookId'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        author: (j['author'] ?? '').toString(),
        score: (j['score'] ?? j['hot'] ?? '').toString(),
        category: (j['category'] ?? '').toString(),
        intro: (j['intro'] ?? '').toString(),
      );
}

class PluginCommentItem {
  const PluginCommentItem({
    required this.commentId,
    required this.author,
    required this.content,
    this.likes = 0,
    this.createdAt = '',
  });

  final String commentId;
  final String author;
  final String content;
  final int likes;
  final String createdAt;

  static PluginCommentItem fromJson(Map<String, dynamic> j) =>
      PluginCommentItem(
        commentId: (j['commentId'] ?? j['id'] ?? '').toString(),
        author: (j['author'] ?? j['userName'] ?? '匿名书友').toString(),
        content: (j['content'] ?? j['text'] ?? '').toString(),
        likes: (j['likes'] as num?)?.toInt() ?? 0,
        createdAt: (j['createdAt'] ?? j['time'] ?? '').toString(),
      );
}

class PluginManager extends ChangeNotifier {
  PluginManager._();

  static final PluginManager instance = PluginManager._();
  static const _prefsKey = 'fq_installed_plugins_v1';
  static const _activeSourcePrefsKey = 'fq_active_book_source_id_v1';

  final List<InstalledPlugin> _plugins = [];
  String? _activeSourceId;
  bool _initialized = false;

  List<InstalledPlugin> get plugins => List.unmodifiable(_plugins);

  /// Currently selected first-class book source plugin ID, or `null` for the
  /// built-in default source.
  String? get activeSourceId => _activeSourceId;

  /// Active enabled & non-revoked plugin source, or `null` when using the
  /// built-in default source.
  InstalledPlugin? get activePlugin {
    final id = _activeSourceId;
    if (id == null || id.isEmpty) return null;
    for (final item in _plugins) {
      if (item.id == id && item.enabled && !item.isRevoked) return item;
    }
    return null;
  }

  /// Switch the active first-class book source. Pass `null` to return to the
  /// built-in default source.
  Future<void> setActiveSource(String? pluginId) async {
    await init();
    final normalized = (pluginId == null || pluginId.trim().isEmpty)
        ? null
        : pluginId.trim();
    if (normalized != null) {
      final exists = _plugins.any(
        (p) => p.id == normalized && p.enabled && !p.isRevoked,
      );
      if (!exists) {
        throw StateError('插件未安装或未启用，无法切换为当前书源');
      }
    }
    if (_activeSourceId == normalized) return;
    _activeSourceId = normalized;
    final prefs = await SharedPreferences.getInstance();
    if (normalized == null) {
      await prefs.remove(_activeSourcePrefsKey);
    } else {
      await prefs.setString(_activeSourcePrefsKey, normalized);
    }
    notifyListeners();
  }

  InstalledPlugin? get activeDiscoverPlugin {
    for (final item in _plugins) {
      if (item.enabled && item.supportsDiscover) return item;
    }
    return null;
  }

  Future<void> _configureStorageRoot() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final storageRoot = Directory(
        p.join(docsDir.path, 'plugin_isolated_storage'),
      );
      await storageRoot.create(recursive: true);
      PluginHostFfi.tryOpen()?.setStorageRoot(storageRoot.path);
    } catch (_) {
      // Ignore if path_provider or native host is unavailable.
    }
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    _activeSourceId = prefs.getString(_activeSourcePrefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw);
        if (list is List) {
          _plugins
            ..clear()
            ..addAll(
              list.whereType<Map>().map(
                (e) => InstalledPlugin.fromJson(e.cast<String, dynamic>()),
              ),
            );
        }
      } catch (_) {
        // Ignore corrupt cache
      }
    }
    notifyListeners();
    _configureStorageRoot();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      jsonEncode(_plugins.map((e) => e.toJson()).toList(growable: false)),
    );
  }

  PluginInspection inspectZip(String zipPath) {
    final host = PluginHostFfi.tryOpen();
    if (host == null) {
      throw StateError('WASM 插件宿主库（fq_plugin_host）未加载');
    }
    final res = host.inspectZip(zipPath);
    if (res['ok'] != true) {
      throw StateError((res['error'] ?? 'ZIP 校验失败').toString());
    }
    return PluginInspection.fromNative(res);
  }

  Future<InstalledPlugin> installZip(String sourceZipPath) async {
    await init();
    final inspection = inspectZip(sourceZipPath);
    final docsDir = await getApplicationDocumentsDirectory();
    final pluginDir = Directory(p.join(docsDir.path, 'plugins', inspection.id));
    await pluginDir.create(recursive: true);
    final targetZip = p.join(pluginDir.path, 'plugin.zip');
    await File(sourceZipPath).copy(targetZip);

    final installed = InstalledPlugin(
      id: inspection.id,
      name: inspection.name,
      version: inspection.version,
      author: inspection.author,
      description: inspection.description,
      zipPath: targetZip,
      capabilities: inspection.capabilities,
      httpHosts: inspection.httpHosts,
      signedRequestHosts: inspection.signedRequestHosts,
      trustLevel: inspection.trustLevel,
      enabled: true,
      publisher: inspection.publisher,
    );
    _plugins.removeWhere((item) => item.id == installed.id);
    _plugins.add(installed);
    await _save();
    notifyListeners();
    return installed;
  }

  Future<void> setEnabled(String id, bool enabled) async {
    await init();
    final idx = _plugins.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    _plugins[idx] = _plugins[idx].copyWith(enabled: enabled);
    if (!enabled) {
      PluginHostFfi.tryOpen()?.unloadPlugin(id);
    }
    await _save();
    notifyListeners();
  }

  Future<void> uninstall(String id) async {
    await init();
    final idx = _plugins.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    final removed = _plugins.removeAt(idx);
    PluginHostFfi.tryOpen()?.unloadPlugin(id);
    try {
      final dir = File(removed.zipPath).parent;
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
    await _save();
    notifyListeners();
  }

  Future<PluginDiscoverResult> discover(
    InstalledPlugin plugin, {
    String genre = '全部',
    int limit = 20,
  }) async {
    final host = PluginHostFfi.tryOpen();
    if (host == null) {
      throw StateError('WASM 插件宿主库未加载');
    }
    final baseUrl = BackendService.instance.baseUrl;
    if (baseUrl.isNotEmpty) {
      host.setCoreProxy(baseUrl);
    }
    final loaded = host.loadPlugin(plugin.zipPath);
    if (loaded['ok'] != true) {
      throw StateError((loaded['error'] ?? '插件加载失败').toString());
    }
    final res = host.invoke(plugin.id, 'discover', {
      'channel': 'short_drama',
      'category': 'all',
      'filters': {
        'genre': genre == '全部' ? '0' : genre,
        'region': '0',
        'year': '0',
        'status': '0',
        'sort': 'hot',
        'payType': 'free',
      },
      'cursor': null,
      'limit': limit,
    });
    if (res['ok'] != true) {
      throw StateError((res['error'] ?? '插件调用失败').toString());
    }
    final envelope = jsonDecode((res['response'] ?? '{}').toString()) as Map;
    if (envelope['ok'] != true) {
      throw StateError((envelope['error'] ?? '插件返回错误').toString());
    }
    final data = (envelope['data'] as Map).cast<String, dynamic>();
    final rawItems = (data['items'] as List?) ?? const [];
    return PluginDiscoverResult(
      items: rawItems
          .whereType<Map>()
          .map((e) => PluginDiscoverItem.fromJson(e.cast<String, dynamic>()))
          .toList(growable: false),
      fuel: (res['fuel'] as num?)?.toInt() ?? 0,
      elapsedMs: (res['elapsedMs'] as num?)?.toDouble() ?? 0,
      queryKey: (data['queryKey'] ?? '').toString(),
    );
  }

  Future<Map<String, dynamic>> _invokeEnvelope(
    InstalledPlugin plugin,
    String op,
    Map<String, dynamic> req,
  ) async {
    final host = PluginHostFfi.tryOpen();
    if (host == null) {
      throw StateError('WASM 插件宿主库未加载');
    }
    for (var attempt = 0; attempt < 2; attempt++) {
      final baseUrl = BackendService.instance.baseUrl;
      if (baseUrl.isNotEmpty) {
        host.setCoreProxy(baseUrl);
      }
      final loaded = host.loadPlugin(plugin.zipPath);
      if (loaded['ok'] != true) {
        throw StateError((loaded['error'] ?? '插件加载失败').toString());
      }
      final res = host.invoke(plugin.id, op, req);
      if (res['ok'] != true) {
        throw StateError((res['error'] ?? '插件调用失败').toString());
      }
      final envelope = jsonDecode((res['response'] ?? '{}').toString()) as Map;
      if (envelope['ok'] == true) {
        return (envelope['data'] as Map).cast<String, dynamic>();
      }
      final errStr = (envelope['error'] ?? '插件返回错误').toString();
      if (attempt == 0 && errStr.contains('Connection refused')) {
        await Future<void>.delayed(const Duration(seconds: 2));
        continue;
      }
      throw StateError(errStr);
    }
    throw StateError('插件调用失败');
  }

  Future<List<PluginDiscoverItem>> search(
    InstalledPlugin plugin,
    String query, {
    int limit = 20,
  }) async {
    final data = await _invokeEnvelope(plugin, 'search', {
      'query': query,
      'cursor': null,
      'limit': limit,
    });
    final rawItems = (data['items'] as List?) ?? const [];
    return rawItems
        .whereType<Map>()
        .map((e) => PluginDiscoverItem.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<PluginBookDetail> detail(InstalledPlugin plugin, String bookId) async {
    final data = await _invokeEnvelope(plugin, 'detail', {'bookId': bookId});
    return PluginBookDetail.fromJson(data);
  }

  Future<List<PluginChapterItem>> chapters(
    InstalledPlugin plugin,
    String bookId,
  ) async {
    final data = await _invokeEnvelope(plugin, 'chapters', {
      'bookId': bookId,
      'cursor': null,
      'limit': 500,
    });
    final raw = (data['chapters'] as List?) ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => PluginChapterItem.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<PluginChapterContent> content(
    InstalledPlugin plugin,
    String bookId,
    String chapterId,
  ) async {
    final data = await _invokeEnvelope(plugin, 'content', {
      'bookId': bookId,
      'chapterId': chapterId,
    });
    return PluginChapterContent.fromJson(data);
  }

  Future<List<PluginDiscoverItem>> home(
    InstalledPlugin plugin, {
    String channel = 'recommend',
    int offset = 0,
    int limit = 20,
  }) async {
    final op = plugin.hasCapability('home') ? 'home' : 'discover';
    final data = await _invokeEnvelope(plugin, op, {
      'channel': channel,
      'offset': offset,
      'limit': limit,
    });
    final rawItems = (data['items'] as List?) ?? const [];
    return rawItems
        .whereType<Map>()
        .map((e) => PluginDiscoverItem.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<List<PluginCategoryItem>> categories(
    InstalledPlugin plugin, {
    int tab = 0,
  }) async {
    final op = plugin.hasCapability('categories') ? 'categories' : 'discover';
    final data = await _invokeEnvelope(plugin, op, {'tab': tab});
    final rawCats =
        (data['categories'] as List?) ?? (data['items'] as List?) ?? const [];
    return rawCats
        .whereType<Map>()
        .map((e) => PluginCategoryItem.fromJson(e.cast<String, dynamic>()))
        .where((c) => c.name.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<PluginRankItem>> rankings(
    InstalledPlugin plugin, {
    String rankId = 'default',
    int offset = 0,
    int limit = 20,
  }) async {
    final data = await _invokeEnvelope(plugin, 'rankings', {
      'rankId': rankId,
      'offset': offset,
      'limit': limit,
    });
    final rawItems = (data['items'] as List?) ?? const [];
    final out = <PluginRankItem>[];
    for (var i = 0; i < rawItems.length; i++) {
      final item = rawItems[i];
      if (item is Map) {
        out.add(PluginRankItem.fromJson(item.cast<String, dynamic>(), i + 1));
      }
    }
    return out;
  }

  Future<List<PluginCommentItem>> bookComments(
    InstalledPlugin plugin,
    String bookId, {
    int offset = 0,
    int limit = 20,
  }) async {
    final op = plugin.hasCapability('bookReviews') ? 'bookReviews' : 'comments';
    final data = await _invokeEnvelope(plugin, op, {
      'bookId': bookId,
      'offset': offset,
      'limit': limit,
    });
    final rawItems =
        (data['comments'] as List?) ?? (data['items'] as List?) ?? const [];
    return rawItems
        .whereType<Map>()
        .map((e) => PluginCommentItem.fromJson(e.cast<String, dynamic>()))
        .where((c) => c.content.isNotEmpty)
        .toList(growable: false);
  }

  /// Disable any installed plugins listed in `revoked.json` and record reason.
  Future<List<String>> applyRevocations(
    List<RevokedPluginEntry> revoked,
  ) async {
    await init();
    final byId = {for (final r in revoked) r.id: r.reason};
    final newlyRevoked = <String>[];
    var changed = false;
    for (var i = 0; i < _plugins.length; i++) {
      final item = _plugins[i];
      final reason = byId[item.id];
      if (reason != null) {
        if (item.enabled || item.revokedReason != reason) {
          _plugins[i] = item.copyWith(enabled: false, revokedReason: reason);
          PluginHostFfi.tryOpen()?.unloadPlugin(item.id);
          newlyRevoked.add('${item.name}：$reason');
          changed = true;
        }
      }
    }
    if (changed) {
      await _save();
      notifyListeners();
    }
    return newlyRevoked;
  }

  List<String> getLogs(String pluginId) {
    return PluginHostFfi.tryOpen()?.getLogs(pluginId) ?? const [];
  }

  /// Trigger an unauthorized-domain HTTP request and a signed-request burst
  /// so the host records `[BLOCKED]` and `[RATE_LIMIT]` entries in plugin logs.
  void runSandboxSelfCheck(InstalledPlugin plugin) {
    final host = PluginHostFfi.tryOpen();
    if (host == null) return;
    host.loadPlugin(plugin.zipPath);
    host.invoke(plugin.id, 'test_http_blocked', const {});
    for (var i = 0; i < 12; i++) {
      host.invoke(plugin.id, 'test_signed_http', const {});
    }
  }

  /// Clear all isolated private KV storage and session data for this plugin's
  /// `(plugin_id, publisher)` namespace.
  bool clearPrivateData(InstalledPlugin plugin) {
    final host = PluginHostFfi.tryOpen();
    if (host == null) return false;
    return host.clearPrivateData(plugin.id, plugin.publisher);
  }

  /// Run an on-device isolation check verifying that writing a probe key to
  /// `(plugin.id, plugin.publisher)` cannot be read by another publisher of the
  /// same plugin ID or by another plugin under the same publisher.
  Map<String, dynamic> verifyStorageIsolation(InstalledPlugin plugin) {
    final host = PluginHostFfi.tryOpen();
    if (host == null) {
      return {'ok': false, 'error': 'WASM 宿主库未加载'};
    }
    const probeKey = '_isolation_probe';
    final probeVal = 'secret_${DateTime.now().millisecondsSinceEpoch}';
    final otherPub = plugin.publisher == 'unsigned'
        ? 'official:org.fqapp.other'
        : 'unsigned';
    final otherId = '${plugin.id}.peer';

    final wrote = host.kvSet(plugin.id, plugin.publisher, probeKey, probeVal);
    final selfRead = host.kvGet(plugin.id, plugin.publisher, probeKey);
    final diffPubRead = host.kvGet(plugin.id, otherPub, probeKey);
    final diffIdRead = host.kvGet(otherId, plugin.publisher, probeKey);

    final isolated =
        wrote &&
        selfRead['value'] == probeVal &&
        diffPubRead['value'] == null &&
        diffIdRead['value'] == null;
    return {
      'ok': isolated,
      'selfNamespace': selfRead['namespaceHash'] ?? '',
      'selfValue': selfRead['value'],
      'diffPublisherNamespace': diffPubRead['namespaceHash'] ?? '',
      'diffPublisherValue': diffPubRead['value'],
      'diffSourceNamespace': diffIdRead['namespaceHash'] ?? '',
      'diffSourceValue': diffIdRead['value'],
    };
  }
}
