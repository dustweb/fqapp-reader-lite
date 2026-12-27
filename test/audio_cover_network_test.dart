import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/audio_page_theme.dart';
import 'package:fqapp/services/book_cover_preferences.dart';
import 'package:fqapp/services/poster_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Wi-Fi-only covers also gate palette and floating player requests',
    () async {
      final root = await Directory.systemTemp.createTemp('listening_cover');
      addTearDown(() => root.delete(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => root.path);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final old = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = old);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      server.listen((request) async {
        requests.add(request.uri.path);
        expect(request.headers.value('x-internal-book-cover'), isNull);
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });
      final url = 'http://127.0.0.1:${server.port}';
      SharedPreferences.setMockInitialValues({});
      final prefs = BookCoverPreferences.instance;
      addTearDown(() => prefs.save(const BookCoverOptions()));
      addTearDown(PosterCache.instance.dispose);
      await prefs.save(const BookCoverOptions(wifiOnly: true));
      expect(prefs.offlineOnly, isTrue);
      expect(await fetchCoverDominant('$url/page.png'), isNull);
      expect(await fetchCoverPaletteHue('$url/floating.png'), isNull);
      expect(requests, isEmpty);

      // Both loaders should reach the server again once the restriction lifts.
      await prefs.save(const BookCoverOptions());
      await fetchCoverDominant('$url/page.png');
      await fetchCoverPaletteHue('$url/floating.png');
      expect(requests, ['/page.png', '/floating.png']);
    },
  );
}
