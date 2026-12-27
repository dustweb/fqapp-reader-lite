import 'package:material_3_expressive/material_3_expressive.dart'
    show
        M3EButtonGroup,
        M3EButtonGroupAction,
        M3EButtonGroupType,
        M3EButtonSize;
import 'package:material_ui/material_ui.dart';

typedef ChoiceAction = ({String label, bool selected, VoidCallback onTap});

/// Connected, horizontally scrollable choices. Selection stays with the caller.
class ExpressiveChoices extends StatelessWidget {
  const ExpressiveChoices({
    super.key,
    required this.label,
    required this.options,
  });
  final String label;
  final List<ChoiceAction> options;
  @override
  Widget build(BuildContext context) {
    final selected = options.indexWhere((item) => item.selected);
    final group = M3EButtonGroup(
      type: M3EButtonGroupType.connected,
      semanticLabel: label,
      size: M3EButtonSize.sm,
      selectedIndex: selected < 0 ? null : selected,
      onSelectedIndexChanged: (i) {
        // Re-selecting the active custom timer should re-open its editor.
        final index = i ?? selected;
        if (index >= 0) options[index].onTap();
      },
      actions: [
        for (final choice in options)
          M3EButtonGroupAction(label: Text(choice.label, maxLines: 1)),
      ],
    );
    // Connected groups split finite widths evenly, even when an option
    // contains a long word-count range. Let wide groups size from the text.
    return LayoutBuilder(
      builder: (context, constraints) {
        final longest = options
            .map((choice) => choice.label.length)
            .reduce((a, b) => a > b ? a : b);
        final segmentWidth =
            MediaQuery.textScalerOf(context).scale(14) * longest + 24;
        if (segmentWidth * options.length <= constraints.maxWidth) return group;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          primary: false,
          child: group,
        );
      },
    );
  }
}
