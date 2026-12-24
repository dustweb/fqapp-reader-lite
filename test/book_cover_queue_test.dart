import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/poster_cache.dart';
import 'package:fqapp/services/book_cover_preferences.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('wifi off after ten requests blocks queued GET', () async {
    final root = await Directory.systemTemp.createTemp('cover_queue_review');
    SharedPreferences.setMockInitialValues({});
    late void Function(bool) network;
    final prefs = BookCoverPreferences(
      observeWifi: (callback) {
        network = callback;
        return () {};
      },
    );
    await prefs.save(const BookCoverOptions(wifiOnly: true));
    network(true);
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    final blocked = Completer<void>();
    final full = Completer<void>();
    final lateUrls = <String>[];
    var count = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      expect(request.headers.value('x-internal-book-cover'), isNull);
      if (prefs.offlineOnly && request.uri.path != '/video.png') {
        lateUrls.add(request.uri.path);
      }
      if (++count == 10) full.complete();
      await blocked.future;
      request.response.headers.contentType = ContentType('image', 'png');
      request.response.add(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
        ),
      );
      await request.response.close();
    });
    final cache = PosterCache.withConfig(
      Config(
        'test_queue_wifi',
        repo: JsonCacheInfoRepository(path: '${root.path}/cache.json'),
        fileService: PosterCacheFileService(coverPreferences: prefs),
      ),
    );
    try {
      final subscriptions = [
        for (int i = 0; i < 11; i++)
          if (!prefs.offlineOnly)
            cache
                .getImageFile(
                  'http://127.0.0.1:${server.port}/$i.png',
                  withProgress: true,
                  headers: PosterCacheFileService.coverHeaders,
                )
                .listen((_) {}),
      ];
      await full.future.timeout(const Duration(seconds: 4));
      await Future.delayed(const Duration(milliseconds: 100));
      network(false);
      for (final s in subscriptions) {
        unawaited(s.cancel());
      }
      blocked.complete();
      // This untagged poster sits behind the queued cover and must still load.
      await cache
          .getSingleFile('http://127.0.0.1:${server.port}/video.png')
          .timeout(const Duration(seconds: 5));
      expect(count, 11);
      expect(lateUrls, isEmpty);
      network(true);
      await cache.getSingleFile(
        'http://127.0.0.1:${server.port}/10.png',
        headers: PosterCacheFileService.coverHeaders,
      );
      expect(count, 12);
    } finally {
      if (!blocked.isCompleted) blocked.complete();
      await server.close(force: true);
      await cache.dispose();
      prefs.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      HttpOverrides.global = old;
      await root.delete(recursive: true);
    }
  });
}
