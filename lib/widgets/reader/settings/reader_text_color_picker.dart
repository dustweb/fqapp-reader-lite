import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../../services/reader_preferences.dart';
import '../reader_theme.dart';

/// Result returned by [showReaderColorPickerSheet].
@immutable
class ReaderColorPickerResult {
  const ReaderColorPickerResult.color(Color this.color)
    : resetToDefault = false;

  const ReaderColorPickerResult.reset() : color = null, resetToDefault = true;

  final Color? color;
  final bool resetToDefault;
}

const List<Color> _kQuickCustomPalette = [
  Color(0xFF000000),
  Color(0xFF292724),
  Color(0xFF493D2B),
  Color(0xFF1E3A2F),
  Color(0xFF1F3552),
  Color(0xFF5A2A27),
  Color(0xFF4A355A),
  Color(0xFF6B4F2A),
  Color(0xFF555555),
  Color(0xFF9A9A9A),
  Color(0xFFD2D2D2),
  Color(0xFFF2F2F2),
  Color(0xFFD8CCB8),
  Color(0xFFB7D3BE),
  Color(0xFFB8CCE0),
  Color(0xFFE2C290),
];

/// Opens a visual custom color picker (curated swatches + HSV sliders + HEX
/// entry + live reading preview + non-blocking WCAG contrast guidance).
Future<ReaderColorPickerResult?> showReaderColorPickerSheet(
  BuildContext context, {
  required String title,
  required Color initialColor,
  Color? companionColor,
  bool editingBackground = false,
  bool allowReset = true,
  String resetLabel = '恢复默认',
}) {
  final opaqueInitial = Color(
    0xff000000 | (initialColor.toARGB32() & 0x00ffffff),
  );
  return showModalBottomSheet<ReaderColorPickerResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _ReaderColorPickerSheet(
      title: title,
      initialColor: opaqueInitial,
      companionColor: companionColor,
      editingBackground: editingBackground,
      allowReset: allowReset,
      resetLabel: resetLabel,
    ),
  );
}

class _ReaderColorPickerSheet extends StatefulWidget {
  const _ReaderColorPickerSheet({
    required this.title,
    required this.initialColor,
    required this.companionColor,
    required this.editingBackground,
    required this.allowReset,
    required this.resetLabel,
  });

  final String title;
  final Color initialColor;
  final Color? companionColor;
  final bool editingBackground;
  final bool allowReset;
  final String resetLabel;

  @override
  State<_ReaderColorPickerSheet> createState() =>
      _ReaderColorPickerSheetState();
}

class _ReaderColorPickerSheetState extends State<_ReaderColorPickerSheet> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initialColor);
  late final TextEditingController _hex = TextEditingController(
    text: formatReaderHexColor(widget.initialColor),
  );
  bool _hexInvalid = false;

  Color get _current => _hsv.toColor();

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _setColor(Color color, {bool syncHex = true}) {
    final opaque = Color(0xff000000 | (color.toARGB32() & 0x00ffffff));
    setState(() {
      _hsv = HSVColor.fromColor(opaque);
      _hexInvalid = false;
      if (syncHex) {
        final formatted = formatReaderHexColor(opaque);
        _hex.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: formatted.length),
        );
      }
    });
  }

  void _onHexChanged(String raw) {
    final cleaned = raw.trim().replaceFirst('#', '');
    if (cleaned.length == 6) {
      final parsed = int.tryParse(cleaned, radix: 16);
      if (parsed != null) {
        _setColor(Color(0xff000000 | parsed), syncHex: false);
        return;
      }
    }
    setState(() => _hexInvalid = true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final previewBg = widget.editingBackground
        ? _current
        : (widget.companionColor ?? const Color(0xFFFAF9F6));
    final previewFg = widget.editingBackground
        ? (widget.companionColor ?? const Color(0xFF292724))
        : _current;
    final contrast = widget.companionColor == null
        ? null
        : readerColorContrast(previewFg, previewBg);
    final lowContrast =
        contrast != null && contrast < kReaderLowContrastThreshold;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    formatReaderHexColor(_current),
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                key: const ValueKey('reader-color-picker-preview'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: previewBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '第一章 风从纸页间来',
                      style: TextStyle(
                        color: previewFg,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '　　山雨初歇，窗外的光落在书页上，字句清晰柔和。',
                      style: TextStyle(
                        color: previewFg,
                        fontSize: 14,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (contrast != null) ...[
                const SizedBox(height: 8),
                Container(
                  key: lowContrast
                      ? const ValueKey('reader-color-picker-contrast-warning')
                      : const ValueKey('reader-color-picker-contrast-ok'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: lowContrast
                        ? const Color(0xFFFFF4E5)
                        : scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(8),
                    border: lowContrast
                        ? Border.all(color: const Color(0xFFE0A458))
                        : null,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        lowContrast
                            ? LucideIcons.triangle_alert
                            : LucideIcons.check,
                        size: 14,
                        color: lowContrast
                            ? const Color(0xFF9A5B00)
                            : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          lowContrast
                              ? '对比度较低（${contrast.toStringAsFixed(1)}:1，建议 ≥ 4.5:1），长时间阅读可能费眼；仍可直接应用'
                              : '对比度 ${contrast.toStringAsFixed(1)}:1（阅读清晰）',
                          style: TextStyle(
                            fontSize: 12,
                            color: lowContrast
                                ? const Color(0xFF7A4500)
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final swatch in _kQuickCustomPalette)
                    GestureDetector(
                      onTap: () => _setColor(swatch),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: swatch,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _current.toARGB32() == swatch.toARGB32()
                                ? scheme.primary
                                : scheme.outlineVariant,
                            width: _current.toARGB32() == swatch.toARGB32()
                                ? 2.5
                                : 1,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              _HsvSliderRow(
                label: '色相',
                value: _hsv.hue,
                max: 360,
                display: '${_hsv.hue.round()}°',
                gradientColors: const [
                  Color(0xFFFF0000),
                  Color(0xFFFFFF00),
                  Color(0xFF00FF00),
                  Color(0xFF00FFFF),
                  Color(0xFF0000FF),
                  Color(0xFFFF00FF),
                  Color(0xFFFF0000),
                ],
                onChanged: (h) => _setColor(_hsv.withHue(h).toColor()),
              ),
              _HsvSliderRow(
                label: '饱和',
                value: _hsv.saturation,
                max: 1,
                display: '${(_hsv.saturation * 100).round()}%',
                gradientColors: [
                  _hsv.withSaturation(0).toColor(),
                  _hsv.withSaturation(1).toColor(),
                ],
                onChanged: (s) => _setColor(_hsv.withSaturation(s).toColor()),
              ),
              _HsvSliderRow(
                label: '明度',
                value: _hsv.value,
                max: 1,
                display: '${(_hsv.value * 100).round()}%',
                gradientColors: [
                  const Color(0xFF000000),
                  _hsv.withValue(1).toColor(),
                ],
                onChanged: (v) => _setColor(_hsv.withValue(v).toColor()),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: _current,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('reader-color-picker-hex'),
                      controller: _hex,
                      textCapitalization: TextCapitalization.characters,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp(r'[#0-9a-fA-F]'),
                        ),
                        LengthLimitingTextInputFormatter(7),
                      ],
                      onChanged: _onHexChanged,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: 'HEX 颜色值',
                        hintText: '#1F3552',
                        errorText: _hexInvalid
                            ? '请输入 6 位十六进制颜色，如 #1F3552'
                            : null,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  if (widget.allowReset)
                    TextButton(
                      key: const ValueKey('reader-color-picker-reset'),
                      onPressed: () => Navigator.pop(
                        context,
                        const ReaderColorPickerResult.reset(),
                      ),
                      child: Text(widget.resetLabel),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('reader-color-picker-apply'),
                    onPressed: _hexInvalid
                        ? null
                        : () => Navigator.pop(
                            context,
                            ReaderColorPickerResult.color(_current),
                          ),
                    child: const Text('应用'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HsvSliderRow extends StatelessWidget {
  const _HsvSliderRow({
    required this.label,
    required this.value,
    required this.max,
    required this.display,
    required this.gradientColors,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double max;
  final String display;
  final List<Color> gradientColors;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 34,
          child: Text(
            label,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ),
        Expanded(
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                height: 8,
                margin: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  gradient: LinearGradient(colors: gradientColors),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.6),
                    width: 0.5,
                  ),
                ),
              ),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 8,
                  activeTrackColor: Colors.transparent,
                  inactiveTrackColor: Colors.transparent,
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 14,
                  ),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 8,
                  ),
                ),
                child: Slider(
                  value: value.clamp(0, max),
                  min: 0,
                  max: max,
                  onChanged: onChanged,
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            display,
            textAlign: TextAlign.end,
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

/// Inline body-text color selector with curated mode swatches, custom picker
/// trigger, reset-to-default action, and non-blocking low-contrast guidance.
class ReaderTextColorRow extends StatelessWidget {
  const ReaderTextColorRow({
    super.key,
    required this.value,
    required this.onChanged,
    this.modeSuffix,
    this.previewBackground,
    this.compact = false,
  });

  final ReaderPreferences value;
  final ValueChanged<ReaderPreferences> onChanged;
  final String? modeSuffix;
  final Color? previewBackground;
  final bool compact;

  String get _suffix => modeSuffix ?? value.effectiveColorModeSuffix;

  ReaderPreferences get _evaluatedValue {
    if (modeSuffix == null) return value;
    final targetPreset = switch (modeSuffix) {
      'EInk' => ReaderThemePreset.eink,
      'Night' => ReaderThemePreset.dark,
      _ =>
        value.themePreset.isDark || value.themePreset.isEink
            ? ReaderThemePreset.light
            : value.themePreset,
    };
    return value.copyWith(themePreset: targetPreset);
  }

  Future<void> _openCustomPicker(BuildContext context) async {
    final evaluated = _evaluatedValue;
    final bg = previewBackground ?? evaluated.contrastReferenceBackground;
    final result = await showReaderColorPickerSheet(
      context,
      title: '自定义正文颜色',
      initialColor: evaluated.effectiveTextColor,
      companionColor: bg,
      allowReset: true,
      resetLabel: '恢复默认',
    );
    if (result == null) return;
    if (result.resetToDefault) {
      onChanged(value.withManualTextColor(null, modeSuffix: _suffix));
    } else if (result.color != null) {
      onChanged(value.withManualTextColor(result.color, modeSuffix: _suffix));
    }
  }

  @override
  Widget build(BuildContext context) {
    final evaluated = _evaluatedValue;
    final suffix = _suffix;
    final explicit = value.explicitTextColorFor(suffix);
    final effective = evaluated.effectiveTextColor;
    final bgRef = previewBackground ?? evaluated.contrastReferenceBackground;
    final swatchBg = bgRef ?? evaluated.themePreset.backgroundColor;
    final swatches = readerTextColorSwatchesForMode(suffix);
    final isPresetSwatch =
        explicit != null &&
        swatches.any((s) => s.color.toARGB32() == explicit.toARGB32());
    final isCustomColor = explicit != null && !isPresetSwatch;
    final contrast = bgRef == null
        ? null
        : readerColorContrast(effective, bgRef);
    final lowContrast =
        contrast != null && contrast < kReaderLowContrastThreshold;
    final scheme = Theme.of(context).colorScheme;
    final accent = evaluated.themePreset.accentColor;
    final muted = evaluated.themePreset.mutedTextColor;

    return Padding(
      key: const ValueKey('reader-text-color-row'),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 16 : 0,
        vertical: compact ? 6 : 4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                '正文颜色',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  explicit == null
                      ? '默认 (${formatReaderHexColor(effective)})'
                      : formatReaderHexColor(explicit),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: muted),
                ),
              ),
              if (explicit != null)
                TextButton(
                  key: const ValueKey('reader-text-color-reset'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 28),
                  ),
                  onPressed: () => onChanged(
                    value.withManualTextColor(null, modeSuffix: suffix),
                  ),
                  child: const Text('默认', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _TextColorChip(
                  key: const ValueKey('reader-text-color-default'),
                  label: '默认',
                  glyph: '默',
                  textColor: evaluated.defaultTextColor,
                  backgroundColor: swatchBg,
                  selected: explicit == null,
                  accentColor: accent,
                  borderColor: evaluated.themePreset.borderColor,
                  onTap: () => onChanged(
                    value.withManualTextColor(null, modeSuffix: suffix),
                  ),
                ),
                const SizedBox(width: 8),
                for (final swatch in swatches) ...[
                  _TextColorChip(
                    key: ValueKey('reader-text-color-${swatch.id}'),
                    label: swatch.label,
                    glyph: '字',
                    textColor: swatch.color,
                    backgroundColor: swatchBg,
                    selected:
                        explicit != null &&
                        explicit.toARGB32() == swatch.color.toARGB32(),
                    accentColor: accent,
                    borderColor: evaluated.themePreset.borderColor,
                    onTap: () => onChanged(
                      value.withManualTextColor(
                        swatch.color,
                        modeSuffix: suffix,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                _CustomColorChip(
                  key: const ValueKey('reader-text-color-custom'),
                  color: isCustomColor ? explicit : null,
                  selected: isCustomColor,
                  accentColor: accent,
                  borderColor: evaluated.themePreset.borderColor,
                  backgroundColor: swatchBg,
                  iconColor: isCustomColor
                      ? (explicit.computeLuminance() > 0.45
                            ? Colors.black
                            : Colors.white)
                      : scheme.onSurface,
                  onTap: () => _openCustomPicker(context),
                ),
              ],
            ),
          ),
          if (lowContrast) ...[
            const SizedBox(height: 8),
            Container(
              key: const ValueKey('reader-text-color-contrast-warning'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF4E5),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFE0A458)),
              ),
              child: Row(
                children: [
                  const Icon(
                    LucideIcons.triangle_alert,
                    size: 14,
                    color: Color(0xFF9A5B00),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '正文与背景对比度较低（${contrast.toStringAsFixed(1)}:1，建议 ≥ 4.5:1），长时间阅读可能费眼',
                      style: const TextStyle(
                        fontSize: 11,
                        color: Color(0xFF7A4500),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TextColorChip extends StatelessWidget {
  const _TextColorChip({
    super.key,
    required this.label,
    required this.glyph,
    required this.textColor,
    required this.backgroundColor,
    required this.selected,
    required this.accentColor,
    required this.borderColor,
    required this.onTap,
  });

  final String label;
  final String glyph;
  final Color textColor;
  final Color backgroundColor;
  final bool selected;
  final Color accentColor;
  final Color borderColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '正文颜色：$label',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? accentColor : borderColor,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: textColor,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: textColor.computeLuminance() > 0.75
                        ? Colors.black26
                        : Colors.white24,
                    width: 0.7,
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: textColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CustomColorChip extends StatelessWidget {
  const _CustomColorChip({
    super.key,
    required this.color,
    required this.selected,
    required this.accentColor,
    required this.borderColor,
    required this.backgroundColor,
    required this.iconColor,
    required this.onTap,
  });

  final Color? color;
  final bool selected;
  final Color accentColor;
  final Color borderColor;
  final Color backgroundColor;
  final Color iconColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fill = color ?? backgroundColor;
    final labelColor = color != null
        ? iconColor
        : Theme.of(context).colorScheme.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      label: '自定义正文颜色',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? accentColor : borderColor,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.palette, size: 14, color: labelColor),
              const SizedBox(width: 4),
              Text(
                '自定义',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: labelColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
