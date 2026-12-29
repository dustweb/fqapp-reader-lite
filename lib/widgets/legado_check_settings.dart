import 'package:material_ui/material_ui.dart';

import '../services/legado_source_probe.dart';

class LegadoCheckSettings extends StatefulWidget {
  const LegadoCheckSettings({super.key, required this.options});
  final LegadoCheckOptions options;

  @override
  State<LegadoCheckSettings> createState() => _LegadoCheckSettingsState();
}

class _LegadoCheckSettingsState extends State<LegadoCheckSettings> {
  late final _steps = {...widget.options.steps};
  late var _mark = widget.options.markGroups;
  late var _keyword = widget.options.keyword;
  late var _concurrency = widget.options.concurrency.toString();
  late var _timeout = widget.options.timeout.inSeconds.toString();
  String? _error;
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final next = LegadoCheckOptions(
        steps: _steps,
        markGroups: _mark,
        keyword: _keyword.trim(),
        concurrency: int.tryParse(_concurrency) ?? 0,
        timeout: Duration(seconds: int.tryParse(_timeout) ?? 0),
      );
      await next.save();
      if (mounted) Navigator.pop(context, next);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is FormatException ? error.message : error.toString();
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('校验设置'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 6,
            children: [
              for (final step in LegadoCheckStep.values)
                FilterChip(
                  label: Text(step.label),
                  selected: _steps.contains(step),
                  onSelected: (value) => setState(() {
                    if (value) {
                      _steps.add(step);
                    } else {
                      _steps.remove(step);
                    }
                  }),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '未勾选入口时自动选择搜索或发现。校验正文会先获取目录。快速校验只搜索，限时 15 秒。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextFormField(
            initialValue: _keyword,
            decoration: const InputDecoration(
              labelText: '关键词',
              hintText: '优先书源配置，否则用“我的”',
            ),
            onChanged: (v) => _keyword = v,
          ),
          const SizedBox(height: 16),
          TextFormField(
            initialValue: _concurrency,
            decoration: const InputDecoration(
              labelText: '并发书源数',
              helperText: '1–64',
            ),
            keyboardType: TextInputType.number,
            onChanged: (v) => _concurrency = v,
          ),
          const SizedBox(height: 16),
          TextFormField(
            initialValue: _timeout,
            decoration: const InputDecoration(
              labelText: '单源超时',
              helperText: '1–600 秒',
            ),
            keyboardType: TextInputType.number,
            onChanged: (v) => _timeout = v,
          ),
          const SizedBox(height: 6),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('按失败阶段标记分组'),
            subtitle: const Text('复测通过后清除对应标记，不自动禁用。'),
            value: _mark,
            onChanged: (v) => setState(() => _mark = v),
          ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
