import 'package:material_ui/material_ui.dart';
import '../../services/audio_page_theme.dart';

/// Resolve once per cover, keeping the user's surface colors and text styles.
class ExpressiveDetailTheme extends StatefulWidget {
  const ExpressiveDetailTheme({
    super.key,
    required this.cover,
    required this.child,
  });
  final String cover;
  final Widget child;

  @override
  State<ExpressiveDetailTheme> createState() => _ExpressiveDetailThemeState();
}

class _ExpressiveDetailThemeState extends State<ExpressiveDetailTheme> {
  late Future<Color?> _color = fetchCoverDominant(widget.cover);
  @override
  void didUpdateWidget(ExpressiveDetailTheme oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cover != widget.cover) {
      _color = fetchCoverDominant(widget.cover);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FutureBuilder<Color?>(
      future: _color,
      builder: (context, snapshot) {
        final seed = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        final colors = seed == null
            ? theme.colorScheme
            : ColorScheme.fromSeed(
                seedColor: seed,
                brightness: theme.brightness,
              );
        return AnimatedTheme(
          duration: const Duration(milliseconds: 300),
          data: theme.copyWith(
            colorScheme: theme.colorScheme.copyWith(
              primary: colors.primary,
              onPrimary: colors.onPrimary,
              primaryContainer: colors.primaryContainer,
              onPrimaryContainer: colors.onPrimaryContainer,
              secondaryContainer: colors.secondaryContainer,
              onSecondaryContainer: colors.onSecondaryContainer,
            ),
          ),
          child: widget.child,
        );
      },
    );
  }
}
