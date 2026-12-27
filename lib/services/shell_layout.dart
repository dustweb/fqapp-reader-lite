import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A tab's identity is independent of its current position in the dock.
/// The IDs also drive page caches, media visibility and startup shortcuts.
enum ShellTab {
  home(0, '首页'),
  drama(1, '短剧'),
  shelf(2, '书架'),
  profile(3, '我的');

  const ShellTab(this.id, this.label);
  final int id;
  final String label;
  bool get optional => this == home || this == drama;
}

enum HomeRankStyle {
  theme('跟随主题'),
  covers('普通封面'),
  shelf('立体书架'),
  flat('平面轮播');

  const HomeRankStyle(this.label);
  final String label;
}

@immutable
class ShellLayout {
  const ShellLayout({
    this.order = ShellTab.values,
    this.hidden = const {},
    this.autoHide = true,
    this.searchLeft = false,
    this.continueReading = true,
    this.rankStyle = HomeRankStyle.theme,
    this.floating,
    this.opacity,
    this.bottomInset,
  });

  final List<ShellTab> order;
  final Set<ShellTab> hidden;
  final bool autoHide;
  final bool searchLeft;
  final bool continueReading;
  final HomeRankStyle rankStyle;
  final bool? floating;
  final double? opacity;
  final double? bottomInset;

  bool get customDock =>
      floating != null || opacity != null || bottomInset != null;

  List<int> visibleIds(bool dramaEnabled) => [
    for (final tab in order)
      if (!hidden.contains(tab) && (tab != ShellTab.drama || dramaEnabled))
        tab.id,
  ];

  ShellLayout copyWith({
    List<ShellTab>? order,
    Set<ShellTab>? hidden,
    bool? autoHide,
    bool? searchLeft,
    bool? continueReading,
    HomeRankStyle? rankStyle,
    bool? floating,
    double? opacity,
    double? bottomInset,
    bool resetDock = false,
  }) => ShellLayout(
    order: order == null ? this.order : List.unmodifiable(order),
    hidden: hidden == null
        ? this.hidden
        : Set.unmodifiable(hidden.where((tab) => tab.optional)),
    autoHide: autoHide ?? this.autoHide,
    searchLeft: searchLeft ?? this.searchLeft,
    continueReading: continueReading ?? this.continueReading,
    rankStyle: rankStyle ?? this.rankStyle,
    floating: resetDock ? null : floating ?? this.floating,
    opacity: resetDock ? null : opacity ?? this.opacity,
    bottomInset: resetDock ? null : bottomInset ?? this.bottomInset,
  );

  factory ShellLayout.decode(Object? encoded) {
    if (encoded is! String) return const ShellLayout();
    try {
      final data = jsonDecode(encoded);
      if (data is! Map) return const ShellLayout();
      Iterable<ShellTab> tabs(Object? raw) sync* {
        if (raw is! List) return;
        final named = ShellTab.values.asNameMap();
        for (final key in raw) {
          final tab = named[key];
          if (tab != null) yield tab;
        }
      }

      double? number(String key, double min, double max) {
        final value = data[key];
        return value is num && value.isFinite && value >= min && value <= max
            ? value.toDouble()
            : null;
      }

      return ShellLayout(
        order: List.unmodifiable({...tabs(data['order']), ...ShellTab.values}),
        hidden: Set.unmodifiable(tabs(data['hidden']).where((t) => t.optional)),
        autoHide: data['autoHide'] != false,
        searchLeft: data['searchLeft'] == true,
        continueReading: data['continueReading'] != false,
        rankStyle:
            HomeRankStyle.values.asNameMap()[data['rankStyle']] ??
            HomeRankStyle.theme,
        floating: data['floating'] is bool ? data['floating'] as bool : null,
        opacity: number('opacity', .25, 1),
        bottomInset: number('bottomInset', 0, 40),
      );
    } on FormatException {
      return const ShellLayout();
    }
  }

  String encode() => jsonEncode({
    'order': order.map((t) => t.name).toList(),
    'hidden': hidden.map((t) => t.name).toList(),
    'autoHide': autoHide,
    'searchLeft': searchLeft,
    'continueReading': continueReading,
    'rankStyle': rankStyle.name,
    'floating': floating,
    'opacity': opacity,
    'bottomInset': bottomInset,
  });
}

class ShellLayoutStore extends ValueNotifier<ShellLayout> {
  ShellLayoutStore() : super(const ShellLayout());
  static final instance = ShellLayoutStore();
  static const key = 'shell_layout_v1';
  Future<void>? _writes;

  void load(SharedPreferences prefs) =>
      value = ShellLayout.decode(prefs.get(key));

  Future<void> save(ShellLayout draft) {
    final encoded = draft.encode();
    final previous = _writes;
    final next = () async {
      if (previous != null) await previous;
      final prefs = await SharedPreferences.getInstance();
      try {
        if (!await prefs.setString(key, encoded)) {
          throw StateError('Layout was not saved');
        }
      } catch (_) {
        // Drop the failed write from SharedPreferences' optimistic cache.
        await prefs.reload();
        rethrow;
      }
      value = ShellLayout.decode(encoded);
    }();
    final pending = _writes = next.catchError((Object _) {});
    return next.whenComplete(() {
      if (identical(_writes, pending)) _writes = null;
    });
  }
}
