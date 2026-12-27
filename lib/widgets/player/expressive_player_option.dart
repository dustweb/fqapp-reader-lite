import 'package:material_ui/material_ui.dart';

/// Shared by the portrait sheet and the landscape options drawer.
class ExpressivePlayerOption extends StatelessWidget {
  const ExpressivePlayerOption({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.dark = true,
  });
  final String label;
  final bool selected, dark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final ink = selected
        ? c.onPrimary
        : dark
        ? Colors.white
        : Colors.black;
    return Semantics(
      selected: selected,
      button: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        child: Material(
          color: selected ? c.primary : ink.withValues(alpha: .08),
          borderRadius: BorderRadius.circular(selected ? 24 : 12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: TextStyle(
                          color: ink,
                          fontWeight: selected
                              ? FontWeight.bold
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (selected)
                      Icon(Icons.check_rounded, color: ink, size: 20),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
