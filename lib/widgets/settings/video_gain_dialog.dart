import 'package:material_ui/material_ui.dart';

import '../../services/desktop_volume_boost.dart';

Future<void> showVideoGainDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (_) => const _VideoGainDialog(),
);

class _VideoGainDialog extends StatefulWidget {
  const _VideoGainDialog();

  @override
  State<_VideoGainDialog> createState() => _VideoGainDialogState();
}

class _VideoGainDialogState extends State<_VideoGainDialog> {
  final _input = TextEditingController(
    text: '${DesktopVideoGain.instance.value}',
  );
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _input.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _input.text.length,
    );
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  int? get _db {
    final text = _input.text.trim();
    if (!RegExp(r'^[0-9]{1,2}$').hasMatch(text)) return null;
    final db = int.parse(text);
    return db <= DesktopVideoGain.maxDb ? db : null;
  }

  Future<void> _save() async {
    if (_saving) return;
    final db = _db;
    if (db == null) {
      setState(() => _error = '请输入 0～${DesktopVideoGain.maxDb} 的整数');
      return;
    }
    setState(() => _saving = true);
    final route = ModalRoute.of(context);
    final preference = DesktopVideoGain.instance;
    final saved = await preference.save(db);
    final applied =
        saved &&
        await preference.playersApplied.timeout(
          const Duration(seconds: 3),
          onTimeout: () => false,
        );
    if (!mounted) return;
    if (applied && route?.isCurrent == true) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _error = !saved
            ? '保存失败，请重试'
            : applied
            ? null
            : '已保存，部分播放器未确认生效，请重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) =>
      PopScope(canPop: !_saving, child: _dialog(context));

  Widget _dialog(BuildContext context) => AlertDialog(
    title: const Text('音量增强'),
    scrollable: true,
    content: SizedBox(
      width: 340,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('保存后对当前和后续视频生效。建议从 +3 dB 开始，出现破音时请调低或关闭。'),
          const SizedBox(height: 20),
          TextField(
            key: const ValueKey('video-gain-input'),
            controller: _input,
            enabled: !_saving,
            autofocus: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: '增益（0～${DesktopVideoGain.maxDb}）',
              suffixText: 'dB',
              errorText: _error,
            ),
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final db in const [0, 3, 6, 9, DesktopVideoGain.maxDb])
                ChoiceChip(
                  label: Text(db == 0 ? '关闭' : '+$db'),
                  selected: _db == db,
                  showCheckmark: false,
                  onSelected: _saving
                      ? null
                      : (_) => setState(() {
                          _input.text = '$db';
                          _error = null;
                        }),
                ),
            ],
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _saving ? null : _save, child: const Text('保存')),
    ],
  );
}
