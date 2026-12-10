import 'package:material_ui/material_ui.dart';

import '../../../services/app_style_tokens.dart';
import '../../../services/app_theme.dart';
import '../../../services/app_theme_style.dart';
import '../../../services/reader_preferences.dart';
import '../../app_ui/app_ui_scope.dart';
import '../../wenku/wenku_ui.dart';
import '../reader_theme.dart';

/// App surfaces and geometry, with the reader's independent paper palette.
/// The e-ink path stays strictly black and white, including card outlines.
class ReaderPanelStyle {
  ReaderPanelStyle._(this.tokens, this.preset, this.appTheme);

  static final _themes = <(AppThemeStyle, bool, bool, bool), ThemeData>{};

  factory ReaderPanelStyle.of(BuildContext context, ReaderThemePreset preset) {
    final tokens = AppUiScope.presentationOf(context).tokens;
    final key = (tokens.style, preset.isDark, preset.isEink, preset.isOled);
    final appTheme = _themes.putIfAbsent(
      key,
      () => AppTheme.createTheme(
        preset.isDark ? Brightness.dark : Brightness.light,
        style: tokens.style,
        einkMode: preset.isEink,
        oledMode: preset.isOled,
      ),
    );
    return ReaderPanelStyle._(tokens, preset, appTheme);
  }

  final AppStyleTokens tokens;
  final ReaderThemePreset preset;
  final ThemeData appTheme;

  static const gutter = 16.0;
  static const rowPadding = EdgeInsets.symmetric(horizontal: 16);

  Color _paper(Color color, double alpha) =>
      preset == ReaderThemePreset.light || preset.isDark || preset.isEink
      ? color
      : Color.alphaBlend(
          preset.backgroundColor.withValues(alpha: alpha),
          color,
        );

  Color get background => _paper(appTheme.scaffoldBackgroundColor, .42);
  Color get surface => _paper(
    tokens.isArchive && !preset.isEink && !preset.isDark
        ? ArchiveDesign.surface
        : appTheme.colorScheme.surface,
    .18,
  );
  Color get field => preset.isEink
      ? Colors.white
      : Color.alphaBlend(
          preset.textColor.withValues(alpha: preset.isDark ? .055 : .025),
          surface,
        );
  Color get line =>
      preset.isEink ? Colors.black : appTheme.colorScheme.outlineVariant;

  BoxDecoration decoration({bool transparent = false}) => BoxDecoration(
    color: transparent ? Colors.transparent : background,
    gradient: !transparent && tokens.isArchive && !preset.isEink
        ? LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color.lerp(surface, background, .5)!, background],
          )
        : null,
    borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
    border: transparent
        ? null
        : Border(top: BorderSide(color: line, width: .6)),
  );

  ThemeData theme(ThemeData base) {
    final reader = preset.theme(base);
    final radius = BorderRadius.circular(tokens.panelRadius);
    final border = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: line, width: preset.isEink ? 1 : .6),
    );
    return reader.copyWith(
      extensions: [
        for (final extension in reader.extensions.values)
          if (extension is! AppStyleTokens) extension,
        tokens,
      ],
      scaffoldBackgroundColor: background,
      canvasColor: surface,
      colorScheme: reader.colorScheme.copyWith(
        surface: surface,
        outlineVariant: line,
      ),
      listTileTheme: reader.listTileTheme.copyWith(
        contentPadding: rowPadding,
        minVerticalPadding: 8,
      ),
      inputDecorationTheme: reader.inputDecorationTheme.copyWith(
        filled: true,
        fillColor: field,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(color: preset.accentColor, width: 1.2),
        ),
      ),
      dropdownMenuTheme: reader.dropdownMenuTheme.copyWith(
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(surface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: radius,
              side: BorderSide(color: line),
            ),
          ),
        ),
      ),
    );
  }
}

/// Uses the same shell as app setting cards: archive registration marks and
/// 4dp corners, classic 16dp cards, minimal 20dp cards.
class ReaderPanelCard extends StatelessWidget {
  const ReaderPanelCard({
    super.key,
    required this.child,
    required this.preset,
    this.transparent = false,
  });

  final Widget child;
  final ReaderThemePreset preset;
  final bool transparent;

  @override
  Widget build(BuildContext context) {
    final style = ReaderPanelStyle.of(context, preset);
    return Material(
      key: const ValueKey('reader-panel-card'),
      color: transparent ? Colors.transparent : style.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(style.tokens.panelRadius),
        side: transparent
            ? BorderSide.none
            : BorderSide(color: style.line, width: preset.isEink ? 1 : .6),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: child,
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: Opacity(
                key: const ValueKey('reader-panel-registration'),
                opacity: transparent || preset.isEink ? 0 : 1,
                child: const ArchiveRegistration(child: SizedBox.expand()),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
