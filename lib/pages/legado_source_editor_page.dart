import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';
import '../services/legado_source_editor.dart';
import '../services/legado_source_store.dart';
import 'legado_source_debug_page.dart';

class LegadoSourceEditorPage extends StatefulWidget {
  const LegadoSourceEditorPage({
    super.key,
    this.source,
    this.duplicate = false,
  });
  final LegadoBookSource? source;
  final bool duplicate;

  @override
  State<LegadoSourceEditorPage> createState() => _LegadoSourceEditorPageState();
}

class _LegadoSourceEditorPageState extends State<LegadoSourceEditorPage> {
  final _json = TextEditingController();
  late LegadoSourceDraft _draft;
  String _section = '基本';
  bool _raw = false;
  bool _saving = false;
  String? _error;

  LegadoBookSource? get _original => widget.duplicate ? null : widget.source;

  @override
  void initState() {
    super.initState();
    final source =
        widget.source ??
        const LegadoBookSource(bookSourceName: '', bookSourceUrl: '');
    _draft = LegadoSourceDraft(source.toJson());
    if (widget.duplicate) {
      final installed = LegadoSourceStore.instance.sources
          .map((s) => s.bookSourceUrl)
          .toSet();
      final base = '${source.bookSourceUrl}#copy';
      var address = base;
      var suffix = 1;
      while (installed.contains(address)) {
        address = '$base${++suffix}';
      }
      _draft.data['bookSourceName'] =
          '${source.bookSourceName} 副本${suffix == 1 ? '' : suffix}';
      _draft.data['bookSourceUrl'] = address;
    }
  }

  @override
  void dispose() {
    _json.dispose();
    super.dispose();
  }

  String _message(Object error) {
    if (error is FormatException) {
      final offset = error.offset;
      if (offset != null && error.source is String) {
        final line = (error.source as String)
            .substring(0, offset)
            .split('\n')
            .length;
        return 'JSON 第 $line 行格式错误，${error.message}';
      }
      return error.message;
    }
    return error is StateError ? error.message : error.toString();
  }

  LegadoSourceDraft _read() =>
      _raw ? LegadoSourceDraft.parse(_json.text) : _draft;

  void _toggleJson({bool formatOnly = false}) {
    try {
      final next = _read();
      if (formatOnly) next.validate();
      if (!_raw || formatOnly) _json.text = next.pretty();
      setState(() {
        _draft = next;
        _error = null;
        if (!formatOnly) _raw = !_raw;
      });
      if (formatOnly) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('JSON 格式正确')));
      }
    } catch (error) {
      setState(() => _error = _message(error));
    }
  }

  Future<void> _submit({bool debug = false}) async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    try {
      var source = _read().source();
      final old = _original;
      final changedUrl =
          old != null && source.bookSourceUrl != old.bookSourceUrl;
      if (debug) {
        if (!changedUrl && old != null) {
          source = source.copyWith(variantName: old.variantName);
        }
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => LegadoSourceDebugPage(source: source),
          ),
        );
        return;
      }
      if (changedUrl) {
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('地址已更改'),
            content: const Text('将另存为新书源，原书源及书架记录继续保留。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('返回编辑'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('另存'),
              ),
            ],
          ),
        );
        if (confirm != true || !mounted) return;
      }
      setState(() => _saving = true);
      if (source.lastUpdateTime == (widget.source?.lastUpdateTime ?? 0)) {
        source = source.copyWith(
          lastUpdateTime: DateTime.now().millisecondsSinceEpoch,
        );
      }
      await LegadoSourceStore.instance.saveEdited(source, original: old);
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = _message(error);
        });
      }
    }
  }

  Widget _field(String key, String label) {
    final value = _draft.get(_section, key);
    final fieldKey = ValueKey('source-$_section-$key');
    if (LegadoSourceDraft.switches.contains(key)) {
      return SwitchListTile(
        key: fieldKey,
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        subtitle: Text(key),
        value: value == true,
        onChanged: (v) => setState(() => _draft.set(_section, key, v)),
      );
    }
    final numeric = LegadoSourceDraft.numbers.contains(key);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        key: fieldKey,
        initialValue: value?.toString() ?? '',
        autocorrect: false,
        enableSuggestions: false,
        minLines: 1,
        maxLines: numeric ? 1 : 7,
        keyboardType: numeric
            ? const TextInputType.numberWithOptions(signed: true)
            : TextInputType.multiline,
        decoration: InputDecoration(
          labelText: label,
          helperText: key,
          alignLabelWithHint: true,
          border: const OutlineInputBorder(),
        ),
        onChanged: (text) => _draft.set(_section, key, text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fields = sourceEditorSections[_section]!;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.duplicate
              ? '复制书源'
              : widget.source == null
              ? '新建书源'
              : '编辑书源',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '调试书源',
            onPressed: _saving ? null : () => _submit(debug: true),
            icon: const Icon(Icons.bug_report_outlined),
          ),
          TextButton(
            onPressed: _saving ? null : _submit,
            child: const Text('保存'),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  for (final section in ['JSON', ...sourceEditorSections.keys])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(section),
                        selected: _raw
                            ? section == 'JSON'
                            : section == _section,
                        onSelected: _saving
                            ? null
                            : (selected) {
                                if (!selected) return;
                                FocusScope.of(context).unfocus();
                                if (_raw || section == 'JSON') _toggleJson();
                                if (!_raw && section != 'JSON') {
                                  setState(() => _section = section);
                                }
                              },
                      ),
                    ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  _error!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_saving) const LinearProgressIndicator(),
            Expanded(
              child: _raw
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        children: [
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              icon: const Icon(Icons.check),
                              label: const Text('校验并格式化'),
                              onPressed: () => _toggleJson(formatOnly: true),
                            ),
                          ),
                          Expanded(
                            child: TextField(
                              key: const ValueKey('source-json'),
                              controller: _json,
                              expands: true,
                              maxLines: null,
                              minLines: null,
                              textAlignVertical: TextAlignVertical.top,
                              autocorrect: false,
                              enableSuggestions: false,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 14,
                              ),
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                hintText: '填写单个书源 JSON 对象',
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView(
                      key: PageStorageKey(_section),
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                      children: [
                        for (final field in fields.entries)
                          _field(field.key, field.value),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
