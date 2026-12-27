part of 'imported_book_store.dart';

final _activeStaging = <String>{};
final _activeBackups = <String>{};
final _stagingPattern = RegExp(r'^\.(local_\d+_[a-f0-9]+)\.tmp\.[A-Za-z0-9]+$');

class _Refresh {
  const _Refresh(this.previous, this.beforeMigrate, this.confirmEditConflicts);

  final ImportedBook previous;
  final Future<void> Function(String id)? beforeMigrate;
  final Future<bool> Function(int count)? confirmEditConflicts;
}

class _UpdateCancelled implements Exception {}

extension on ImportedBook {
  // Older manifests store both explicit choices and detected BOMs. Consult
  // the retained header only when the distinction matters for a new file.
  Future<TxtEncoding?> _manualEncoding() async {
    final encoding = txtEncoding;
    if (encoding == TxtEncoding.gbk) return encoding;
    if (encoding != TxtEncoding.utf16Le && encoding != TxtEncoding.utf16Be) {
      return null;
    }
    final name = originalSourceFile;
    if (name == null) return null;
    final file = await File(
      [directory, name].join(Platform.pathSeparator),
    ).open();
    try {
      return txtEncodingFromBom(await file.read(4)) == null ? encoding : null;
    } finally {
      await file.close();
    }
  }
}

/// Source access is opt-in per imported book. Listing the shelf and turning
/// pages only read the private copy, even for documents backed by the cloud.
extension ImportedBookSource on ImportedBookStore {
  Future<ImportedBook?> bookForReading(
    String id, {
    Future<void> Function(ImportedBook book)? onUpdated,
    Future<void> Function(String id)? beforeMigrate,
    Future<bool> Function(int count)? confirmEditConflicts,
  }) => _opening.putIfAbsent(id, () async {
    try {
      final current = await book(id);
      final token = current?._sourceToken;
      if (current == null || token == null) return current;
      final ImportedBook updated;
      try {
        final payload = await ImportedBookStore._picker
            .invokeMapMethod<Object?, Object?>('readBookSource', {
              'token': token,
              'sha256': current.sourceSha256,
            })
            // Android allows a 15-second retry for a previously slow source.
            .timeout(const Duration(seconds: 16));
        if (payload == null) return current;
        updated = await _importPickedPayload(
          payload,
          refresh: _Refresh(current, beforeMigrate, confirmEditConflicts),
          tocRule: _savedRule(current),
        );
      } on _UpdateCancelled {
        return await book(id);
      } catch (error) {
        // Revoked grants, offline providers, and invalid edits must never
        // prevent reading the last successful import.
        debugPrint('本地图书暂时无法更新，使用已保存的副本 (${error.runtimeType})');
        return await book(id);
      }
      await onUpdated?.call(updated);
      return updated;
    } finally {
      _opening.remove(id);
    }
  });

  /// Old imports have no SAF document identity. Never guess it from a title.
  Future<ImportedBook?> linkOriginalFile(
    String id, {
    required Future<bool> Function(String fileName) confirm,
    TxtEncodingSelector? selectTxtEncoding,
    Future<void> Function(String id)? beforeMigrate,
    Future<bool> Function(int count)? confirmEditConflicts,
  }) async {
    final current = await book(id);
    if (current == null) throw const FormatException('找不到本地图书');
    final selected = await ImportedBookStore._picker
        .invokeMapMethod<Object?, Object?>('pickBookFile');
    if (selected == null) return null;
    try {
      final name = selected['name']?.toString() ?? '';
      if (!name.toLowerCase().endsWith('.${current.format}')) {
        throw FormatException('请选择 ${current.format.toUpperCase()} 格式的原文件');
      }
      if (selected['sourceToken'] == null) {
        if (selected['sourceGrantLimit'] == true) {
          throw const FormatException('系统文件授权名额不足，无法关联原文件。已有图书不受影响。');
        }
        throw const FormatException('无法保留读取权限，请用系统文件选择器选择原文件');
      }
      if (!await confirm(name)) return null;
      return await _importPickedPayload(
        selected,
        refresh: _Refresh(current, beforeMigrate, confirmEditConflicts),
        tocRule: _savedRule(current),
        selectTxtEncoding: selectTxtEncoding,
      );
    } on _UpdateCancelled {
      return null;
    } finally {
      await releasePickedBooks();
    }
  }

  TxtTocRule? _savedRule(ImportedBook current) {
    final pattern = current.tocRulePattern;
    if (pattern == null || pattern.isEmpty) return null;
    return TxtTocRule(
      id: current.tocRuleId ?? 'custom',
      name: current.tocRuleName ?? '自定义正则',
      rule: pattern,
    );
  }

  Future<void> _releaseSource(String token) async {
    try {
      await ImportedBookStore._picker.invokeMethod<bool>('releaseBookSource', {
        'token': token,
      });
    } catch (error) {
      debugPrint('无法释放本地图书授权 (${error.runtimeType})');
    }
  }

  Future<void> _installBook(
    Directory staging,
    ImportedBook next,
    ImportedBook? previous, {
    _Refresh? refresh,
    Future<void> Function(Directory backup)? onInstalled,
  }) async {
    final token = next._sourceToken;
    final oldToken = previous?._sourceToken;
    final target = Directory(next.directory);
    final backup = Directory(
      '${staging.parent.path}${Platform.pathSeparator}.${next.id}.bak',
    );
    final migration = refresh == null || _unchanged(refresh.previous, next)
        ? null
        : await _BookMigration.prepare(refresh, next, staging);
    if (!_activeBackups.add(backup.path)) {
      throw const FormatException('图书正在更新，请稍后重试');
    }
    final retaining = token != null && token != oldToken;
    try {
      // Failed Hive rollback can leave the only copy of the original notes
      // alongside the old TXT. Neither refresh nor resplit may discard it.
      if (previous?.format == 'txt' &&
          await target
              .list(followLinks: false)
              .any((entry) => entry.path.endsWith('.resplit.json'))) {
        throw const FormatException('此书有尚未还原的阅读标记副本，已停止更新');
      }
      if (retaining) {
        final retained = await ImportedBookStore._picker.invokeMethod<bool>(
          'retainPickedBook',
          {'token': token, 'bookId': next.id, 'previousToken': oldToken},
        );
        if (retained != true) throw const FormatException('无法保留原文件读取权限');
      }
      if (migration != null) {
        await refresh!.beforeMigrate?.call(next.id);
        await migration.stage(staging);
      }
      if (previous != null) {
        final latest = await book(next.id);
        if (latest == null ||
            jsonEncode(latest._toManifest()) !=
                jsonEncode(previous._toManifest())) {
          throw const FormatException('图书已变更，请重试');
        }
      }
      // No await between the two same-volume renames. Readers cannot observe
      // a missing directory while this isolate is swapping the snapshots.
      if (previous != null) target.renameSync(backup.path);
      try {
        staging.renameSync(target.path);
        _chapterManifests.remove(next.id);
        await migration?.apply();
        await onInstalled?.call(backup);
      } catch (_) {
        if (previous != null) {
          if (target.existsSync()) target.renameSync(staging.path);
          backup.renameSync(target.path);
          _chapterManifests.remove(next.id);
        }
        rethrow;
      }
      if (oldToken != null && token != oldToken) await _releaseSource(oldToken);
      if (retaining) {
        try {
          await ImportedBookStore._picker.invokeMethod<bool>(
            'confirmPickedBook',
            {'token': token},
          );
        } catch (error) {
          // Android reconciles pending grants against book.json on restart.
          debugPrint('本地图书授权将在启动时核对 (${error.runtimeType})');
        }
      }
      if (previous != null) {
        try {
          final journal = _journal(target);
          if (await journal.exists()) await journal.delete();
          await backup.delete(recursive: true);
        } on FileSystemException {
          debugPrint('本地图书旧副本暂未清理');
        }
      }
    } catch (_) {
      if (retaining) await _releaseSource(token);
      rethrow;
    } finally {
      _activeBackups.remove(backup.path);
    }
  }
}

bool _unchanged(ImportedBook a, ImportedBook b) =>
    a.sourceSha256 != null &&
    a.sourceSha256 == b.sourceSha256 &&
    a.txtEncoding == b.txtEncoding &&
    listEquals(
      a.chapters.map((c) => c.itemId).toList(),
      b.chapters.map((c) => c.itemId).toList(),
    );

Future<void> _validatePdfUpdate(File file) async {
  const renderer = MethodChannelLocalPdfRenderer();
  try {
    final page = await renderer.renderPage(
      file.path,
      pageIndex: 0,
      targetWidth: 240,
    );
    if (page.pageCount < 1 ||
        page.pageCount > _maxImportedChapters ||
        page.bytes.isEmpty ||
        page.width <= 0 ||
        page.height <= 0) {
      throw const FormatException('无法读取 PDF 首页');
    }
  } finally {
    await renderer.close(file.path);
  }
}

// A process may be stopped between the two renames. Restore the previous
// snapshot if necessary before listing or opening any books.
Future<void> _recoverInterruptedUpdates(
  Directory root,
  Map<String, _PendingMigration> pending,
) async {
  await for (final entry in root.list(followLinks: false)) {
    if (entry is! Directory) continue;
    final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
    if (_stagingPattern.hasMatch(name)) {
      if (!_activeStaging.contains(entry.path)) {
        try {
          await entry.delete(recursive: true);
        } on FileSystemException {
          debugPrint('无法清理本地图书临时副本');
        }
      }
      continue;
    }
    if (_activeBackups.contains(entry.path)) continue;
    if (name.length <= 5 || !name.startsWith('.') || !name.endsWith('.bak')) {
      continue;
    }
    final id = name.substring(1, name.length - 4);
    if (!ImportedBookStore.isLocalBookId(id)) continue;
    final target = Directory('${root.path}${Platform.pathSeparator}$id');
    try {
      if (await target.exists()) {
        final journal = _journal(target);
        if (await journal.exists()) {
          final task = _PendingMigration(id, journal, entry);
          if (!await task.finish()) pending[id] = task;
        } else {
          await entry.delete(recursive: true);
        }
      } else {
        await entry.rename(target.path);
      }
    } on FileSystemException {
      debugPrint('无法恢复本地图书旧副本');
    }
  }
}

// A store can be opened before Hive is ready. Retry this book on the next
// access, without blocking other books or replaying concurrent requests twice.
class _PendingMigration {
  _PendingMigration(this.id, this.journal, this.backup);
  final String id;
  final File journal;
  final Directory backup;
  Future<bool>? _finishing;

  Future<bool> finish() =>
      _finishing ??= _finish().whenComplete(() => _finishing = null);

  Future<bool> _finish() async {
    try {
      if (await journal.exists()) await _BookMigration.resume(id, journal);
    } catch (error) {
      debugPrint('本地图书迁移稍后重试 (${error.runtimeType})');
      return false;
    }
    try {
      if (await backup.exists()) await backup.delete(recursive: true);
    } on FileSystemException {
      debugPrint('本地图书旧副本暂未清理');
    }
    return true;
  }
}

Future<String?> _copyCover(ImportedBook previous, Directory staging) async {
  final path = previous.coverPath;
  if (path == null || !await File(path).exists()) return null;
  await File(
    path,
  ).copy('${staging.path}${Platform.pathSeparator}${previous.coverFile}');
  return previous.coverFile;
}

// Keep a chapter's reading position, annotations and in-app text edits attached
// when inserting a new chapter before it. Avoid guessing among repeated titles.
Future<List<String>> _chapterIds(
  String id,
  List<ParsedBookChapter> chapters,
  ImportedBook? previous, {
  required bool sameSource,
}) async {
  if (previous == null) {
    return List.generate(chapters.length, (i) => '$id:chapter:$i');
  }
  final old = previous.chapters;
  if (sameSource &&
      old.length == chapters.length &&
      Iterable<int>.generate(old.length).every(
        (i) =>
            old[i].title == chapters[i].title &&
            old[i].volumeName == chapters[i].volumeName,
      )) {
    return [for (final chapter in old) chapter.itemId];
  }
  final unique = <(String, String), String?>{};
  for (final chapter in old) {
    unique.update(
      (chapter.volumeName, chapter.title),
      (_) => null,
      ifAbsent: () => chapter.itemId,
    );
  }
  final seen = <(String, String)>{};
  for (final chapter in chapters) {
    final key = (chapter.volumeName, chapter.title);
    if (!seen.add(key)) unique[key] = null;
  }
  // A repeated heading can only identify a chapter together with its body.
  final exact = <(String, String, String), String?>{};
  for (var i = 0; i < old.length; i++) {
    final c = old[i];
    final key = (c.volumeName, c.title);
    if (!seen.contains(key) || unique[key] != null) continue;
    final file = File(
      [
        previous.directory,
        previous._chapterFiles[i],
      ].join(Platform.pathSeparator),
    );
    final hash = sha256.convert(await file.readAsBytes()).toString();
    exact.update((key.$1, key.$2, hash), (_) => null, ifAbsent: () => c.itemId);
  }
  final duplicates = <int, (String, String, String)>{};
  final matched = <(String, String, String)>{};
  for (var i = 0; i < chapters.length && exact.isNotEmpty; i++) {
    final c = chapters[i];
    final key = (c.volumeName, c.title);
    if (!unique.containsKey(key) || unique[key] != null) continue;
    final identity = (
      key.$1,
      key.$2,
      sha256.convert(utf8.encode(c.text)).toString(),
    );
    if (!matched.add(identity)) exact[identity] = null;
    duplicates[i] = identity;
  }
  final revision = DateTime.now().microsecondsSinceEpoch;
  final renamed = <int, String>{};
  if (previous.format != 'pdf' &&
      seen.any((key) => !unique.containsKey(key)) &&
      unique.keys.any((key) => !seen.contains(key))) {
    // For a changed heading require a one-to-one match of non-empty content
    // within the same volume. Never break a tie between repeated titles.
    String? bodyHash(String text, String title) {
      final content = ChapterContent.fromCacheText(
        text,
      ).withoutLeadingTitle(title);
      if (content.blocks.isEmpty) return null;
      return sha256.convert(utf8.encode(content.toCacheText())).toString();
    }

    final candidates = <(String, String), String?>{};
    for (var i = 0; i < old.length; i++) {
      final chapter = old[i];
      final key = (chapter.volumeName, chapter.title);
      if (seen.contains(key) || unique[key] == null) continue;
      final hash = bodyHash(
        await _readBody(Directory(previous.directory), previous, i),
        chapter.title,
      );
      if (hash == null) continue;
      candidates.update(
        (key.$1, hash),
        (_) => null,
        ifAbsent: () => chapter.itemId,
      );
    }
    final destinations = <(String, String), int?>{};
    for (var i = 0; i < chapters.length && candidates.isNotEmpty; i++) {
      final c = chapters[i];
      if (unique.containsKey((c.volumeName, c.title))) continue;
      final hash = bodyHash(c.text, c.title);
      if (hash == null) continue;
      destinations.update((c.volumeName, hash), (_) => null, ifAbsent: () => i);
    }
    for (final entry in destinations.entries) {
      final match = candidates[entry.key];
      if (match != null && entry.value != null) renamed[entry.value!] = match;
    }
  }
  return List.generate(chapters.length, (i) {
    final title = chapters[i].title;
    final match = unique[(chapters[i].volumeName, title)];
    if (match != null) return match;
    return exact[duplicates[i]] ?? renamed[i] ?? '$id:chapter:$revision:$i';
  });
}
