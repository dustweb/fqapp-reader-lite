import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _InspectNative = Pointer<Utf8> Function(Pointer<Utf8> zipPath);
typedef _InspectDart = Pointer<Utf8> Function(Pointer<Utf8> zipPath);

typedef _LoadNative = Pointer<Utf8> Function(Pointer<Utf8> zipPath);
typedef _LoadDart = Pointer<Utf8> Function(Pointer<Utf8> zipPath);

typedef _UnloadNative = Int32 Function(Pointer<Utf8> pluginId);
typedef _UnloadDart = int Function(Pointer<Utf8> pluginId);

typedef _InvokeNative =
    Pointer<Utf8> Function(
      Pointer<Utf8> pluginId,
      Pointer<Utf8> op,
      Pointer<Utf8> reqJson,
    );
typedef _InvokeDart =
    Pointer<Utf8> Function(
      Pointer<Utf8> pluginId,
      Pointer<Utf8> op,
      Pointer<Utf8> reqJson,
    );

typedef _LogsNative = Pointer<Utf8> Function(Pointer<Utf8> pluginId);
typedef _LogsDart = Pointer<Utf8> Function(Pointer<Utf8> pluginId);

typedef _FreeStringNative = Void Function(Pointer<Utf8> ptr);
typedef _FreeStringDart = void Function(Pointer<Utf8> ptr);

typedef _SetCoreProxyNative = Int32 Function(Pointer<Utf8> baseUrl);
typedef _SetCoreProxyDart = int Function(Pointer<Utf8> baseUrl);

/// Dart FFI binding to the native `wasmi` plugin host (`fq_plugin_host`).
class PluginHostFfi {
  PluginHostFfi._(DynamicLibrary lib)
    : _inspect = lib.lookupFunction<_InspectNative, _InspectDart>(
        'fq_plugin_inspect_zip',
      ),
      _load = lib.lookupFunction<_LoadNative, _LoadDart>('fq_plugin_load'),
      _unload = lib.lookupFunction<_UnloadNative, _UnloadDart>(
        'fq_plugin_unload',
      ),
      _invoke = lib.lookupFunction<_InvokeNative, _InvokeDart>(
        'fq_plugin_invoke',
      ),
      _getLogs = lib.lookupFunction<_LogsNative, _LogsDart>(
        'fq_plugin_get_logs',
      ),
      _freeString = lib.lookupFunction<_FreeStringNative, _FreeStringDart>(
        'fq_plugin_free_string',
      ),
      _setCoreProxy = lib
          .lookupFunction<_SetCoreProxyNative, _SetCoreProxyDart>(
            'fq_plugin_set_core_proxy',
          );

  final _InspectDart _inspect;
  final _LoadDart _load;
  final _UnloadDart _unload;
  final _InvokeDart _invoke;
  final _LogsDart _getLogs;
  final _FreeStringDart _freeString;
  final _SetCoreProxyDart _setCoreProxy;

  static PluginHostFfi? _instance;

  static PluginHostFfi? tryOpen() {
    if (_instance != null) return _instance;
    try {
      final DynamicLibrary lib;
      if (Platform.isAndroid || Platform.isLinux) {
        lib = DynamicLibrary.open('libfq_plugin_host.so');
      } else if (Platform.isWindows) {
        lib = DynamicLibrary.open('fq_plugin_host.dll');
      } else if (Platform.isMacOS) {
        lib = DynamicLibrary.open('libfq_plugin_host.dylib');
      } else if (Platform.isIOS) {
        lib = DynamicLibrary.process();
      } else {
        return null;
      }
      _instance = PluginHostFfi._(lib);
      return _instance;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _consumeJson(Pointer<Utf8> ptr) {
    if (ptr == nullptr) {
      return {'ok': false, 'error': 'null native response'};
    }
    try {
      final raw = ptr.toDartString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      return {'ok': false, 'error': 'invalid json response'};
    } finally {
      _freeString(ptr);
    }
  }

  Map<String, dynamic> inspectZip(String zipPath) {
    final p = zipPath.toNativeUtf8();
    try {
      return _consumeJson(_inspect(p));
    } finally {
      malloc.free(p);
    }
  }

  Map<String, dynamic> loadPlugin(String zipPath) {
    final p = zipPath.toNativeUtf8();
    try {
      return _consumeJson(_load(p));
    } finally {
      malloc.free(p);
    }
  }

  void unloadPlugin(String pluginId) {
    final p = pluginId.toNativeUtf8();
    try {
      _unload(p);
    } finally {
      malloc.free(p);
    }
  }

  Map<String, dynamic> invoke(
    String pluginId,
    String op,
    Map<String, dynamic> req,
  ) {
    final pId = pluginId.toNativeUtf8();
    final pOp = op.toNativeUtf8();
    final pReq = jsonEncode(req).toNativeUtf8();
    try {
      return _consumeJson(_invoke(pId, pOp, pReq));
    } finally {
      malloc.free(pId);
      malloc.free(pOp);
      malloc.free(pReq);
    }
  }

  void setCoreProxy(String baseUrl) {
    final pUrl = baseUrl.toNativeUtf8();
    try {
      _setCoreProxy(pUrl);
    } finally {
      malloc.free(pUrl);
    }
  }

  List<String> getLogs(String pluginId) {
    final pId = pluginId.toNativeUtf8();
    try {
      final res = _consumeJson(_getLogs(pId));
      final logs = res['logs'];
      if (logs is List) {
        return logs.map((e) => e.toString()).toList(growable: false);
      }
      return const [];
    } finally {
      malloc.free(pId);
    }
  }
}
