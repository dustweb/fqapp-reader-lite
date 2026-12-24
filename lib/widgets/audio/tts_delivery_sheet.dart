part of 'tts_live_control_sheet.dart';

/// Changes are staged on the parent sheet's draft until the user taps 应用.
class _DeliverySheet extends StatefulWidget {
  const _DeliverySheet(this.script, this.tts);
  final NarrationRoles script;
  final SystemTtsPlayback tts;

  @override
  State<_DeliverySheet> createState() => _DeliverySheetState();
}

class _DeliverySheetState extends State<_DeliverySheet> {
  String name = NarrationRoles.narrator;

  @override
  Widget build(BuildContext context) {
    final script = widget.script;
    final p = HomePalette.of(context);
    final d = script.deliveryFor(name) ?? const RoleDelivery();
    void update({
      SpeechMood? mood,
      double? pitch,
      double? speed,
      double? volume,
    }) {
      setState(
        () => script.deliveries[name] = RoleDelivery(
          mood: mood ?? d.mood,
          pitch: pitch ?? d.pitch,
          speed: speed ?? d.speed,
          volume: volume ?? d.volume,
        ),
      );
    }

    Widget factor(
      String title,
      double value,
      ValueChanged<double> change, {
      bool volume = false,
    }) => Row(
      children: [
        Text(title, style: TextStyle(color: p.ink)),
        Expanded(
          child: Slider(
            min: volume ? .2 : .6,
            max: volume ? 1 : 1.5,
            divisions: volume ? 16 : 18,
            value: value,
            onChanged: change,
            activeColor: p.accentText,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            '${(value * 100).round()}%',
            style: TextStyle(color: p.ink),
          ),
        ),
      ],
    );
    return HomeSheetFrame(
      title: '角色语气与音量',
      headerAction: TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('完成'),
      ),
      children: [
        DropdownButton<String>(
          isExpanded: true,
          value: name,
          items: [
            for (final n in [NarrationRoles.narrator, ...script.cast])
              DropdownMenuItem(
                value: n,
                child: Text(
                  n == NarrationRoles.fallback ? '默认对话' : n,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (n) {
            if (n != null) setState(() => name = n);
          },
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final mood in SpeechMood.values)
              ChoiceChip(
                label: Text(mood.label),
                selected: d.mood == mood,
                onSelected: (_) => update(mood: mood),
              ),
          ],
        ),
        Text(
          d.mood == SpeechMood.automatic
              ? '按本句标点和关键词微调语速和音调，在本地处理。'
              : '以当前朗读设置为基础，叠加所选语气。',
          style: TextStyle(color: p.muted, fontSize: 13),
        ),
        factor('语速', d.speed, (v) => update(speed: v)),
        factor('音调', d.pitch, (v) => update(pitch: v)),
        factor('音量', d.volume, (v) => update(volume: v), volume: true),
        if (widget.tts.supportsBalance)
          SettingsPresentation(
            child: AudioSettingsCard(
              child: SettingsRow(
                icon: LucideIcons.audio_lines,
                title: '自动均衡音量',
                subtitle: '根据引擎返回的音频降低过响的音色，下一句生效。无音频数据时沿用手动音量。',
                trailing: SettingsSwitch(
                  semanticLabel: '自动均衡音量',
                  value: script.balance,
                  onChanged: (v) => setState(() => script.balance = v),
                ),
              ),
            ),
          ),
        TextButton(
          onPressed: () => setState(() => script.deliveries.remove(name)),
          child: const Text('恢复当前角色默认值'),
        ),
        Text(
          '返回多角色朗读后，点「应用」保存到本书。',
          style: TextStyle(color: p.muted, fontSize: 13),
        ),
      ],
    );
  }
}
