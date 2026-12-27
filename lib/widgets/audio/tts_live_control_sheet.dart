import 'dart:async';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/audio_playback_choice.dart';
import '../../services/system_tts.dart';
import '../../services/narration_roles.dart';
import '../../services/narration_delivery.dart';
import '../../services/reader_ai_features.dart';
import '../../services/ai_reading/ai_client.dart' show AiNetworkException;
import '../wenku/wenku_overlay.dart' show confirmArchiveAction;
import '../../services/desktop_platform.dart';
import 'desktop_listening_volume_button.dart';
import '../home/home_design.dart';
import '../home/home_sheet.dart';
import '../settings/settings_presentation.dart';
import '../settings/settings_widgets.dart';
import 'audio_quick_rows.dart';
import 'audio_sleep_timer.dart';
import 'tts_mix_sheet.dart';

part 'tts_roles_sheet.dart';
part 'tts_delivery_sheet.dart';

Future<T?> _showTtsSheet<T>(BuildContext context, WidgetBuilder builder) {
  final palette = HomePalette.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    shape: homeSheetShape(
      palette,
      top: HomeSheetFrame.effectiveRadius(context, palette),
    ),
    clipBehavior: Clip.antiAlias,
    builder: builder,
  );
}

/// Shared voice selector sheet used by both [SystemTtsSettingsPage] and
/// [showTtsLiveControlSheet]. Prioritizes Chinese local voices and displays a
/// graceful hint when the active TTS engine does not expose a voice list.
Future<String?> showSystemTtsVoiceSheet(
  BuildContext context, {
  required List<SystemTtsVoice> voices,
  required String? selectedVoice,
  VoidCallback? onOpenSystemSettings,
  ValueChanged<String>? onSample,
  String? inheritLabel,
}) async {
  // Returns '' for engine default, non-empty voice name, or null on cancel.
  return _showTtsSheet<String>(context, (sheetContext) {
    final palette = HomePalette.of(sheetContext);
    Widget option(SystemTtsVoice? voice) {
      final selected = selectedVoice == voice?.name;
      final title = voice?.displayLabel ?? inheritLabel ?? '引擎默认音色';
      final String subtitle;
      if (voice == null) {
        subtitle = inheritLabel == null
            ? '跟随系统或引擎内选定的默认中文音色'
            : '试听会暂停正文，返回后可继续播放';
      } else {
        subtitle = voice.locale.isEmpty
            ? voice.name
            : '${voice.locale}${voice.isChinese ? ' · 中文优先' : ''}';
      }
      return Semantics(
        selected: selected,
        child: SettingsRow(
          key: ValueKey('tts-voice-option-${voice?.name ?? 'default'}'),
          title: title,
          subtitle: subtitle,
          icon: selected
              ? LucideIcons.check
              : (voice?.network == true
                    ? LucideIcons.cloud
                    : LucideIcons.audio_lines),
          showChevron: false,
          trailing: voice == null || onSample == null
              ? null
              : IconButton(
                  tooltip: '试听 $title',
                  icon: Icon(
                    LucideIcons.volume_2,
                    size: 19,
                    color: palette.accentText,
                  ),
                  onPressed: () => onSample(voice.name),
                ),
          onTap: () => Navigator.pop(sheetContext, voice?.name ?? ''),
        ),
      );
    }

    return HomeSheetFrame(
      key: const ValueKey('tts-voice-sheet'),
      title: '选择朗读音色',
      maxHeightFactor: .78,
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: AudioSettingsCard(
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              option(null),
              if (voices.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '当前引擎未返回可选音色列表（部分第三方引擎如 MultiTTS 仅支持在引擎应用内切换音色）。',
                        style: TextStyle(
                          fontSize: 13,
                          color: palette.muted,
                          height: 1.5,
                        ),
                      ),
                      if (onOpenSystemSettings != null) ...[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(sheetContext);
                            onOpenSystemSettings();
                          },
                          icon: const Icon(LucideIcons.settings_2, size: 15),
                          label: const Text('打开系统语音设置'),
                        ),
                      ],
                    ],
                  ),
                )
              else
                for (final voice in voices) option(voice),
            ],
          ),
        ),
      ),
    );
  });
}

/// Live in-reader control sheet for an active [SystemTtsPlayback] session:
/// mid-narration speed, pitch, voice selection, and sleep timer countdown.
Future<void> showTtsLiveControlSheet(
  BuildContext context,
  SystemTtsPlayback tts,
) {
  return _showTtsSheet<void>(context, (_) => _TtsLiveControlSheet(tts: tts));
}

class _TtsLiveControlSheet extends StatefulWidget {
  const _TtsLiveControlSheet({required this.tts});
  final SystemTtsPlayback tts;

  @override
  State<_TtsLiveControlSheet> createState() => _TtsLiveControlSheetState();
}

class _TtsLiveControlSheetState extends State<_TtsLiveControlSheet> {
  static const _ratePresets = <double>[0.8, 1.0, 1.2, 1.5, 2.0];
  static const _timerPresets =
      <({String key, String label, SleepTimerChoice choice})>[
        (key: 'off', label: '关闭', choice: SleepTimerChoice.off()),
        (
          key: 'chapter',
          label: '听完本章',
          choice: SleepTimerChoice.endOfChapter(),
        ),
        (key: '15', label: '15 分钟', choice: SleepTimerChoice.minutes(15)),
        (key: '30', label: '30 分钟', choice: SleepTimerChoice.minutes(30)),
        (key: '60', label: '60 分钟', choice: SleepTimerChoice.minutes(60)),
      ];

  List<SystemTtsVoice> _voices = const [];
  bool _loadingVoices = true;
  double? _draggingRate;
  double? _draggingPitch;

  @override
  void initState() {
    super.initState();
    if (!widget.tts.isHttpTts) unawaited(_loadVoices());
  }

  Future<void> _loadVoices() async {
    final list = await SystemTts.voices(engine: widget.tts.engine);
    if (!mounted) return;
    setState(() {
      _voices = list;
      _loadingVoices = false;
    });
  }

  Future<void> _pickVoice() async {
    final chosen = await showSystemTtsVoiceSheet(
      context,
      voices: _voices,
      selectedVoice: widget.tts.voice,
      onOpenSystemSettings: () => unawaited(SystemTts.openSettings()),
    );
    if (!mounted || chosen == null) return;
    await widget.tts.setLiveVoice(chosen.isEmpty ? null : chosen);
  }

  String _voiceLabel(String? currentVoice) {
    if (currentVoice == null || currentVoice.isEmpty) return '引擎默认音色';
    for (final v in _voices) {
      if (v.name == currentVoice) return v.displayLabel;
    }
    return currentVoice;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return ListenableBuilder(
      listenable: widget.tts,
      builder: (context, _) {
        final tts = widget.tts;
        final rate = _draggingRate ?? tts.rate;
        final pitch = _draggingPitch ?? tts.pitch;
        final timerText = sleepTimerLabel(
          chapters: tts.sleepChoice.chapters,
          remaining: tts.sleepRemaining,
        );
        return HomeSheetFrame(
          title: tts.isHttpTts ? 'HTTP 朗读控制' : '系统朗读控制',
          maxHeightFactor: .86,
          scrollKey: const ValueKey('tts-live-control-sheet'),
          headerAction: isMediaDesktop
              ? DesktopListeningVolumeButton(
                  apply: tts.applyListeningVolume,
                  initialVolume: tts.initialListeningVolume,
                )
              : null,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '朗读语速（即时生效）',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  '${rate.toStringAsFixed(1)}×',
                  key: const ValueKey('tts-live-rate-value'),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: HomePalette.accentOf(context),
                  ),
                ),
              ],
            ),
            Slider(
              key: const ValueKey('tts-live-rate-slider'),
              value: rate.clamp(0.5, 3.0),
              min: 0.5,
              max: 3.0,
              divisions: 25,
              label: '${rate.toStringAsFixed(1)}×',
              onChanged: (v) => setState(() => _draggingRate = v),
              onChangeEnd: (v) {
                setState(() => _draggingRate = null);
                unawaited(tts.setLiveRate(v));
              },
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final preset in _ratePresets)
                  ChoiceChip(
                    key: ValueKey('tts-live-rate-$preset'),
                    label: Text('${preset.toStringAsFixed(1)}×'),
                    selected: (rate - preset).abs() < 0.05,
                    onSelected: (_) => unawaited(tts.setLiveRate(preset)),
                  ),
              ],
            ),
            if (!tts.isHttpTts) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '朗读音调',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  Text(
                    '${pitch.toStringAsFixed(1)}×',
                    key: const ValueKey('tts-live-pitch-value'),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: HomePalette.accentOf(context),
                    ),
                  ),
                ],
              ),
              Slider(
                key: const ValueKey('tts-live-pitch-slider'),
                value: pitch.clamp(0.5, 2.0),
                min: 0.5,
                max: 2.0,
                divisions: 15,
                label: '${pitch.toStringAsFixed(1)}×',
                onChanged: (v) => setState(() => _draggingPitch = v),
                onChangeEnd: (v) {
                  setState(() => _draggingPitch = null);
                  unawaited(tts.setLivePitch(v));
                },
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '定时关闭',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  timerText,
                  key: const ValueKey('tts-live-timer-label'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tts.hasSleepTimer
                        ? HomePalette.accentOf(context)
                        : palette.muted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final item in _timerPresets)
                  ChoiceChip(
                    key: ValueKey('tts-timer-${item.key}'),
                    label: Text(item.label),
                    selected: tts.sleepChoice == item.choice,
                    onSelected: (_) => tts.setSleepTimer(item.choice),
                  ),
                for (final chapters in [true, false])
                  ChoiceChip(
                    key: ValueKey(
                      chapters ? 'tts-timer-chapters' : 'tts-timer-minutes',
                    ),
                    label: Text(chapters ? '自定义章数' : '自定义时长'),
                    selected: chapters
                        ? (tts.sleepChoice.chapters ?? 0) > 1
                        : tts.sleepChoice.minutes != null &&
                              !_timerPresets.any(
                                (item) => item.choice == tts.sleepChoice,
                              ),
                    onSelected: (_) async {
                      final choice = await showCustomSleepTimer(
                        context,
                        chapters: chapters,
                        current: tts.sleepChoice,
                      );
                      if (mounted && choice != null) {
                        tts.setSleepTimer(choice);
                      }
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (tts.supportsMix) ...[
              SettingsPresentation(
                child: AudioSettingsCard(
                  child: SettingsRow(
                    key: const ValueKey('tts-live-mix'),
                    icon: Icons.music_note_outlined,
                    title: '背景音乐与音效',
                    subtitle: tts.mix.enabled ? '已开启' : '已关闭',
                    onTap: () => showTtsMixSheet(context, tts),
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (!tts.isHttpTts)
              SettingsPresentation(
                child: AudioSettingsCard(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SettingsRow(
                        key: const ValueKey('tts-live-voice-row'),
                        icon: LucideIcons.audio_lines,
                        title: '朗读音色',
                        subtitle: _loadingVoices
                            ? '正在读取引擎音色…'
                            : _voiceLabel(tts.voice),
                        onTap: _pickVoice,
                      ),
                      if (!tts.isHttpTts && tts.roles != null) ...[
                        Divider(
                          height: 1,
                          indent: 48,
                          endIndent: 16,
                          color: palette.line,
                        ),
                        SettingsRow(
                          key: const ValueKey('tts-live-roles'),
                          icon: LucideIcons.users,
                          title: '多角色朗读',
                          subtitle: tts.roles!.enabled
                              ? '已开启 · 本章 ${tts.roles!.lines.length} 句对话'
                              : '给人物分配音色，逐句修改说话人',
                          enabled: !_loadingVoices,
                          onTap: _loadingVoices
                              ? null
                              : () {
                                  final draft = tts.roles?.draft();
                                  if (draft == null) return;
                                  _showTtsSheet<void>(
                                    context,
                                    (_) => _RolesSheet(
                                      tts: tts,
                                      voices: _voices,
                                      draft: draft,
                                    ),
                                  );
                                },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
