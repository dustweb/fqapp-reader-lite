import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../services/legado_source_io.dart';
import '../services/legado_source_store.dart';

typedef LegadoImportSelection = ({
  List<LegadoImportRow> rows,
  LegadoImportOptions options,
});

enum _ImportStatus {
  added('新增'),
  updated('更新'),
  unchanged('同版本'),
  older('较旧');

  const _ImportStatus(this.label);
  final String label;

  static _ImportStatus of(LegadoImportRow row) {
    final local = row.local;
    if (local == null) return added;
    if (row.selectedByDefault) return updated;
    return row.incoming.lastUpdateTime == local.lastUpdateTime
        ? unchanged
        : older;
  }
}

/// File, clipboard, network and QR imports share one confirmation boundary.
/// Dismissing the sheet cancels pending downloads and never touches the store.
Future<LegadoImportSelection?> showLegadoImportPreview(
  BuildContext context, {
  required Future<String> Function() read,
}) {
  // Keep the caller's HTTP client scope across the modal route builder.
  final client = http.Client();
  return showModalBottomSheet<LegadoImportSelection>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: _PreviewSheet(read: read, client: client),
    ),
  );
}

class _PreviewSheet extends StatefulWidget {
  const _PreviewSheet({required this.read, required this.client});
  final Future<String> Function() read;
  final http.Client client;

  @override
  State<_PreviewSheet> createState() => _PreviewSheetState();
}

class _PreviewSheetState extends State<_PreviewSheet> {
  final _selected = <String>{};
  LegadoSourcePreview? _preview;
  String? _origin;
  List<LegadoImportRow> _rows = const [];
  final _byStatus = <_ImportStatus, List<LegadoImportRow>>{};
  _ImportStatus? _filter;
  bool _keepName = true;
  bool _keepGroup = true;
  bool _keepEnabled = true;
  String _group = '';
  bool _append = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    widget.client.close();
    super.dispose();
  }

  Future<void> _load() async {
    if (_error != null) {
      setState(() {
        _error = null;
        _origin = null;
      });
    }
    try {
      final text = await widget.read();
      if (!mounted) return;
      // Keep request paths, credentials and subscription parameters private.
      final target = LegadoSourceIo.unwrap(
        text.trim().replaceFirst(RegExp(r'^\uFEFF'), ''),
      );
      if (RegExp(r'^https?://', caseSensitive: false).hasMatch(target)) {
        final host = Uri.tryParse(target)?.host;
        if (host != null && host.isNotEmpty) setState(() => _origin = host);
      }
      final result = await LegadoSourceIo.preview(
        text,
        client: widget.client,
        cancelled: () => !mounted,
      );
      if (!mounted) return;
      final rows = LegadoSourceStore.instance.prepareImport(result.sources);
      setState(() {
        _preview = result;
        _rows = rows;
        for (final row in rows) {
          (_byStatus[_ImportStatus.of(row)] ??= []).add(row);
          if (row.selectedByDefault) _selected.add(row.incoming.bookSourceUrl);
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = switch (error) {
            FormatException() => error.message,
            http.ClientException() => error.message,
            _ => error,
          };
        });
      }
    }
  }

  Widget _filters() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
    child: Row(
      children: [
        for (final status in <_ImportStatus?>[null, ..._ImportStatus.values])
          if (status == null || _byStatus.containsKey(status))
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(
                  status == null
                      ? '全部 ${_rows.length}'
                      : '${status.label} ${_byStatus[status]!.length}',
                ),
                selected: _filter == status,
                onSelected: (selected) =>
                    setState(() => _filter = selected ? status : null),
              ),
            ),
      ],
    ),
  );

  void _confirm() {
    Navigator.pop<LegadoImportSelection>(context, (
      rows: [
        for (final row in _rows)
          if (_selected.contains(row.incoming.bookSourceUrl)) row,
      ],
      options: LegadoImportOptions(
        keepName: _keepName,
        keepGroup: _keepGroup,
        keepEnabled: _keepEnabled,
        group: _group,
        appendGroup: _append,
      ),
    ));
  }

  Widget _actions(List<LegadoImportRow> visible) {
    final urls = visible.map((row) => row.incoming.bookSourceUrl);
    final count = _filter == null
        ? _selected.length
        : urls.where(_selected.contains).length;
    final all = count == visible.length;
    final hidden = _selected.length - count;
    void toggle() {
      setState(() {
        if (all) {
          _selected.removeAll(urls);
        } else {
          _selected.addAll(urls);
        }
      });
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hidden > 0)
            Text(
              '其他分类已选 $hidden 个，将一起导入',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            children: [
              if (visible.isNotEmpty)
                MergeSemantics(
                  child: InkWell(
                    onTap: toggle,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Checkbox(
                          tristate: true,
                          value: all || count == 0 ? all : null,
                          onChanged: (_) => toggle(),
                        ),
                        Text(_filter == null ? '全选' : '全选当前'),
                      ],
                    ),
                  ),
                ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: FilledButton(
                      onPressed: _selected.isEmpty ? null : _confirm,
                      child: Text('导入 (${_selected.length})'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = _preview;
    final rows = _byStatus[_filter] ?? _rows;
    final added = _byStatus[_ImportStatus.added]?.length ?? 0;
    final updates = _byStatus[_ImportStatus.updated]?.length ?? 0;
    final hasLocal = _rows.length > added;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .78,
        child: Column(
          children: [
            Expanded(
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('导入书源', style: theme.textTheme.titleLarge),
                          if (_origin != null)
                            Text(
                              _origin!,
                              style: theme.textTheme.bodySmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          const SizedBox(height: 10),
                          if (_error != null) ...[
                            Text(
                              '导入失败，$_error',
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                            TextButton(
                              onPressed: _load,
                              child: const Text('重试'),
                            ),
                          ] else if (preview == null) ...[
                            const LinearProgressIndicator(),
                            const SizedBox(height: 12),
                            const Text('正在读取书源…'),
                          ] else ...[
                            Text(
                              '新增 $added · 更新 $updates · 跳过 ${preview.skipped}',
                              style: theme.textTheme.titleSmall,
                            ),
                            if (hasLocal)
                              const Text('按地址匹配，默认只勾选新增或更新时间较新的书源。'),
                            for (final reason in preview.skippedReasons.entries)
                              Text(
                                '${reason.key} · ${reason.value}',
                                style: theme.textTheme.bodySmall,
                              ),
                            if (rows.isEmpty)
                              const Text('没有可导入的 Legado 书源，请检查内容。'),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (rows.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: ExpansionTile(
                        title: const Text('导入设置'),
                        children: [
                          if (hasLocal) ...[
                            SwitchListTile(
                              title: const Text('保留本地名称'),
                              value: _keepName,
                              onChanged: (v) => setState(() => _keepName = v),
                            ),
                            SwitchListTile(
                              title: const Text('保留本地分组'),
                              value: _keepGroup,
                              onChanged: (v) => setState(() => _keepGroup = v),
                            ),
                            SwitchListTile(
                              title: const Text('保留启用和发现开关'),
                              value: _keepEnabled,
                              onChanged: (v) =>
                                  setState(() => _keepEnabled = v),
                            ),
                          ],
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: TextFormField(
                              initialValue: _group,
                              decoration: const InputDecoration(
                                labelText: '统一分组（可选）',
                                hintText: '多个分组用逗号分隔',
                              ),
                              onChanged: (value) =>
                                  setState(() => _group = value),
                            ),
                          ),
                          if (_group.trim().isNotEmpty)
                            SwitchListTile(
                              title: const Text('追加到已有分组'),
                              subtitle: const Text('关闭时将替换分组'),
                              value: _append,
                              onChanged: (v) => setState(() => _append = v),
                            ),
                        ],
                      ),
                    ),
                    if (_byStatus.length > 1)
                      PinnedHeaderSliver(
                        child: ColoredBox(
                          color:
                              theme.bottomSheetTheme.modalBackgroundColor ??
                              theme.bottomSheetTheme.backgroundColor ??
                              theme.colorScheme.surfaceContainerLow,
                          child: _filters(),
                        ),
                      ),
                    const SliverToBoxAdapter(child: Divider(height: 1)),
                    SliverList.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        final source = row.incoming;
                        final url = source.bookSourceUrl;
                        final local = row.local;
                        return CheckboxListTile(
                          key: ValueKey('preview-$url'),
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _selected.contains(url),
                          title: Text(
                            source.bookSourceName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            local != null &&
                                    local.bookSourceName !=
                                        source.bookSourceName
                                ? '本地：${local.bookSourceName}\n$url'
                                : url,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          secondary: Text(
                            _ImportStatus.of(row).label,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          onChanged: (include) => setState(() {
                            if (include == true) {
                              _selected.add(url);
                            } else {
                              _selected.remove(url);
                            }
                          }),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            _actions(rows),
          ],
        ),
      ),
    );
  }
}
