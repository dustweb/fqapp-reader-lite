import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;

import 'reader_background_store.dart';
import 'reader_characters.dart';
import 'reader_device.dart';
import 'reader_highlight_rules.dart';
import 'reader_preferences.dart';
import 'reader_style_store.dart';

typedef ReaderGalleryImage = ({String path, String name, bool owned});

class ReaderBackgroundLibrary {
  const ReaderBackgroundLibrary();

  Future<List<ReaderGalleryImage>> list(ReaderPreferences current) async {
    final paths = <String>{};
    void collect(ReaderPreferences layout) {
      paths.addAll(layout.backgroundPaths);
      // Old versions kept the last imported picture when switching to paper.
      if (layout.customImagePath.isNotEmpty) paths.add(layout.customImagePath);
    }

    collect(current);
    try {
      for (final layout
          in await ReaderStyleStore.instance.backgroundLayouts()) {
        collect(layout);
      }
    } catch (_) {
      // Keep the gallery readable. Management checks references separately.
    }
    final owned = await ReaderBackgroundStore.instance.backgrounds(paths);
    final result = [
      for (final entry in owned.entries)
        (path: entry.key, name: entry.value, owned: true),
    ];
    for (final path in paths.difference(owned.keys.toSet())) {
      if (p.isAbsolute(path) && await File(path).exists()) {
        result.add((path: path, name: p.basename(path), owned: false));
      }
    }
    return result;
  }

  Future<Set<String>> usage(ReaderPreferences current) async {
    final layouts = [
      current,
      await ReaderPreferences.load(),
      ...await ReaderStyleStore.instance.backgroundLayouts(),
    ];
    final rules = ReaderHighlightRuleStore.instance;
    await rules.load();
    final characters = ReaderCharacterStore.instance;
    await characters.load();
    final paths = {
      ...characters.imagePaths,
      for (final layout in layouts) ...[
        ...layout.backgroundPaths,
        layout.style.text('headerImage'),
        layout.style.text('footerImage'),
      ],
      for (final rule in rules.rules) rule.config.text('bgImage'),
    }..remove('');
    return {
      for (final path in paths)
        if (path.startsWith('file:'))
          p.normalize(Uri.parse(path).toFilePath())
        else
          p.normalize(path),
    };
  }

  Future<Set<String>> delete(Set<String> paths, ReaderPreferences current) =>
      ReaderBackgroundStore.instance.deleteBackgrounds(
        paths,
        () => usage(current),
      );

  Future<({String? selected, int failed})> pick() async {
    if (Platform.isAndroid) {
      return importStaged(await ReaderDevice.pickBackgroundImages());
    }
    final files = await openFiles(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '阅读背景',
          extensions: [
            'jpg',
            'jpeg',
            'png',
            'webp',
            'bmp',
            'gif',
            'heic',
            'avif',
          ],
          mimeTypes: ['image/*'],
          uniformTypeIdentifiers: ['public.image'],
        ),
      ],
    );
    return importFiles(files);
  }

  Future<({String? selected, int failed})> importStaged(
    List<ReaderBackgroundImage?> images,
  ) async {
    String? selected;
    var failed = 0;
    for (final image in images) {
      if (image == null) {
        failed++;
        continue;
      }
      final file = File(image.path);
      try {
        final path = await ReaderBackgroundStore.instance.importBackground(
          await file.readAsBytes(),
          image.name,
        );
        selected ??= path;
      } catch (_) {
        failed++;
      } finally {
        try {
          await file.delete();
        } on FileSystemException {
          // Android may have already evicted this cache file.
        }
      }
    }
    return (selected: selected, failed: failed);
  }

  Future<({String? selected, int failed})> importFiles(
    List<XFile> files,
  ) async {
    String? selected;
    var failed = 0;
    for (final file in files) {
      try {
        final path = await ReaderBackgroundStore.instance.importBackground(
          await file.readAsBytes(),
          file.name,
        );
        selected ??= path;
      } catch (_) {
        failed++;
      }
    }
    return (selected: selected, failed: failed);
  }
}
