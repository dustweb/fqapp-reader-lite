import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'android_update_check.dart';
import 'android_update_platform.dart';
import 'android_update_release.dart';
import 'app_build_info.dart';

/// This is display data only. Never use it to decide whether to offer an APK.
class UpdateEntry {
  const UpdateEntry(
    this.version,
    this.revision,
    this.code,
    this.preview,
    this.notes,
  );
  final String version;
  final String revision;
  final int code;
  final bool preview;
  final String notes;
  String get label =>
      'v$version · ${preview ? "预览版" : "正式版"} · ${revision.substring(0, 7)}';
  String get encoded => jsonEncode([version, revision, code, preview, notes]);
  static UpdateEntry? parse(String? value) {
    if (value == null) return null;
    try {
      if (jsonDecode(value) case [
        final String version,
        final String revision,
        final int code,
        final bool preview,
        final String notes,
      ]) {
        if (androidVersionPattern.hasMatch(version) &&
            androidShaPattern.hasMatch(revision)) {
          return UpdateEntry(version, revision, code, preview, notes);
        }
      }
    } on FormatException {
      return null;
    }
    return null;
  }
}

abstract final class AndroidUpdateJournal {
  static const _pending = 'apk_pending_notes_v1';
  static const _history = 'apk_installed_notes_v1';

  static Future<void> stage(AndroidUpdateResult result, bool preview) async {
    final apk = result.apk;
    final revision = result.revision;
    if (apk == null ||
        revision == null ||
        !androidShaPattern.hasMatch(revision)) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final entry = UpdateEntry(
        apk.version,
        revision,
        apk.code,
        preview,
        result.notes,
      );
      await prefs.setString(_pending, entry.encoded);
    } on Exception {
      // The optional changelog must not block verification or installation.
    }
  }

  static List<UpdateEntry> history(SharedPreferences prefs) =>
      (prefs.getStringList(_history) ?? [])
          .map(UpdateEntry.parse)
          .whereType<UpdateEntry>()
          .toList();

  static Future<UpdateEntry?> installed(
    SharedPreferences prefs, {
    String revision = AppBuildInfo.revision,
    String channel = AppBuildInfo.channel,
    AndroidInstallation? identity,
  }) async {
    final item = UpdateEntry.parse(prefs.getString(_pending));
    if (item == null ||
        item.revision != revision ||
        channel != (item.preview ? 'preview' : 'release')) {
      return null;
    }
    final local = identity ?? await AndroidUpdatePlatform.identity();
    if (!local.official ||
        local.version != item.version ||
        local.code != item.code) {
      return null;
    }
    return item;
  }

  static Future<void> shown(SharedPreferences prefs, UpdateEntry entry) async {
    if (prefs.getString(_pending) != entry.encoded) return;
    final records = {entry.encoded, ...?prefs.getStringList(_history)};
    if (await prefs.setStringList(_history, records.take(12).toList()) &&
        prefs.getString(_pending) == entry.encoded) {
      await prefs.remove(_pending);
    }
  }
}
