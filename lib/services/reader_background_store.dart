import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:characters/characters.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Portraits, rules and page tips share this directory. Only imported
/// backgrounds and old layout references belong in the gallery.
class ReaderBackgroundStore {
  static ReaderBackgroundStore? _instance;

  static ReaderBackgroundStore get instance =>
      debugInstance ?? (_instance ??= ReaderBackgroundStore());

  @visibleForTesting
  static ReaderBackgroundStore? debugInstance;

  ReaderBackgroundStore({Future<Directory> Function()? rootDirectoryProvider})
    : _rootDirectoryProvider =
          rootDirectoryProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _rootDirectoryProvider;
  Future<Directory>? _directoryFuture;
  static final _random = Random.secure();

  Future<Directory> _directory() => _directoryFuture ??= _createDirectory();

  Future<Directory> _createDirectory() async {
    final root = await _rootDirectoryProvider();
    return Directory(
      '${root.path}${Platform.pathSeparator}reader-backgrounds',
    ).create(recursive: true);
  }

  /// Copies source bytes unchanged. The selected source path is never retained.
  Future<String> importFile(String sourcePath, String name) async {
    return importBytes(await File(sourcePath).readAsBytes(), name);
  }

  Future<String> importBytes(Uint8List bytes, String name) async {
    final directory = await _directory();
    final safeName = name
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .characters
        .take(120)
        .join();
    final suffix = List.generate(
      12,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    final target = File(
      '${directory.path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}-$suffix-${safeName.isEmpty ? 'background' : safeName}',
    );
    await target.writeAsBytes(bytes, flush: true);
    return target.path;
  }

  late Future<void> _pending = Future.value();

  Future<T> _edit<T>(
    Future<T> Function(Directory directory, Map<String, String> names) action,
  ) {
    final result = _pending.then((_) async {
      final dir = await _directory();
      final file = File(p.join(dir.path, 'gallery.json'));
      final names = await file.exists()
          ? Map<String, String>.from(
              jsonDecode(await file.readAsString()) as Map,
            )
          : <String, String>{};
      final before = Map.of(names);
      final value = await action(dir, names);
      if (!mapEquals(names, before)) {
        final temp = File('${file.path}.tmp');
        await temp.writeAsString(jsonEncode(names), flush: true);
        await temp.rename(file.path);
      }
      return value;
    });
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  static final _legacyName = RegExp(r'^\d+-[a-f0-9]{12}-');
  static final _galleryName = RegExp(r'^bg-[a-f0-9]{64}\.img$');

  Future<void> registerLegacy(Iterable<String> references) async {
    final legacy = references.where(
      (path) => _legacyName.hasMatch(p.basename(path)),
    );
    if (legacy.isEmpty) return;
    await _edit((_, names) async {
      for (final path in legacy) {
        final key = p.basename(path);
        if (!names.containsKey(key) && await exists(path)) {
          names[key] = key.replaceFirst(_legacyName, '');
        }
      }
    });
  }

  Future<Map<String, String>> backgrounds(Iterable<String> references) async {
    await registerLegacy(references);
    return _edit((dir, names) async {
      final entries = <String, String>{};
      for (final key in names.keys.toList().reversed) {
        final path = p.join(dir.path, key);
        if (key != p.basename(key) ||
            !(_legacyName.hasMatch(key) || _galleryName.hasMatch(key)) ||
            !await exists(path)) {
          names.remove(key);
        } else {
          entries[path] = names[key]!;
        }
      }
      return entries;
    });
  }

  Future<String> importBackground(Uint8List bytes, String name) async {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 128,
      allowUpscaling: false,
    );
    try {
      (await codec.getNextFrame()).image.dispose();
    } finally {
      codec.dispose();
    }
    final digest = await compute(_digest, bytes);
    final key = 'bg-$digest.img';
    return _edit((dir, names) async {
      final target = File(p.join(dir.path, key));
      final intact =
          await exists(target.path) &&
          await target.length() == bytes.length &&
          (await sha256.bind(target.openRead()).first).toString() == digest;
      if (!intact) {
        final temp = File('${target.path}.tmp');
        try {
          await temp.writeAsBytes(bytes, flush: true);
          await temp.rename(target.path);
        } finally {
          if (await temp.exists()) await temp.delete();
        }
      }
      names.putIfAbsent(
        key,
        () => name.trim().isEmpty ? '导入图片' : p.basename(name),
      );
      return target.path;
    });
  }

  static String _digest(Uint8List bytes) => sha256.convert(bytes).toString();

  Future<Set<String>> deleteBackgrounds(
    Set<String> paths,
    Future<Set<String>> Function() readUsage,
  ) => _edit((dir, names) async {
    final used = await readUsage();
    final removed = <String>{};
    for (final path in paths) {
      final key = p.basename(path);
      if (path != p.join(dir.path, key) ||
          !names.containsKey(key) ||
          !(_legacyName.hasMatch(key) || _galleryName.hasMatch(key)) ||
          used.contains(path) ||
          !await exists(path)) {
        continue;
      }
      try {
        await File(path).delete();
        names.remove(key);
        removed.add(path);
      } on FileSystemException {
        // Preserve failed entries so the user can retry them.
      }
    }
    return removed;
  });

  Future<bool> exists(String path) async {
    if (path.isEmpty) return false;
    try {
      final directory = await _directory();
      final expected = await directory.absolute.resolveSymbolicLinks();
      final file = File(path).absolute;
      return await file.parent.resolveSymbolicLinks() == expected &&
          await FileSystemEntity.type(file.path, followLinks: false) ==
              FileSystemEntityType.file;
    } on FileSystemException {
      return false;
    }
  }
}
