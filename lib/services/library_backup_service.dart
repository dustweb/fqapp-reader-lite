import 'platform_channel.dart';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/backup_extras.dart';
import '../models/library_backup.dart';
import '../models/legado_source_backup.dart';
import '../models/reader_marks_backup.dart';
import 'ai_reading/ai_backup.dart';
import 'ai_reading/ai_controller.dart';
import 'backup_snapshot_store.dart';
import 'imported_book_store.dart';
import 'library_store.dart';
import 'pending_local_marks_store.dart';
import 'portable_settings_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_underline_store.dart';
import 'shelf_group_store.dart';
import 'shelf_store.dart';
import 'text_replacement_engine.dart';
import 'text_replacement_store.dart';

enum AiExportStatus { notRequested, complete, compact, unavailable }

class LibraryBackupService {
  LibraryBackupService({
    AiBackupService? aiBackupService,
    ImportedBookStore? importedBookStore,
    PendingLocalMarksStore? pendingLocalMarksStore,
    BackupSnapshotStore? snapshotStore,
    this.preferencesProvider,
  }) : _aiBackupService = aiBackupService ?? AiBackupService.instance,
       _importedBookStore = importedBookStore ?? ImportedBookStore.instance,
       _pendingLocalMarksStore =
           pendingLocalMarksStore ?? PendingLocalMarksStore.instance,
       _snapshotStore = snapshotStore ?? BackupSnapshotStore.instance;
  final AiBackupService _aiBackupService;
  final ImportedBookStore _importedBookStore;
  final PendingLocalMarksStore _pendingLocalMarksStore;
  final BackupSnapshotStore _snapshotStore;
  final Future<SharedPreferences> Function()? preferencesProvider;
  static const _channel = AppMethodChannel('fqapp/library_backup');

  AiBackupRestoreResult? lastAiRestore;
  ({int bookmarks, int underlines})? lastReadingMarksRestore;
  ({int books, int marks})? lastPendingLocalMarksRestore;
  int? lastStatsRestore;
  int? lastReplacementsRestore;
  ({int added, int updated})? lastLegadoRestore;
  int? lastThemesRestore;
  int? lastSettingsRestore;
  BackupSnapshotMeta? lastAutoSnapshot;
  String? lastReadingMarksExportNote;
  String? lastAiExportNote;
  String? lastExtrasExportNote;
  AiExportStatus lastAiExportStatus = AiExportStatus.notRequested;

  Future<LibraryBackup> capture({
    bool includeAi = true,
    String? aiBookId,
    bool compactAi = false,
    bool includeReadingMarks = false,
    bool includeStats = false,
    bool includeReplacements = false,
    bool includeLegado = false,
    bool includeThemes = false,
    bool includeSettings = false,
  }) async {
    final library = LibraryStore.instance;
    final shelfStore = ShelfStore.instance;
    if (!library.isInitialized || !shelfStore.isReady) {
      throw StateError('本机数据尚未初始化');
    }
    final snapshot = await library.backupSnapshot();
    final shelf = shelfStore.records();
    final legado = includeLegado
        ? await LegadoSourceBackup.capture(
            bookIds: {
              for (final record in shelf) record.item.id,
              for (final record in snapshot.history)
                (record['contentId'] ?? record['id']).toString(),
            },
          )
        : null;
    lastReadingMarksExportNote = null;
    ReaderMarksBackup? marks;
    if (includeReadingMarks) {
      final unavailable = <String>[];
      var bookmarks = const <ReaderBookmark>[];
      var paragraphs = const <ReaderUnderline>[];
      var selections = const <ReaderRangeUnderline>[];
      try {
        bookmarks = await ReaderBookmarkStore.instance.backupSnapshot();
      } catch (error) {
        unavailable.add('书签（$error）');
      }
      try {
        final underlines = await ReaderUnderlineStore.instance.backupSnapshot();
        paragraphs = underlines.paragraphs;
        selections = underlines.selections;
      } catch (error) {
        unavailable.add('划线（$error）');
      }
      if (unavailable.isNotEmpty) {
        // Broken/unready reading-mark storage must not block exporting the
        // user's shelf and progress; report what was omitted.
        lastReadingMarksExportNote =
            '阅读标记暂不可用，本次备份未包含：${unavailable.join('、')}';
      }
      final localChapters = ReaderMarksBackup.localChapterIds(
        bookmarks,
        paragraphs,
        selections,
      );
      final localBooks = <String, LocalBookMarksInfo>{};
      if (localChapters.isNotEmpty) {
        var unverified = 0;
        final shelfTitles = <String, String>{
          for (final record in shelf)
            if (record.item.id.startsWith('local_'))
              record.item.id: record.item.title,
        };
        for (final entry in localChapters.entries) {
          final id = entry.key;
          ImportedBook? imported;
          try {
            imported = await _importedBookStore.book(id);
          } catch (_) {
            // An unavailable imported-books directory must not block export.
          }
          final title = imported?.title.trim().isNotEmpty == true
              ? imported!.title
              : (shelfTitles[id] ?? '');
          final fingerprints = imported == null
              ? const <String, LocalChapterFingerprint>{}
              : await PendingLocalBookMarks.fingerprintsFor(
                  imported,
                  entry.value,
                );
          unverified += entry.value.length - fingerprints.length;
          localBooks[id] = LocalBookMarksInfo(
            sourceBookId: id,
            title: title,
            author: imported?.author ?? '',
            format: imported?.format ?? '',
            chapterCount: imported?.chapters.length ?? 0,
            chapterFingerprints: fingerprints,
          );
        }
        if (unverified > 0) {
          lastReadingMarksExportNote = [
            ?lastReadingMarksExportNote,
            '有 $unverified 个本地章节无法核实，标记已备份，恢复时会保留为待绑定记录。',
          ].join('\n');
        }
      }
      final candidate = ReaderMarksBackup(
        bookmarks: bookmarks,
        paragraphs: paragraphs,
        selections: selections,
        localBooks: localBooks,
      );
      if (!candidate.isEmpty) marks = candidate;
    }
    final readingMarks = marks;
    lastAiExportNote = null;
    lastAiExportStatus = AiExportStatus.notRequested;
    String? aiData;
    if (includeAi) {
      try {
        aiData = await _aiBackupService.encode(
          bookId: aiBookId,
          includeTrialDetails: !compactAi,
        );
        lastAiExportStatus = compactAi
            ? AiExportStatus.compact
            : AiExportStatus.complete;
      } on FormatException {
        rethrow;
      } catch (error) {
        // Shelf/progress backup must still work when AI storage is unavailable.
        // Report the omission in the export message.
        aiData = null;
        lastAiExportStatus = AiExportStatus.unavailable;
        lastAiExportNote = 'AI 数据暂不可用，本次备份未包含：$error';
      }
    }
    // A broken or unopened group box must not block exporting shelf/history;
    // the page tells the user this backup carries no groups (D-M9).
    final groups = ShelfGroupStore.instance.isReady
        ? ShelfGroupStore.instance.backupOrganization()
        : const <String, dynamic>{};
    ReadingStatsBackup? stats;
    if (includeStats) {
      final candidate = ReadingStatsBackup.capture(
        days: library.readTimeSnapshot(),
        kinds: library.readTimeKindSnapshot(),
      );
      if (!candidate.isEmpty) stats = candidate;
    }
    lastExtrasExportNote = null;
    final unavailableExtras = <String>[];
    TextReplacementsBackup? replacements;
    if (includeReplacements) {
      try {
        await TextReplacementStore.instance.load();
        if (TextReplacementStore.instance.loadFailed) {
          unavailableExtras.add(
            '替换规则（${TextReplacementStore.instance.warning ?? '读取失败'}）',
          );
        } else {
          final snap = TextReplacementStore.instance.snapshot;
          if (snap.rules.isNotEmpty) {
            replacements = TextReplacementsBackup(
              enabled: snap.enabled,
              rules: snap.rules,
            );
          }
        }
      } catch (error) {
        unavailableExtras.add('替换规则（$error）');
      }
    }
    ThemeBackup? themes;
    PortableSettingsBackup? settings;
    if (includeThemes || includeSettings) {
      SharedPreferences? sp;
      try {
        sp = await (preferencesProvider ?? SharedPreferences.getInstance)();
      } catch (error) {
        if (includeThemes) unavailableExtras.add('主题配置（$error）');
        if (includeSettings) unavailableExtras.add('便携设置（$error）');
      }
      if (sp != null) {
        if (includeThemes) {
          try {
            final candidate = PortableSettingsStore.captureTheme(sp);
            if (!candidate.isEmpty) themes = candidate;
          } catch (error) {
            unavailableExtras.add('主题配置（$error）');
          }
        }
        if (includeSettings) {
          try {
            final candidate = PortableSettingsStore.captureSettings(sp);
            if (!candidate.isEmpty) settings = candidate;
          } catch (error) {
            unavailableExtras.add('便携设置（$error）');
          }
        }
      }
    }
    if (unavailableExtras.isNotEmpty) {
      lastExtrasExportNote = '以下配置暂不可用，本次备份未包含：${unavailableExtras.join('、')}';
    }
    Future<({LibraryBackup backup, FormatException? sizeError})> build(
      String? data,
    ) => Isolate.run(() {
      final backup = LibraryBackup.capture(
        shelf: shelf,
        history: snapshot.history,
        watched: snapshot.watched,
        aiData: data,
        groups: groups,
        readingMarks: readingMarks,
        readingStats: stats,
        textReplacements: replacements,
        legado: legado,
        themes: themes,
        settings: settings,
      );
      try {
        backup.encode();
        return (backup: backup, sizeError: null);
      } on FormatException catch (error) {
        return (backup: backup, sizeError: error);
      }
    });

    final initial = await build(aiData);
    final sizeError = initial.sizeError;
    if (sizeError == null) return initial.backup;
    if (!includeAi || aiData == null) throw sizeError;
    if (!compactAi) {
      // Optional trial rows are the first thing to drop. Required feedback,
      // protections and prompts are never removed silently.
      final compact = await build(
        await _aiBackupService.encode(
          bookId: aiBookId,
          includeTrialDetails: false,
        ),
      );
      if (compact.sizeError == null) {
        lastAiExportStatus = AiExportStatus.compact;
        lastAiExportNote = '备份超过 16 MB，已省略试验明细；反馈、保护和提示词仍完整。';
        return compact.backup;
      }
    }
    if (readingMarks != null &&
        !readingMarks.isEmpty &&
        (await build(null)).sizeError != null) {
      throw const FormatException(
        '备份仍超过 16 MB（书签、划线或历史记录过大）。请先清理部分历史或阅读标记后重试；'
        '不会生成缺少必需分段的备份。',
      );
    }
    throw const FormatException(
      'AI 数据仍超过 16 MB。请使用「按书导出 AI 资产」，或先清理部分历史后重试；'
      '不会生成缺少必需分段的备份。',
    );
  }

  Future<Set<String>> aiBookIds() => _aiBackupService.bookIdsWithAssets();

  Future<bool> export(LibraryBackup backup) async {
    final bytes = await Isolate.run(backup.encode);
    final stamp = backup.createdAt
        .toLocal()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    return await _channel.invokeMethod<bool>('saveBackup', {
          'name': 'fqapp-backup-$stamp.json',
          'bytes': bytes,
        }) ??
        false;
  }

  Future<LibraryBackup?> pick() async {
    final bytes = await _channel.invokeMethod<Uint8List>('openBackup');
    return bytes == null
        ? null
        : Isolate.run(() => LibraryBackup.decode(bytes));
  }

  Future<({int bookmarks, int underlines})?> previewReadingMarks(
    LibraryBackup backup,
  ) async {
    final marks = backup.readingMarks;
    if (marks == null) return null;
    final (:direct, pending: _) = await _prepareReadingMarks(marks);
    return direct.merge(dryRun: true);
  }

  Future<({_MarkAccumulator direct, List<PendingLocalBookMarks> pending})>
  _prepareReadingMarks(ReaderMarksBackup? marks) async {
    final direct = _MarkAccumulator();
    final pending = <PendingLocalBookMarks>[];
    final local = <String, _MarkAccumulator>{};
    _MarkAccumulator group(String id) => id.startsWith('local_')
        ? local.putIfAbsent(id, _MarkAccumulator.new)
        : direct;
    if (marks == null) return (direct: direct, pending: pending);
    for (final mark in marks.bookmarks) {
      group(mark.bookId).bookmarks.add(mark);
    }
    for (final mark in marks.paragraphs) {
      group(mark.bookId).paragraphs.add(mark);
    }
    for (final mark in marks.selections) {
      group(mark.bookId).selections.add(mark);
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final entry in local.entries) {
      final info = marks.localBooks[entry.key];
      final source = PendingLocalBookMarks(
        sourceBookId: entry.key,
        title: info?.title ?? '',
        author: info?.author ?? '',
        format: info?.format ?? '',
        chapterCount: info?.chapterCount ?? 0,
        chapterFingerprints: info?.chapterFingerprints,
        legacyChapterCounts: info?.legacyChapterCounts ?? const {},
        bookmarks: entry.value.bookmarks,
        paragraphs: entry.value.paragraphs,
        selections: entry.value.selections,
        savedAt: nowMs,
      );
      ImportedBook? target;
      try {
        target = await _importedBookStore.book(entry.key);
      } catch (_) {
        // Treat unreadable local books as absent so marks go to pending.
      }
      if (target == null) {
        pending.add(source);
        continue;
      }
      final (:matched, :remaining) =
          await PendingLocalMarksStore.resolveChapters(source, target);
      direct.bookmarks.addAll(matched.bookmarks);
      direct.paragraphs.addAll(matched.paragraphs);
      direct.selections.addAll(matched.selections);
      if (!remaining.isEmpty) pending.add(remaining);
    }
    return (direct: direct, pending: pending);
  }

  Future<({int shelf, int history, int episodes, int groups, int assignments})>
  restore(LibraryBackup backup, {bool captureSnapshot = true}) async {
    lastReadingMarksRestore = null;
    lastPendingLocalMarksRestore = null;
    lastStatsRestore = null;
    lastReplacementsRestore = null;
    lastLegadoRestore = null;
    lastThemesRestore = null;
    lastSettingsRestore = null;
    lastAutoSnapshot = null;
    if (!LibraryStore.instance.isInitialized || !ShelfStore.instance.isReady) {
      throw StateError('本机数据尚未初始化');
    }
    // Validate and pre-merge the AI section before touching shelf/history.
    // A malformed AI blob must not leave a half-restored bookshelf behind.
    AiBackupRestorePlan? aiPlan;
    final ai = backup.aiData;
    if (ai != null && ai.isNotEmpty) {
      await AiReadingController.instance.init();
      aiPlan = await _aiBackupService.prepareEncoded(ai);
    }
    final groupStore = ShelfGroupStore.instance;
    // A backup that carries groups cannot be restored into a store that is
    // not ready; refuse before any write so a retry stays idempotent.
    if (backup.groups.isNotEmpty && !groupStore.isReady) {
      throw StateError('本地分类尚未初始化');
    }
    final marks = backup.readingMarks;
    final (:direct, pending: pendingGroups) = await _prepareReadingMarks(marks);

    // Preflight the mark & replacement sections before mutating local stores.
    await direct.merge(dryRun: true);
    if (backup.textReplacements case final replacements?) {
      await TextReplacementEngine.instance.validateRules(replacements.rules);
    }
    await backup.legado?.preflightRestore();

    // Automatically capture a pre-restore rollback snapshot before first write.
    BackupSnapshotMeta? snapshot;
    if (captureSnapshot) {
      try {
        snapshot = await _snapshotStore.capture(reason: '恢复本地备份前自动快照');
        lastAutoSnapshot = snapshot;
      } catch (_) {
        // Snapshot storage unavailability in constrained/headless environments
        // must not break backup restoration itself.
      }
    }

    try {
      // Every record was validated by LibraryBackup before any write. Groups go
      // first (so assignment capacity is known), then shelf, then history; all
      // three merges only fill gaps, so retries are idempotent.
      final merge = backup.groups.isEmpty
          ? (groups: 0, assignments: 0)
          : await groupStore.mergeBackup(backup.groups);
      final shelf = await ShelfStore.instance.mergeBackup(backup.shelf);
      final library = await LibraryStore.instance.mergeBackup(
        history: backup.history,
        watched: backup.watched,
      );
      if (backup.readingStats case final stats? when !stats.isEmpty) {
        lastStatsRestore = await LibraryStore.instance.mergeReadTimeBackup(
          days: stats.days,
          kinds: stats.kinds,
        );
      }
      lastAiRestore = aiPlan == null
          ? null
          : await _aiBackupService.commit(aiPlan);
      if (marks != null && !marks.isEmpty) {
        lastReadingMarksRestore = await direct.merge(dryRun: false);
        if (pendingGroups.isNotEmpty) {
          await _pendingLocalMarksStore.putAll(pendingGroups);
          lastPendingLocalMarksRestore = (
            books: pendingGroups.length,
            marks: pendingGroups.fold(
              0,
              (sum, group) => sum + group.totalMarks,
            ),
          );
        }
      }
      if (backup.textReplacements case final replacements?
          when !replacements.isEmpty) {
        lastReplacementsRestore = await TextReplacementStore.instance
            .mergeBackup(replacements);
      }
      if ((backup.themes != null && !backup.themes!.isEmpty) ||
          (backup.settings != null && !backup.settings!.isEmpty)) {
        final sp = await SharedPreferences.getInstance();
        if (backup.themes case final themes? when !themes.isEmpty) {
          lastThemesRestore = await PortableSettingsStore.applyTheme(
            sp,
            themes,
          );
        }
        if (backup.settings case final settings? when !settings.isEmpty) {
          lastSettingsRestore = await PortableSettingsStore.applySettings(
            sp,
            settings,
          );
        }
        await PortableSettingsStore.reloadAllInMemoryStores(sp);
      }
      if (backup.legado case final sources?) {
        lastLegadoRestore = await sources.restore();
      }
      return (
        shelf: shelf,
        history: library.history,
        episodes: library.episodes,
        groups: merge.groups,
        assignments: merge.assignments,
      );
    } catch (_) {
      // Mid-restore failure: automatically roll back to the pre-restore snapshot.
      if (snapshot != null) {
        try {
          await _snapshotStore.rollback(
            snapshot.id,
            restoreLegado: backup.legado != null,
          );
        } catch (_) {}
      }
      rethrow;
    }
  }
}

class _MarkAccumulator {
  final bookmarks = <ReaderBookmark>[];
  final paragraphs = <ReaderUnderline>[];
  final selections = <ReaderRangeUnderline>[];

  Future<({int bookmarks, int underlines})> merge({
    required bool dryRun,
  }) async {
    final addedBookmarks = bookmarks.isEmpty
        ? 0
        : await ReaderBookmarkStore.instance.mergeBackup(
            bookmarks,
            dryRun: dryRun,
          );
    final addedUnderlines = paragraphs.isEmpty && selections.isEmpty
        ? 0
        : await ReaderUnderlineStore.instance.mergeBackup(
            paragraphs,
            selections,
            dryRun: dryRun,
          );
    return (bookmarks: addedBookmarks, underlines: addedUnderlines);
  }
}
