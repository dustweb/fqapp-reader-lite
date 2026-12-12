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

  bool get isOfficial => trustLevel == 'official';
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
  final String? revokedReason;

  bool get isOfficial => trustLevel == 'official';
  bool get supportsDiscover => capabilities.contains('discover');
  bool get isRevoked => revokedReason != null && revokedReason!.isNotEmpty;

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

class PluginManager extends ChangeNotifier {
  PluginManager._();

  static final PluginManager instance = PluginManager._();
  static const _prefsKey = 'fq_installed_plugins_v1';

  final List<InstalledPlugin> _plugins = [];
  bool _initialized = false;

  List<InstalledPlugin> get plugins => List.unmodifiable(_plugins);

  InstalledPlugin? get activeDiscoverPlugin {
    for (final item in _plugins) {
      if (item.enabled && item.supportsDiscover) return item;
    }
    return null;
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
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
}
