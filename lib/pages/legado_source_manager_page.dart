import 'dart:async';
import 'dart:convert';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/app_popup_menu.dart';
import '../widgets/home/home_chip.dart';
import '../widgets/home/home_design.dart';
import '../widgets/expressive/expressive_status.dart';
import '../widgets/expressive/expressive_slide.dart';
import '../widgets/legado_import_preview.dart';
import '../models/legado_book_source.dart';
import '../services/legado_source_probe.dart';
import '../widgets/legado_check_settings.dart';
import 'legado_source_editor_page.dart';
import 'legado_source_debug_page.dart';
import '../services/legado_source_io.dart';
import '../services/legado_source_store.dart';
import '../services/platform_channel.dart';

/// Optional validator override for full-chain checks.
typedef LegadoSourceValidator =
    Future<LegadoSourceCheckResult> Function(LegadoBookSource source);

enum _Order {
  imported('导入顺序'),
  custom('自定义顺序'),
  name('书源名称'),
  group('分组'),
  updated('更新时间'),
  response('响应时间'),
  weight('权重'),
  enabled('启用状态');

  const _Order(this.label);
  final String label;

  int compare(LegadoBookSource a, LegadoBookSource b) => switch (this) {
    imported => 0,
    custom => a.customOrder.compareTo(b.customOrder),
    name => a.bookSourceName.compareTo(b.bookSourceName),
    group => a.bookSourceGroup.compareTo(b.bookSourceGroup),
    updated => a.lastUpdateTime.compareTo(b.lastUpdateTime),
    response => a.respondTime.compareTo(b.respondTime),
    weight => a.weight.compareTo(b.weight),
    enabled => (a.enabled ? 1 : 0).compareTo(b.enabled ? 1 : 0),
  };
}

// Imported group names can also be "全部", "已启用" or "已禁用". Keep their
// identities separate so a batch always acts on the intended filter.
typedef _SourceFilter = ({String label, bool? enabled, String? tag});
const _SourceFilter _allSources = (label: '全部', enabled: null, tag: null);
const _statusFilters = <_SourceFilter>[
  _allSources,
  (label: '已启用', enabled: true, tag: null),
  (label: '已禁用', enabled: false, tag: null),
];

String _groupLabel(String tag) {
  const prefix = '分组 · ';
  // Even the prefix may be part of an imported name. Keep labels stable
  // across store changes so a selected group never depends on its siblings.
  if (tag.startsWith(prefix)) return '$prefix「$tag」';
  if (_statusFilters.any((filter) => filter.label == tag)) return '$prefix$tag';
  return tag;
}

// Keep just the current ordering and filter for one store snapshot. Selection
// and per-source check progress can rebuild the page many times per batch.
class _SourceList {
  _SourceList(this.sources) {
    final labels = <String>{};
    for (final source in sources) {
      if (source.enabled) enabledCount++;
      final raw = source.bookSourceGroup;
      if (!_tags.containsKey(raw)) {
        final tags = source.groups;
        _tags[raw] = tags;
        labels.addAll(tags);
      }
    }
    groups = [
      ..._statusFilters,
      for (final tag in labels.toList()..sort())
        (label: _groupLabel(tag), enabled: null, tag: tag),
    ];
  }

  final List<LegadoBookSource> sources;
  final _tags = <String, List<String>>{};
  late final List<_SourceFilter> groups;
  int enabledCount = 0;

  (_Order, bool)? _sortKey;
  late List<LegadoBookSource> _ordered;
  _SourceFilter _group = _allSources;
  String _query = '';
  List<LegadoBookSource>? _filtered;

  List<LegadoBookSource> _sort(_Order order, bool descending) {
    if (order == _Order.imported) {
      return descending ? sources.reversed.toList(growable: false) : sources;
    }
    // Ties keep import order, even when descending. Avoid encoding legacy
    // sibling IDs on each comparison.
    final position = {for (final (i, s) in sources.indexed) s: i};
    return sources.toList(growable: false)..sort((a, b) {
      final result = descending ? order.compare(b, a) : order.compare(a, b);
      return result == 0 ? position[a]!.compareTo(position[b]!) : result;
    });
  }

  List<LegadoBookSource> visible(
    _Order order,
    bool descending,
    _SourceFilter group,
    String text,
  ) {
    final sortKey = (order, descending);
    if (_sortKey != sortKey) {
      _ordered = _sort(order, descending);
      _sortKey = sortKey;
      _filtered = null;
    }
    final query = text.trim().toLowerCase();
    final previous = group == _group && query.startsWith(_query)
        ? _filtered
        : null;
    if (previous != null && query == _query) return previous;
    _group = group;
    _query = query;
    if (group == _allSources && query.isEmpty) return _filtered = _ordered;
    return _filtered = (previous ?? _ordered)
        .where((s) {
          if (previous == null) {
            if (group.enabled != null && group.enabled != s.enabled) {
              return false;
            }
            if (group.tag != null &&
                !_tags[s.bookSourceGroup]!.contains(group.tag)) {
              return false;
            }
          }
          return query.isEmpty ||
              s.bookSourceName.toLowerCase().contains(query) ||
              s.bookSourceUrl.toLowerCase().contains(query) ||
              s.bookSourceGroup.toLowerCase().contains(query) ||
              s.bookSourceComment.toLowerCase().contains(query);
        })
        .toList(growable: false);
  }
}

/// Book Source Manager for Legado JSON book sources:
/// - Import via File / Clipboard / URL / QR Code Image
/// - Export via File / Clipboard / QR Code
/// - Filter by search query & group chips
/// - Enable / disable, edit group, clear per-source isolated session/cookies
/// - Batch validate invalid sources with progress & one-tap disable/delete
class LegadoSourceManagerPage extends StatefulWidget {
  const LegadoSourceManagerPage({
    super.key,
    this.validator,
    this.initialImport,
  });

  final LegadoSourceValidator? validator;
  final String? initialImport;

  @override
  State<LegadoSourceManagerPage> createState() =>
      _LegadoSourceManagerPageState();
}

class _LegadoSourceManagerPageState extends State<LegadoSourceManagerPage> {
  final _store = LegadoSourceStore.instance;
  late _SourceList _list = _SourceList(_store.sources);
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _listScroll = ScrollController();
  final _groupsScroll = ScrollController();

  _SourceFilter _selectedGroup = _allSources;
  bool _searching = false;
  final Set<String> _selection = {};
  int _selectedEnabled = 0;
  bool _selecting = false;
  bool _saving = false;
  bool _loading = true;
  String? _loadFailure;
  LegadoCheckBatch? _checking;
  LegadoCheckOptions _options = const LegadoCheckOptions();
  static const _sortKey = 'fq_legado_manager_sort_v1';
  _Order _order = _Order.imported;
  bool _descending = false;
  final Map<LegadoBookSource, LegadoSourceCheckResult> _pendingChecks = {};
  final _runningChecks = <LegadoBookSource>{};
  List<LegadoSourceCheckResult> _lastChecks = const [];
  bool _lastQuick = false;
  int _checkTotal = 0;
  String? _statusBanner;
  bool get _busy => _checking != null || _saving;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onChanged);
    unawaited(_loadSources());
    unawaited(
      _loadSettings().catchError((Object error) => _snack('读取设置失败：$error')),
    );
  }

  Future<void> _loadSources() async {
    try {
      await _store.init();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailure = error is FormatException
            ? error.message
            : '读取本地书源失败，原记录未被修改。请稍后重试。';
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadFailure = null;
    });
    final initial = widget.initialImport;
    if (initial != null && initial.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_previewImport(() async => initial));
      });
    }
  }

  @override
  void dispose() {
    _checking?.close();
    _checking = null;
    _store.removeListener(_onChanged);
    _groupsScroll.dispose();
    _listScroll.dispose();
    _searchFocus.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final order = prefs.getStringList(_sortKey);
    final options = await LegadoCheckOptions.load();
    if (!mounted) return;
    setState(() {
      _options = options;
      if (order != null && order.length == 2) {
        _order =
            _Order.values.where((o) => o.name == order.first).firstOrNull ??
            _Order.imported;
        _descending = order.last == 'desc';
      }
    });
  }

  Future<void> _showSort() async {
    var descending = _descending;
    final selected = await showModalBottomSheet<_Order>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: StatefulBuilder(
          builder: (ctx, redraw) => ListView(
            shrinkWrap: true,
            children: [
              SwitchListTile(
                title: const Text('降序排列'),
                value: descending,
                onChanged: (v) => redraw(() => descending = v),
              ),
              for (final order in _Order.values)
                ListTile(
                  title: Text(order.label),
                  selected: _order == order,
                  trailing: _order == order ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(ctx, order),
                ),
            ],
          ),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _order = selected;
      _descending = descending;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setStringList(_sortKey, [
        selected.name,
        descending ? 'desc' : 'asc',
      ])) {
        throw StateError('写入失败');
      }
    } catch (error) {
      _snack('排序仅本次生效：$error');
    }
  }

  Future<void> _editRules({
    LegadoBookSource? source,
    bool duplicate = false,
  }) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            LegadoSourceEditorPage(source: source, duplicate: duplicate),
      ),
    );
    if (!mounted || saved != true) return;
    setState(_resetFilters);
    _snack('书源已保存');
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {
      _list = _SourceList(_store.sources);
      if (!_list.groups.contains(_selectedGroup)) {
        _selectedGroup = _allSources;
        // A disappearing group must not silently expand batch actions to all.
        if (_selecting) _resetScope();
      }
      if (_list.sources.isEmpty) {
        _searchCtrl.clear();
        _searching = false;
        _resetScope();
      }
      if (_selecting) {
        if (_filteredSources.isEmpty) {
          _resetScope();
        } else {
          _replaceSelection(_targets);
        }
      }
    });
  }

  void _resetScope() {
    _selecting = false;
    _replaceSelection(const []);
    _statusBanner = null;
    _lastChecks = const [];
  }

  void _resetFilters() {
    if (_groupsScroll.hasClients) _groupsScroll.jumpTo(0);
    _searchCtrl.clear();
    _selectedGroup = _allSources;
    _resetScope();
  }

  void _toggleSearch() {
    final opening = !_searching;
    if (_listScroll.hasClients) _listScroll.jumpTo(0);
    setState(() {
      _searching = opening;
      if (!opening) {
        _searchCtrl.clear();
        _resetScope();
      }
    });
    if (opening) _searchFocus.requestFocus();
  }

  void _replaceSelection(List<LegadoBookSource> sources) {
    _selection.clear();
    _selectedEnabled = 0;
    for (final source in sources) {
      _selection.add(source.sourceId);
      if (source.enabled) _selectedEnabled++;
    }
  }

  void _invertSelection(LegadoBookSource source) {
    final id = source.sourceId;
    final added = _selection.add(id);
    if (!added) _selection.remove(id);
    if (source.enabled) _selectedEnabled += added ? 1 : -1;
  }

  void _toggle([LegadoBookSource? source]) {
    if (_searchFocus.hasFocus) _searchFocus.unfocus();
    setState(() {
      if (!_selecting) _resetScope();
      _selecting = true;
      if (source != null) _invertSelection(source);
    });
  }

  List<LegadoBookSource> get _targets => _selecting
      ? _filteredSources
            .where((source) => _selection.contains(source.sourceId))
            .toList(growable: false)
      : _filteredSources;

  List<LegadoBookSource> get _filteredSources =>
      _list.visible(_order, _descending, _selectedGroup, _searchCtrl.text);

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _save(Future<void> Function() change) async {
    if (_busy || !mounted) return;
    setState(() => _saving = true);
    try {
      await change();
      if (mounted) setState(_resetScope);
    } catch (e) {
      _snack('保存失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _previewImport(Future<String> Function() read) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    try {
      await _store.init();
      if (!mounted) return;
      final selected = await showLegadoImportPreview(context, read: read);
      if (selected == null || selected.rows.isEmpty || !mounted) return;
      await _save(() async {
        final result = await _store.importSelected(
          selected.rows,
          selected.options,
        );
        if (!mounted) return;
        _resetFilters();
        _snack(
          '已导入 ${selected.rows.length} 个书源，新增 ${result.added} 个，更新 ${result.updated} 个',
        );
      });
    } catch (e) {
      _snack('导入失败：$e');
    }
  }

  Future<void> _showImportMenu() async {
    final option = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('添加书源', style: Theme.of(ctx).textTheme.titleLarge),
            ),
            for (final (id, icon, label) in const [
              ('new', Icons.add, '新建书源'),
              ('file', LucideIcons.folder_open, '本地文件导入'),
              ('url', LucideIcons.link, '网络 URL 导入'),
              ('paste', LucideIcons.clipboard_paste, '粘贴书源内容'),
              ('input', LucideIcons.pencil, '手动输入书源内容'),
              ('qr', LucideIcons.qr_code, '二维码图片导入'),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                onTap: () => Navigator.pop(ctx, id),
              ),
          ],
        ),
      ),
    );
    if (option == null || !mounted) return;
    switch (option) {
      case 'new':
        await _editRules();
      case 'file':
      case 'qr':
        await _importFile(qr: option == 'qr');
      case 'url':
        await _importFromUrlDialog();
      case 'paste':
        await _importFromClipboard();
      case 'input':
        await _importFromUrlDialog(manual: true);
    }
  }

  Future<void> _importFile({required bool qr}) async {
    try {
      final group = qr
          ? const XTypeGroup(
              label: '书源二维码图片',
              extensions: ['png', 'jpg', 'jpeg', 'webp'],
              uniformTypeIdentifiers: [
                'public.png',
                'public.jpeg',
                'org.webmproject.webp',
                'public.image',
              ],
            )
          : const XTypeGroup(
              label: 'Legado 书源 JSON',
              extensions: ['json', 'txt'],
              uniformTypeIdentifiers: ['public.json', 'public.plain-text'],
            );
      final file = await openFile(acceptedTypeGroups: [group]);
      if (file == null || !mounted) return;
      await _previewImport(() async {
        if (await file.length() > LegadoSourceIo.maxImportBytes) {
          throw const FormatException('文件超过 32 MB');
        }
        final bytes = await file.readAsBytes();
        return qr
            ? LegadoSourceIo.decodeQrImageBytes(bytes)
            : LegadoSourceIo.decodeBytes(bytes);
      });
    } catch (e) {
      _snack('文件导入失败：$e');
    }
  }

  Future<void> _importFromClipboard() => _previewImport(() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) throw const FormatException('剪贴板为空');
    return text;
  });

  Future<void> _importFromUrlDialog({bool manual = false}) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _ImportTextDialog(manual: manual),
    );
    if (text == null || text.isEmpty || !mounted) return;
    await _previewImport(() async => text);
  }

  Future<void> _copy(List<LegadoBookSource> targets) async {
    if (targets.isEmpty) return;
    try {
      final json = LegadoSourceIo.exportToJsonString(targets);
      await Clipboard.setData(ClipboardData(text: json));
      _snack('已复制 ${targets.length} 个书源 JSON 到剪贴板');
    } catch (e) {
      _snack('复制失败：$e');
    }
  }

  Future<void> _exportAllToFile() async {
    final targets = _targets;
    if (targets.isEmpty) {
      _snack('当前列表没有可导出的书源');
      return;
    }
    try {
      final json = LegadoSourceIo.exportToJsonString(targets);
      final saved =
          await const AppMethodChannel(
            'fqapp/library_backup',
          ).invokeMethod<bool>('saveBackup', {
            'name': 'legado_sources.json',
            'bytes': Uint8List.fromList(utf8.encode(json)),
          }) ??
          false;
      if (!saved || !mounted) return;
      _snack('已导出 ${targets.length} 个书源 (.json)');
    } catch (e) {
      _snack('导出文件失败：$e');
    }
  }

  void _showQrExportDialog(LegadoBookSource source) {
    String payload;
    try {
      payload = LegadoSourceIo.buildQrPayload(source);
    } catch (e) {
      _snack(e.toString());
      return;
    }
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${source.bookSourceName} · 二维码分享'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(
                data: payload,
                version: QrVersions.auto,
                size: 220,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '可截屏分享，并在其他设备通过「导入 → 二维码图片」识别导入。',
              style: Theme.of(ctx).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: payload));
              if (ctx.mounted) Navigator.pop(ctx);
              _snack('已同时复制书源 JSON 到剪贴板');
            },
            child: const Text('复制 JSON'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _checkSettings() async {
    final options = await showDialog<LegadoCheckOptions>(
      context: context,
      builder: (_) => LegadoCheckSettings(options: _options),
    );
    if (options != null && mounted) setState(() => _options = options);
  }

  // A check can change its own failure groups. Keep both banner actions tied
  // to the original batch until the user changes filters or a result is stale.
  Iterable<LegadoSourceCheckResult> get _retryChecks => _lastChecks.where(
    (r) => r.canRetry && identical(_store.checkResultOf(r.sourceUrl), r),
  );

  Future<void> _validate({
    bool quick = false,
    LegadoBookSource? single,
    bool retryFailed = false,
  }) async {
    if (_busy) return;
    final failedIds = retryFailed
        ? _retryChecks.map((r) => r.sourceUrl).toSet()
        : null;
    final scope = failedIds == null
        ? (single == null ? _targets : [single])
        : _list.sources.where((s) => failedIds.contains(s.sourceId));
    final targets = scope
        .where((s) => !quick || s.supportsSearch)
        .toList(growable: false);
    if (targets.isEmpty) {
      _snack(quick ? '选中范围内没有配置搜索的书源' : '没有可校验的书源');
      return;
    }
    FocusScope.of(context).unfocus();
    if (single == null && _listScroll.hasClients) _listScroll.jumpTo(0);
    final service = LegadoCheckBatch();
    setState(() {
      _checking = service;
      _checkTotal = targets.length;
      _statusBanner = null;
      _lastChecks = const [];
      _pendingChecks.clear();
    });
    final options = quick
        ? LegadoCheckOptions(
            steps: LegadoCheckOptions.quick.steps,
            timeout: LegadoCheckOptions.quick.timeout,
            concurrency: _options.concurrency,
            keyword: _options.keyword,
            markGroups: false,
          )
        : _options;
    await service.run(
      targets,
      options,
      validator: quick ? null : widget.validator,
      onStart: (source) {
        if (mounted && _checking == service) {
          setState(() => _runningChecks.add(source));
        }
      },
      onResult: (source, result) {
        if (mounted && _checking == service) {
          setState(() {
            _runningChecks.remove(source);
            _pendingChecks[source] = result;
          });
        }
      },
    );
    if (mounted && _checking == service) {
      await _finishChecks(quick: quick, single: single);
    }
  }

  String _checkLabel(LegadoSourceCheckResult check, {bool brief = false}) {
    final elapsed = '${check.elapsedMs}ms';
    if (!check.ok) {
      if (check.searchMissed) return '搜索未命中 · $elapsed';
      final stage = check.stage.isEmpty ? '' : '（${check.stage}）';
      final reason = brief || check.message.isEmpty ? '' : '：${check.message}';
      final label = check.failed ? '校验失败' : check.issue!.label;
      return '$label$stage$reason';
    }
    return [
      check.stage.isEmpty ? '校验通过' : check.stage,
      elapsed,
      if (check.searchHitCount case final hits?)
        '找到 $hits 本'
      else if ((check.stage == '搜索校验' || check.stage == '域名校验') &&
          check.message.isNotEmpty)
        check.message,
    ].join(' · ');
  }

  Future<void> _finishChecks({
    bool stopped = false,
    bool quick = false,
    LegadoBookSource? single,
  }) async {
    final service = _checking;
    if (service == null) return;
    _checking = null;
    service.close();
    final results = Map.of(_pendingChecks);
    setState(() {
      _saving = true;
      _pendingChecks.clear();
      _runningChecks.clear();
    });
    try {
      final applied = results.isEmpty
          ? const <LegadoSourceCheckResult>[]
          : await _store.recordCheckResults(results);
      if (!mounted) return;
      final passed = applied.where((result) => result.ok).length;
      final empty = applied.where((r) => r.searchMissed).length;
      final failed = applied.where((r) => r.failed).length;
      final cancelled = results.values
          .where((r) => r.issue == LegadoCheckIssue.cancelled)
          .length;
      final skipped = results.length - applied.length - cancelled;
      final changed = [
        if (cancelled > 0) '，已取消 $cancelled 个',
        if (skipped > 0) '，已跳过 $skipped 个已变更书源',
      ].join();
      final uncertain = StringBuffer();
      for (final issue in [
        LegadoCheckIssue.network,
        LegadoCheckIssue.verification,
      ]) {
        final count = applied.where((r) => r.issue == issue).length;
        if (count > 0) uncertain.write('，${issue.label} $count 个');
      }
      if (single != null) {
        // The selected row may be far below the banner or leave its group
        // after checking. Keep the outcome visible without moving the list.
        final summary = cancelled > 0
            ? '已取消，保留原校验结果'
            : applied.isEmpty
            ? '书源已变更，未保存校验结果'
            : _checkLabel(applied.single, brief: true);
        _snack('「${single.bookSourceName}」$summary');
      }
      setState(() {
        _resetScope();
        if (!stopped) {
          _lastChecks = applied;
          _lastQuick = quick;
        }
        if (single != null) {
          if (_retryChecks.isNotEmpty) {
            _statusBanner =
                '「${single.bookSourceName}」${applied.single.issue!.label}';
          }
        } else if (stopped) {
          _statusBanner = '校验已停止，保留 ${applied.length} 个结果$changed';
        } else if (quick ||
            (_options.steps.length == 1 &&
                _options.steps.contains(LegadoCheckStep.search))) {
          _statusBanner =
              '搜索校验完成：命中 $passed 个，未命中 $empty 个$uncertain，失败 $failed 个$changed';
        } else {
          final misses = empty == 0 ? '' : '，搜索未命中 $empty 个';
          _statusBanner =
              '批量校验完成：共 ${applied.length} 个，可用 $passed 个$misses$uncertain，失效 $failed 个$changed';
        }
      });
    } catch (e) {
      _snack('保存校验结果失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _disableFailed(Iterable<LegadoSourceCheckResult> scope) async {
    final results = scope.toList();
    await _save(() async {
      final count = await _store.disableFailedSources(scope: results);
      _snack(count == 0 ? '当前范围没有可禁用的失效书源' : '已禁用 $count 个失效书源并归入「失效」分组');
    });
  }

  Future<void> _editGroup(List<LegadoBookSource> sources) async {
    final single = sources.length == 1;
    var group = single ? sources.first.bookSourceGroup : '';
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(single ? '编辑分组' : '修改 ${sources.length} 个书源的分组'),
        content: TextFormField(
          initialValue: group,
          onChanged: (value) => group = value,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '多个分组用逗号分隔',
            helperText: '替换已有分组，留空清除分组。',
            helperMaxLines: 2,
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, group.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (updated == null || !mounted) return;
    await _save(
      () => _store.setGroups(sources.map((s) => s.sourceId), updated),
    );
  }

  Future<void> _editDetails(LegadoBookSource source) async {
    final form = GlobalKey<FormState>();
    var name = source.bookSourceName;
    var group = source.bookSourceGroup;
    var comment = source.bookSourceComment;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('书源详情'),
        scrollable: true,
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                decoration: const InputDecoration(labelText: '名称'),
                initialValue: name,
                validator: (value) =>
                    value == null || value.trim().isEmpty ? '请输入书源名称' : null,
                onChanged: (v) => name = v,
              ),
              TextFormField(
                decoration: const InputDecoration(
                  labelText: '分组',
                  hintText: '多个分组用逗号分隔',
                ),
                initialValue: group,
                onChanged: (v) => group = v,
              ),
              TextFormField(
                decoration: const InputDecoration(labelText: '备注'),
                initialValue: comment,
                maxLines: 3,
                minLines: 1,
                onChanged: (v) => comment = v,
              ),
              const SizedBox(height: 16),
              Text('书源地址', style: Theme.of(ctx).textTheme.labelMedium),
              SelectableText(source.bookSourceUrl),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(ctx, true);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _save(
      () => _store.setDetails(
        source.sourceId,
        name: name,
        group: group,
        comment: comment,
      ),
    );
  }

  Future<void> _delete(List<LegadoBookSource> sources) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 ${sources.length} 个书源？'),
        scrollable: true,
        content: Text(
          [
            for (final source in sources.take(5)) source.bookSourceName,
            if (sources.length > 5) '另有 ${sources.length - 5} 个书源',
            '\n将同时清除这些书源的独立登录态。书架记录会保留，联网阅读需重新导入。',
          ].join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _save(() async {
      final count = await _store.removeAll(sources.map((s) => s.sourceId));
      _snack('已删除 $count 个书源');
    });
  }

  Widget _topMenu() => AppPopupMenuButton<String>(
    tooltip: '更多操作',
    enabled: !_busy,
    onSelected: (action) {
      switch (action) {
        case 'sort':
          _showSort();
        case 'settings':
          _checkSettings();
        case 'quick':
          _validate(quick: true);
        case 'export_clipboard':
          _copy(_targets);
        case 'export_file':
          _exportAllToFile();
        case 'disable_failed':
          _disableFailed(
            _targets
                .map((s) => _store.checkResultOf(s.sourceId))
                .whereType<LegadoSourceCheckResult>(),
          );
      }
    },
    itemBuilder: (_) => const [
      PopupMenuItem(value: 'sort', child: AppMenuLabel(Icons.sort, '书源排序')),
      PopupMenuItem(value: 'settings', child: AppMenuLabel(Icons.tune, '校验设置')),
      PopupMenuItem(
        value: 'quick',
        child: AppMenuLabel(LucideIcons.search, '快速校验搜索'),
      ),
      PopupMenuItem(
        value: 'export_clipboard',
        child: AppMenuLabel(LucideIcons.clipboard_copy, '导出当前列表到剪贴板'),
      ),
      PopupMenuItem(
        value: 'export_file',
        child: AppMenuLabel(LucideIcons.file_down, '导出当前列表为 JSON 文件'),
      ),
      PopupMenuItem(
        value: 'disable_failed',
        child: AppMenuLabel(LucideIcons.ban, '禁用当前列表的失效源'),
      ),
    ],
  );

  Widget _sourceMenu(LegadoBookSource source) => AppPopupMenuButton<String>(
    tooltip: '书源操作',
    enabled: !_busy,
    onSelected: (action) async {
      switch (action) {
        case 'details':
          await _editDetails(source);
        case 'rules':
          await _editRules(source: source);
        case 'duplicate':
          await _editRules(source: source, duplicate: true);
        case 'debug':
          await Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => LegadoSourceDebugPage(source: source),
            ),
          );
        case 'explore':
          await _save(
            () => _store.setExploreEnabled(
              source.sourceId,
              !source.enabledExplore,
            ),
          );
        case 'quick':
          await _validate(single: source, quick: true);
        case 'validate':
          await _validate(single: source);
        case 'qr':
          _showQrExportDialog(source);
        case 'copy':
          await _copy([source]);
        case 'clear_session':
          await _save(() async {
            await _store.clearSourceSession(source.sourceKey);
            _snack('已清除「${source.bookSourceName}」的独立 Cookie 与登录态');
          });
        case 'delete':
          await _delete([source]);
      }
    },
    itemBuilder: (_) => [
      const PopupMenuItem(
        value: 'rules',
        child: AppMenuLabel(Icons.edit_outlined, '编辑规则'),
      ),
      const PopupMenuItem(
        value: 'duplicate',
        child: AppMenuLabel(Icons.copy_outlined, '复制书源'),
      ),
      const PopupMenuItem(
        value: 'debug',
        child: AppMenuLabel(Icons.bug_report_outlined, '调试书源'),
      ),
      PopupMenuItem(
        value: 'explore',
        child: AppMenuLabel(
          Icons.explore_outlined,
          source.enabledExplore ? '关闭发现' : '开启发现',
        ),
      ),
      const PopupMenuItem(
        value: 'details',
        child: AppMenuLabel(LucideIcons.info, '书源详情'),
      ),
      if (source.supportsSearch)
        const PopupMenuItem(
          value: 'quick',
          child: AppMenuLabel(LucideIcons.search, '快速校验搜索'),
        ),
      const PopupMenuItem(
        value: 'validate',
        child: AppMenuLabel(LucideIcons.check, '按设置校验'),
      ),
      const PopupMenuItem(
        value: 'qr',
        child: AppMenuLabel(LucideIcons.qr_code, '二维码分享'),
      ),
      const PopupMenuItem(
        value: 'copy',
        child: AppMenuLabel(LucideIcons.copy, '复制 JSON'),
      ),
      const PopupMenuItem(
        value: 'clear_session',
        child: AppMenuLabel(
          LucideIcons.eraser,
          '清除独立登录态与 Cookie',
          destructive: true,
        ),
      ),
      const PopupMenuItem(
        value: 'delete',
        child: AppMenuLabel(LucideIcons.trash, '删除书源', destructive: true),
      ),
    ],
  );

  Widget _batchBar() {
    final active = _selection.isNotEmpty && !_busy;
    Widget menuLabel(IconData icon, String label) {
      final theme = Theme.of(context);
      final color = active ? theme.colorScheme.primary : theme.disabledColor;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              style: theme.textTheme.labelLarge?.copyWith(color: color),
            ),
          ],
        ),
      );
    }

    Widget action(
      IconData icon,
      String label,
      VoidCallback? onTap, {
      bool destructive = false,
    }) => TextButton(
      style: TextButton.styleFrom(
        foregroundColor: destructive
            ? Theme.of(context).colorScheme.error
            : null,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        minimumSize: const Size(48, 48),
      ),
      onPressed: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20),
          const SizedBox(height: 4),
          Text(label),
        ],
      ),
    );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (ctx, constraints) {
            final columns =
                constraints.maxWidth >=
                    MediaQuery.textScalerOf(ctx).scale(50) * 6
                ? 6
                : 3;
            return Wrap(
              children: [
                for (final child in [
                  action(
                    LucideIcons.power,
                    '启用',
                    active && _selectedEnabled < _selection.length
                        ? () => _save(
                            () => _store.setAllEnabled(_selection, true),
                          )
                        : null,
                  ),
                  action(
                    LucideIcons.ban,
                    '禁用',
                    active && _selectedEnabled > 0
                        ? () => _save(
                            () => _store.setAllEnabled(_selection, false),
                          )
                        : null,
                  ),
                  action(
                    LucideIcons.folder,
                    '分组',
                    active ? () => _editGroup(_targets) : null,
                  ),
                  AppPopupMenuButton<String>(
                    tooltip: '选择校验方式',
                    enabled: active,
                    onSelected: (v) => _validate(quick: v == 'quick'),
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'full',
                        child: AppMenuLabel(LucideIcons.check, '按设置校验'),
                      ),
                      PopupMenuItem(
                        value: 'quick',
                        child: AppMenuLabel(LucideIcons.search, '快速校验搜索'),
                      ),
                    ],
                    child: menuLabel(LucideIcons.check, '校验'),
                  ),
                  AppPopupMenuButton<String>(
                    tooltip: '选择导出方式',
                    enabled: active,
                    onSelected: (v) =>
                        v == 'copy' ? _copy(_targets) : _exportAllToFile(),
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'copy',
                        child: AppMenuLabel(
                          LucideIcons.clipboard_copy,
                          '复制所选 JSON',
                        ),
                      ),
                      PopupMenuItem(
                        value: 'file',
                        child: AppMenuLabel(
                          LucideIcons.file_down,
                          '导出所选为 JSON 文件',
                        ),
                      ),
                    ],
                    child: menuLabel(LucideIcons.file_down, '导出'),
                  ),
                  action(
                    LucideIcons.trash,
                    '删除',
                    active ? () => _delete(_targets) : null,
                    destructive: true,
                  ),
                ])
                  SizedBox(width: constraints.maxWidth / columns, child: child),
              ],
            );
          },
        ),
      ),
    );
  }

  bool get _compactHeader =>
      MediaQuery.sizeOf(context).width <
      220 + MediaQuery.textScalerOf(context).scale(18) * 7;

  Widget _searchField() {
    final palette = HomePalette.of(context);
    return TextField(
      controller: _searchCtrl,
      focusNode: _searchFocus,
      enabled: !_busy,
      textInputAction: TextInputAction.search,
      onChanged: (_) {
        if (_listScroll.hasClients) _listScroll.jumpTo(0);
        setState(_resetScope);
      },
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.search, size: 20),
        hintText: _compactHeader ? '搜索书源' : '搜索书源、域名、分组或备注',
        isDense: true,
        filled: true,
        fillColor: palette.builtInExpressive
            ? palette.searchBar
            : Theme.of(context).colorScheme.surfaceContainer,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        suffixIcon: _searchCtrl.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清空搜索',
                icon: const Icon(Icons.clear, size: 18),
                onPressed: () {
                  _searchCtrl.clear();
                  _searchFocus.requestFocus();
                  setState(_resetScope);
                },
              ),
      ),
    );
  }

  Widget _controlsSliver(List<LegadoBookSource> items) {
    if (_selecting || _checking != null || _list.sources.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox(height: 8));
    }
    final groupList = _list.groups;
    final theme = Theme.of(context);
    final palette = HomePalette.of(context);
    final useHomeChips = palette.useExpressiveLayout(context);
    final scaler = MediaQuery.textScalerOf(context);
    final groupHeight = scaler.scale(20) + 28;
    final count = _list.sources.length;
    void selectGroup(_SourceFilter group) {
      if (_listScroll.hasClients) _listScroll.jumpTo(0);
      setState(() {
        _resetScope();
        _selectedGroup = _selectedGroup == group ? _allSources : group;
      });
    }

    final controls = Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: groupHeight < HomeChip.minTapTarget
                ? HomeChip.minTapTarget
                : groupHeight,
            child: ListView.separated(
              key: const PageStorageKey('legado-manager-groups'),
              controller: _groupsScroll,
              scrollDirection: Axis.horizontal,
              itemCount: groupList.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, index) {
                final group = groupList[index];
                if (useHomeChips) {
                  return HomeChip(
                    label: group.label,
                    selected: _selectedGroup == group,
                    style: HomeChipStyle.inlineAccent,
                    onTap: _busy ? null : () => selectGroup(group),
                  );
                }
                return ChoiceChip(
                  label: Text(group.label),
                  selected: _selectedGroup == group,
                  onSelected: _busy ? null : (_) => selectGroup(group),
                );
              },
            ),
          ),
          Row(
            children: [
              Expanded(
                child: DefaultTextStyle.merge(
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  child: Wrap(
                    spacing: 10,
                    children: [
                      Text('已启用 ${_list.enabledCount} / $count'),
                      if (count != items.length) Text('筛选 ${items.length}'),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: '批量校验失效源',
                onPressed: items.isEmpty || _saving ? null : () => _validate(),
                icon: const Icon(Icons.fact_check_outlined),
              ),
              TextButton.icon(
                onPressed: items.isEmpty || _saving ? null : _toggle,
                icon: const Icon(Icons.checklist, size: 18),
                label: const Text('多选'),
              ),
            ],
          ),
        ],
      ),
    );
    // Leave space for rows when a landscape keyboard or large text leaves
    // the scroll view too short to keep the controls on screen.
    final minHeight =
        groupHeight + 2 * kMinInteractiveDimension + scaler.scale(96);
    return SliverLayoutBuilder(
      builder: (_, constraints) =>
          constraints.viewportMainAxisExtent < minHeight
          ? SliverToBoxAdapter(child: controls)
          : PinnedHeaderSliver(
              child: Material(
                color: theme.scaffoldBackgroundColor,
                child: controls,
              ),
            ),
    );
  }

  Widget _checkBanner(String message) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            message,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSecondaryContainer,
            ),
          ),
          Wrap(
            alignment: WrapAlignment.end,
            children: [
              if (_retryChecks.isNotEmpty)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _validate(quick: _lastQuick, retryFailed: true),
                  child: const Text('重试失败项'),
                ),
              if (!_lastQuick && _retryChecks.any((r) => r.failed))
                TextButton(
                  onPressed: _busy
                      ? null
                      : () =>
                            _disableFailed(_retryChecks.where((r) => r.failed)),
                  child: const Text('禁用失效源'),
                ),
              TextButton(
                onPressed: () => setState(() => _statusBanner = null),
                child: const Text('关闭'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sourceRow(LegadoBookSource source, int index, int total) {
    final url = source.sourceId;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final m3 = HomePalette.of(context).builtInExpressive;
    final running = _runningChecks.contains(source);
    final check = _pendingChecks[source] ?? _store.checkResultOf(url);
    final neutral = check != null && !check.ok && !check.failed;
    final selected = _selection.contains(url);
    final host = Uri.tryParse(source.bookSourceUrl)?.host;
    final subtitle = [
      if (source.bookSourceGroup.isNotEmpty) source.bookSourceGroup,
      if (source.bookSourceType != 0) source.typeLabel,
      if (!source.enabledExplore && source.exploreUrl.isNotEmpty) '发现已关',
      host == null || host.isEmpty ? source.bookSourceUrl : host,
    ].join(' · ');
    final shape = groupedRowShape(index, total);
    final row = ExpressiveSlide(
      key: ValueKey(url),
      enabled: !_busy && !_selecting,
      commands: [
        (
          label: '分组',
          icon: LucideIcons.folder,
          run: () => _editGroup([source]),
        ),
        (
          label: source.enabled ? '禁用' : '启用',
          icon: LucideIcons.power,
          run: () => _save(() => _store.setEnabled(url, !source.enabled)),
        ),
      ],
      child: Material(
        color: selected
            ? colors.secondaryContainer
            : colors.surfaceContainerLow,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _busy
              ? null
              : () {
                  if (_selecting) {
                    _toggle(source);
                  } else {
                    _editDetails(source);
                  }
                },
          onLongPress: _busy ? null : () => _toggle(source),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        source.bookSourceName,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: source.enabled
                              ? colors.onSurface
                              : colors.onSurfaceVariant,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (source.bookSourceComment.trim().isNotEmpty)
                        Text(
                          source.bookSourceComment,
                          style: theme.textTheme.bodySmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (source.bookSourceGroup.isEmpty &&
                          !_selecting &&
                          _checking == null)
                        TextButton.icon(
                          onPressed: _busy ? null : () => _editGroup([source]),
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.label_outline, size: 16),
                          label: const Text('分组'),
                        ),
                      if (running)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '正在校验',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.primary,
                            ),
                          ),
                        )
                      else if (check != null)
                        Container(
                          margin: const EdgeInsets.only(top: 4),
                          padding: m3
                              ? const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                )
                              : null,
                          decoration: m3
                              ? BoxDecoration(
                                  color: neutral
                                      ? colors.surfaceContainerHighest
                                      : check.ok
                                      ? colors.primaryContainer
                                      : colors.errorContainer,
                                  borderRadius: BorderRadius.circular(8),
                                )
                              : null,
                          child: Text(
                            _checkLabel(check),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: switch ((m3, check.ok)) {
                                _ when neutral => colors.onSurfaceVariant,
                                (true, true) => colors.onPrimaryContainer,
                                (true, false) => colors.onErrorContainer,
                                (false, false) => colors.error,
                                (false, true) =>
                                  theme.brightness == Brightness.dark
                                      ? Colors.teal.shade200
                                      : Colors.teal.shade800,
                              },
                            ),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
                if (running)
                  const Padding(
                    padding: EdgeInsets.all(14),
                    child: SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else if (_selecting)
                  Checkbox(
                    value: selected,
                    onChanged: _busy ? null : (_) => _toggle(source),
                  )
                else ...[
                  Switch(
                    value: source.enabled,
                    onChanged: _busy
                        ? null
                        : (v) => _save(() => _store.setEnabled(url, v)),
                  ),
                  _sourceMenu(source),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return _selecting ? MergeSemantics(child: row) : row;
  }

  Widget _empty() {
    final empty = _list.sources.isEmpty;
    final m3 = HomePalette.of(context).builtInExpressive;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            empty ? Icons.library_books_outlined : Icons.search_off,
            size: 46,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            empty
                ? '还没有书源'
                : m3
                ? '没有符合筛选条件的书源'
                : '没有匹配的书源',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (empty) ...[
            const SizedBox(height: 6),
            const Text(
              '点击右上角「+」从文件、剪贴板、网络或二维码图片导入 Legado 书源。',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _importFromUrlDialog,
                  icon: const Icon(Icons.link),
                  label: const Text('网络 URL 导入'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _importFromClipboard,
                  icon: const Icon(Icons.content_paste),
                  label: const Text('剪贴板导入'),
                ),
              ],
            ),
          ] else
            TextButton(
              onPressed: _busy ? null : () => setState(_resetFilters),
              child: Text(m3 ? '重置筛选' : '清除筛选'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading || _loadFailure != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('书源')),
        body: SafeArea(
          child: Center(
            child: _loading
                ? const CircularProgressIndicator()
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_loadFailure!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: () {
                            setState(() => _loading = true);
                            unawaited(_loadSources());
                          },
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      );
    }
    final items = _filteredSources;
    final checking = _checking != null;
    final showCount = checking || _selecting;
    final showSearch = _searching && !showCount;
    final all = _selection.length == items.length;
    void cancel() {
      if (checking) {
        _finishChecks(stopped: true);
      } else if (showSearch) {
        _toggleSearch();
      } else {
        setState(_resetScope);
      }
    }

    return PopScope<Object?>(
      canPop: !showCount && !showSearch,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_saving) cancel();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: showCount
              ? IconButton(
                  tooltip: checking ? '停止校验' : '取消多选',
                  onPressed: _saving ? null : cancel,
                  icon: const Icon(Icons.close),
                )
              : showSearch
              ? IconButton(
                  tooltip: '关闭搜索',
                  onPressed: _saving ? null : _toggleSearch,
                  icon: const Icon(Icons.arrow_back),
                )
              : null,
          titleSpacing: showCount || showSearch ? 4 : null,
          title: showCount
              ? FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    checking
                        ? '校验 ${_pendingChecks.length}/$_checkTotal'
                        : '已选 ${_selection.length} 个',
                    maxLines: 1,
                  ),
                )
              : showSearch
              ? _searchField()
              : Text(
                  _compactHeader ? '书源' : 'Legado 书源',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          actions: [
            if (checking)
              TextButton(onPressed: cancel, child: const Text('停止'))
            else if (_selecting) ...[
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(
                        () => _replaceSelection(all ? const [] : items),
                      ),
                child: Text(all ? '清空' : '全选'),
              ),
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                        for (final s in items) {
                          _invertSelection(s);
                        }
                      }),
                child: const Text('反选'),
              ),
            ] else ...[
              if (!showSearch && _list.sources.isNotEmpty)
                IconButton(
                  tooltip: '搜索书源',
                  onPressed: _saving ? null : _toggleSearch,
                  icon: const Icon(Icons.search),
                ),
              if (!showSearch)
                IconButton(
                  tooltip: '导入书源',
                  onPressed: _saving ? null : _showImportMenu,
                  icon: const Icon(Icons.add),
                ),
              _topMenu(),
            ],
          ],
          bottom: checking || _saving
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(4),
                  child: LinearProgressIndicator(
                    value: checking
                        ? _pendingChecks.length / _checkTotal
                        : null,
                  ),
                )
              : null,
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 840),
              child: CustomScrollView(
                controller: _listScroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  _controlsSliver(items),
                  if (_statusBanner case final message?)
                    SliverToBoxAdapter(child: _checkBanner(message)),
                  if (items.isEmpty)
                    SliverToBoxAdapter(child: _empty())
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      sliver: SliverList.separated(
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 2),
                        itemBuilder: (_, index) =>
                            _sourceRow(items[index], index, items.length),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: _selecting && !checking ? _batchBar() : null,
      ),
    );
  }
}

class _ImportTextDialog extends StatefulWidget {
  const _ImportTextDialog({required this.manual});

  final bool manual;

  @override
  State<_ImportTextDialog> createState() => _ImportTextDialogState();
}

class _ImportTextDialogState extends State<_ImportTextDialog> {
  final _input = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final previous = _input.value;
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || _input.value != previous) return;
      final text = clip?.text?.trim() ?? '';
      if (text.isEmpty) {
        setState(() => _error = '剪贴板里没有文字');
        return;
      }
      final range = previous.selection.isValid
          ? previous.selection
          : TextSelection.collapsed(offset: previous.text.length);
      _input.value = TextEditingValue(
        text: previous.text.replaceRange(range.start, range.end, text),
        selection: TextSelection.collapsed(offset: range.start + text.length),
      );
      setState(() => _error = null);
    } on PlatformException {
      if (mounted) setState(() => _error = '无法读取剪贴板，请手动粘贴');
    }
  }

  void _submit() {
    final text = _input.text.trim();
    if (text.isEmpty) {
      setState(() => _error = widget.manual ? '请输入书源内容' : '请输入书源链接');
      return;
    }
    Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.manual ? '手动输入书源内容' : '网络导入'),
      scrollable: true,
      content: TextField(
        controller: _input,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        minLines: widget.manual ? 4 : 1,
        maxLines: widget.manual ? 8 : 1,
        keyboardType: widget.manual
            ? TextInputType.multiline
            : TextInputType.url,
        textInputAction: widget.manual
            ? TextInputAction.newline
            : TextInputAction.done,
        onSubmitted: widget.manual ? null : (_) => _submit(),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        decoration: InputDecoration(
          hintText: widget.manual ? '书源 JSON 或链接' : '输入书源链接',
          helperText: widget.manual
              ? '可在预览前修改粘贴的内容'
              : '支持 HTTP、HTTPS、legado 和 yuedu 链接',
          helperMaxLines: 3,
          errorText: _error,
          errorMaxLines: 2,
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            tooltip: '从剪贴板粘贴',
            onPressed: _paste,
            icon: const Icon(Icons.content_paste),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('预览')),
      ],
    );
  }
}
