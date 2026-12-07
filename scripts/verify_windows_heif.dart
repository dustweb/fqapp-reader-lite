import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import 'package:fqapp/services/wic_heif_decoder.dart';
import 'package:fqapp/widgets/reader/heif_illustration_provider.dart';

/// Build with `flutter build windows --release -t scripts/verify_windows_heif.dart`,
/// then launch the resulting fqapp.exe with a local directory of HEIC files.
/// Writes heif-check.txt there. The application profile is not initialized.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (args.length != 1 || !Platform.isWindows) exit(2);
  final directory = Directory(args.single);
  if (!await directory.exists()) exit(2);

  final files = await directory
      .list()
      .where(
        (entry) => entry is File && entry.path.toLowerCase().endsWith('.heic'),
      )
      .cast<File>()
      .toList();
  files.sort((a, b) => a.path.compareTo(b.path));
  final report = File('${directory.path}/heif-check.txt');
  if (files.isEmpty) {
    await report.writeAsString('FAIL: no .heic samples\n');
    exit(2);
  }

  final cache = CacheManager(
    Config('fqapp_heif_check_${DateTime.now().microsecondsSinceEpoch}'),
  );
  final cachedImages = PosterCacheHeifCache(cache);
  final lines = <String>[];
  var failures = 0;
  try {
    for (final file in files) {
      final name = file.uri.pathSegments.last;
      try {
        final bytes = await file.readAsBytes();
        if (!looksLikeHeif(bytes)) throw StateError('invalid HEIF signature');

        final png = await WicHeifDecoder.decodePng(
          bytes,
        ).timeout(const Duration(seconds: 20));
        final expected = await _pngDimensions(png);

        final direct = HeifIllustrationProvider(
          file.uri.toString(),
          loader: (_) async => bytes,
        );
        final directDimensions = await _firstFrame(direct);

        // A different key for each image and mode prevents a previous result
        // from satisfying the check via Flutter's in-memory image cache.
        final url = Uri.https('heif-check.invalid', '/$name').toString();
        await cache.putFile(
          url,
          bytes,
          fileExtension: 'heic',
          maxAge: const Duration(days: -1),
        );
        final cached = HeifIllustrationProvider(
          url,
          loader: (key) =>
              loadCachedIllustrationBytes(key, cache: cachedImages),
        );
        final cachedDimensions = await _firstFrame(cached);

        if (directDimensions != expected || cachedDimensions != expected) {
          throw StateError(
            'expected=$expected direct=$directDimensions cached=$cachedDimensions',
          );
        }
        lines.add(
          '$name PASS ${expected.$1}x${expected.$2} WIC, provider, expired cache',
        );
        await direct.evict();
        await cached.evict();
      } catch (error) {
        failures++;
        lines.add('$name FAIL $error');
      }
    }
  } finally {
    await cache.emptyCache();
    await cache.dispose();
  }

  lines.add(
    'RESULT: ${failures == 0 ? 'PASS' : 'FAIL'} ($failures failure(s))',
  );
  await report.writeAsString('${lines.join('\n')}\n', flush: true);
  exit(failures == 0 ? 0 : 1);
}

Future<(int, int)> _firstFrame(ImageProvider<Object> provider) async {
  final stream = provider.resolve(ImageConfiguration.empty);
  final result = Completer<(int, int)>();
  final listener = ImageStreamListener(
    (info, _) {
      if (!result.isCompleted) {
        result.complete((info.image.width, info.image.height));
      }
      info.dispose();
    },
    onError: (Object error, StackTrace? stack) {
      if (!result.isCompleted) result.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  try {
    return await result.future.timeout(const Duration(seconds: 20));
  } finally {
    stream.removeListener(listener);
  }
}

Future<(int, int)> _pngDimensions(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  try {
    final frame = await codec.getNextFrame();
    try {
      return (frame.image.width, frame.image.height);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
