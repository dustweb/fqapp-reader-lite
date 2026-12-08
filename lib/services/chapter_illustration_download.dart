import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:http/http.dart' as http;

import 'chapter_offline_images.dart';
import 'wic_heif_decoder.dart';

Future<Uint8List> downloadChapterIllustration(
  http.Client client,
  String url,
) async {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const FormatException('插图地址无效');
  }
  final abort = Completer<void>();
  final timeout = Timer(const Duration(seconds: 30), abort.complete);
  const limit = ChapterOfflineImages.maxImageBytes;
  try {
    final response = await client.send(
      http.AbortableRequest('GET', uri, abortTrigger: abort.future),
    );
    if (response.statusCode != 200 || (response.contentLength ?? 0) > limit) {
      await response.stream.listen((_) {}).cancel();
      throw const FormatException('插图下载失败或超过大小上限');
    }
    final data = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (data.length + chunk.length > limit) {
        throw const FormatException('插图超过大小上限');
      }
      data.add(chunk);
    }
    return data.takeBytes();
  } finally {
    timeout.cancel();
    if (!abort.isCompleted) abort.complete();
  }
}

/// A successful HTTP response might still be HTML or a damaged image. Decode
/// a small first frame before reporting that this illustration is available.
Future<void> verifyChapterIllustration(Uint8List source) async {
  final bytes = Platform.isWindows && looksLikeHeif(source)
      ? await WicHeifDecoder.decodePng(source, maxWidth: 64, maxHeight: 64)
      : source;
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: 32,
    targetHeight: 32,
    allowUpscaling: false,
  );
  try {
    final frame = await codec.getNextFrame();
    frame.image.dispose();
  } finally {
    codec.dispose();
  }
}
