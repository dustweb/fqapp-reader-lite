import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/desktop_listening_volume.dart';
import '../desktop_volume_control.dart';

class DesktopListeningVolumeButton extends StatelessWidget {
  const DesktopListeningVolumeButton({
    super.key,
    required this.apply,
    this.color,
    this.initialVolume = 1,
  });

  final Future<void> Function() apply;
  final Color? color;
  final double initialVolume;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: DesktopListeningVolume.level,
    builder: (_, level, _) => DesktopVolumeControl(
      autofocus: true,
      color: color,
      value: DesktopListeningVolume.hasSelection ? level : initialVolume,
      unmute: () => DesktopListeningVolume.unmute(
        initial: initialVolume > 0 ? initialVolume : .5,
      ),
      onRestore: initialVolume <= 0
          ? null
          : () {
              DesktopListeningVolume.restore();
              unawaited(apply());
            },
      onChanged: (value) {
        DesktopListeningVolume.select(value);
        unawaited(apply());
      },
    ),
  );
}
