import 'dart:io';

import 'package:flutter/foundation.dart';

/// Deletes a test temp directory, tolerating Windows' delayed handle release.
///
/// On Windows, Hive (and other file-backed stores) may keep a handle open for
/// a short time after `close()`, so an immediate recursive delete fails with
/// errno 32 ("file in use"). Retry a few times with a short backoff; if the
/// directory is still locked, leave it in the system temp root instead of
/// failing the test. Any other error is rethrown.
Future<void> deleteTempDir(Directory directory, {int attempts = 5}) async {
  if (!await directory.exists()) return;
  final tempRoot = await Directory.systemTemp.resolveSymbolicLinks();
  final path = await directory.resolveSymbolicLinks();
  if (!path.startsWith('$tempRoot${Platform.pathSeparator}')) {
    throw StateError('Refusing to delete $path outside the temporary root');
  }
  for (var attempt = 1; ; attempt++) {
    try {
      await directory.delete(recursive: true);
      return;
    } on FileSystemException catch (error) {
      final locked = Platform.isWindows && error.osError?.errorCode == 32;
      if (!locked) rethrow;
      if (attempt >= attempts) {
        debugPrint('deleteTempDir: leaving locked temp directory $path');
        return;
      }
      await Future<void>.delayed(Duration(milliseconds: 50 * attempt));
    }
  }
}
