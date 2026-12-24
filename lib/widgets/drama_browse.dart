import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_style_tokens.dart';
import 'drama_artwork.dart';
import 'home/home_design.dart';
import 'settings/settings_widgets.dart';

/// Shared navigation and spacing for the actor profile, ranking and calendar.
class DramaBrowsePage extends StatelessWidget {
  const DramaBrowsePage({
    super.key,
    required this.title,
    required this.body,
    this.action,
  });

  final String title;
  final Widget body;
  final Widget? action;

  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: title,
    actions: [
      if (action != null)
        Padding(padding: const EdgeInsets.only(right: 8), child: action),
    ],
    body: SafeArea(top: false, child: body),
  );
}

class DramaAction extends StatelessWidget {
  const DramaAction(this.label, this.icon, this.onPressed, {super.key});
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    return TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: p.accentText,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      icon: Icon(icon, size: 16),
      label: Text(
        label,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    );
  }
}

class DramaGroupTitle extends StatelessWidget {
  const DramaGroupTitle(this.title, {this.caption, this.action, super.key});
  final String title;
  final String? caption;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        2,
        action == null ? 20 : 8,
        2,
        action == null ? 10 : 0,
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: p.ink,
                  fontSize: 15,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                ),
              ),

              if (caption != null)
                Text(
                  caption!,
                  style: TextStyle(fontSize: 12.5, color: p.muted),
                ),
            ],
          ),
          ?action,
        ],
      ),
    );
  }
}

/// One lazy list item, not an eagerly built column for a whole day of releases.
class DramaListRow extends StatelessWidget {
  const DramaListRow({
    super.key,
    required this.first,
    required this.last,
    required this.id,
    required this.title,
    required this.subtitle,
    required this.cover,
    required this.onTap,
    this.kind = 'video',
    this.action,
    this.menu,
  });
  final bool first;
  final bool last;
  final String id;
  final String title;
  final String subtitle;
  final String cover;
  final String kind;
  final VoidCallback onTap;
  final Widget? action;
  final Widget? menu;

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final radius = Radius.circular(
      p.custom == null && !p.isArchive
          ? SettingsGroupCard.radius
          : AppStyleTokens.of(context).panelRadius,
    );
    final corners = BorderRadius.vertical(
      top: first ? radius : Radius.zero,
      bottom: last ? radius : Radius.zero,
    );
    final edge = BorderSide(color: p.line, width: .6);
    final tight =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    return Material(
      color: p.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: corners),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: corners,
          border: Border(
            left: edge,
            right: edge,
            top: first ? edge : BorderSide.none,
            bottom: last ? edge : BorderSide.none,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          child: Column(
            children: [
              if (!first)
                Divider(indent: 78, endIndent: 16, height: 1, color: p.line),
              Padding(
                padding: EdgeInsets.fromLTRB(16, 11, menu == null ? 16 : 0, 11),
                child: Row(
                  children: [
                    DramaArtwork(id: id, title: title, url: cover, kind: kind),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.4,
                              fontWeight: FontWeight.w600,
                              color: p.ink,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            subtitle,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.45,
                              color: p.muted,
                            ),
                          ),
                          if (tight && action != null) action!,
                        ],
                      ),
                    ),
                    if (!tight && action != null) action!,
                    menu ??
                        Icon(
                          LucideIcons.chevron_right,
                          color: p.muted,
                          size: 18,
                        ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
