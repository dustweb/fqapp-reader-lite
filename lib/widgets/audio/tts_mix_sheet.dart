import 'package:material_ui/material_ui.dart';

import '../../services/ai_reading/ai_client.dart' show AiNetworkException;
import '../../services/narration_mix.dart';
import '../../services/reader_ai_features.dart';
import '../../services/system_tts.dart';
import '../home/home_design.dart';
import '../home/home_sheet.dart';
import '../wenku/wenku_overlay.dart' show confirmArchiveAction;

Future<void> showTtsMixSheet(BuildContext context, SystemTtsPlayback tts) =>
    showHomeSheet<void>(
      context: context,
      title: '背景音乐与音效',
      children: [_MixPanel(tts)],
    );

class _MixPanel extends StatefulWidget {
  const _MixPanel(this.tts);
  final SystemTtsPlayback tts;
  @override
  State<_MixPanel> createState() => _MixPanelState();
}

class _MixPanelState extends State<_MixPanel> {
  SystemTtsPlayback get tts => widget.tts;
  late NarrationMix value = tts.mix;
  ReaderAiRequestCancellation? request;
  String? message;

  @override
  void dispose() {
    request?.cancel();
    super.dispose();
  }

  Future<void> _apply(NarrationMix mix) async {
    if (!mounted || tts.closed) return;
    setState(() {
      value = mix;
      message = null;
    });
    try {
      await tts.setMix(mix);
    } catch (_) {
      if (mounted) setState(() => message = '未能保存本书配乐');
    }
  }

  Future<void> _suggest() async {
    if (request != null || tts.closed) return;
    final chapter = tts.speechId;
    final text = tts.spokenText;
    final end = tts.spokenOffset;
    final excerpt = NarrationMix.excerpt(text, end);
    if (excerpt.isEmpty) {
      setState(() => message = '请先听几句，再根据上文匹配。');
      return;
    }
    bool valid() =>
        mounted &&
        !tts.closed &&
        tts.speechId == chapter &&
        tts.spokenText == text &&
        tts.spokenOffset >= end;
    final ok = await confirmArchiveAction(
      context,
      title: '为当前场景匹配声音？',
      message:
          '将当前位置之前的 ${excerpt.runes.length} 个字符发送给「人物卡提取」配置的服务商，可能产生费用。本次仅发送一次，结果会自动应用到本书。不会发送音频。',
      destructive: false,
      confirmLabel: '发送并匹配',
    );
    if (!mounted || !ok) return;
    if (!valid()) {
      setState(() => message = '播放位置已变化，未发送');
      return;
    }
    final token = ReaderAiRequestCancellation();
    setState(() {
      request = token;
      message = null;
    });
    try {
      final mix = await ReaderAiFeaturesStore.instance.matchNarrationScene(
        bookId: tts.book.bookId,
        chapterId: chapter,
        mix: value,
        excerpt: excerpt,
        canSend: valid,
        cancellation: token,
      );
      if (!mounted || token.isCancelled) return;
      if (!valid()) {
        setState(() => message = '已切换章节或回退，未应用');
        return;
      }
      await _apply(mix);
    } on AiNetworkException catch (e) {
      if (mounted && !token.isCancelled) setState(() => message = e.message);
    } catch (_) {
      if (mounted && !token.isCancelled) {
        setState(() => message = '匹配失败，已保留原设置。请检查服务商配置。');
      }
    } finally {
      if (mounted && request == token) setState(() => request = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    Widget layer<T>(
      String title,
      List<T> options,
      T selected,
      String Function(T) label,
      double volume,
      NarrationMix Function(T) choose,
      NarrationMix Function(double) gain,
    ) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(color: p.ink, fontWeight: FontWeight.w600),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final v in options)
                ChoiceChip(
                  label: Text(label(v)),
                  selected: selected == v,
                  onSelected: request == null ? (_) => _apply(choose(v)) : null,
                ),
            ],
          ),
          Row(
            children: [
              Text('音量', style: TextStyle(color: p.muted)),
              Expanded(
                child: Slider(
                  value: volume,
                  divisions: 30,
                  max: .6,
                  activeColor: p.accentText,
                  onChanged: request != null || selected == options.first
                      ? null
                      : (n) => setState(() => value = gain(n)),
                  onChangeEnd: (n) => _apply(gain(n)),
                ),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  '${(volume * 100).round()}%',
                  style: TextStyle(color: p.ink),
                ),
              ),
            ],
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        layer<Score>(
          '背景音乐',
          Score.values,
          value.score,
          (v) => v.label,
          value.musicVolume,
          (v) => value.copyWith(score: v),
          (n) => value.copyWith(musicVolume: n),
        ),
        layer<Ambience>(
          '环境音效',
          Ambience.values,
          value.effect,
          (v) => v.label,
          value.effectVolume,
          (v) => value.copyWith(effect: v),
          (n) => value.copyWith(effectVolume: n),
        ),
        Text(
          '按书保存，随朗读暂停。按分钟定时结束前 30 秒渐弱。',
          style: TextStyle(color: p.muted, fontSize: 13),
        ),
        if (message != null)
          Text(message!, style: TextStyle(color: p.accentText)),
        ListenableBuilder(
          listenable: tts,
          builder: (context, _) {
            final error = tts.mixError;
            if (error == null || tts.closed) return const SizedBox.shrink();
            return Row(
              children: [
                Expanded(
                  child: Text(error, style: TextStyle(color: p.accentText)),
                ),
                TextButton(
                  onPressed: request == null ? () => _apply(value) : null,
                  child: const Text('重试'),
                ),
              ],
            );
          },
        ),
        TextButton(
          onPressed: request == null
              ? _suggest
              : () {
                  request?.cancel();
                  setState(() => request = null);
                },
          child: Text(request == null ? 'AI 匹配当前场景' : '取消匹配'),
        ),
      ],
    );
  }
}
