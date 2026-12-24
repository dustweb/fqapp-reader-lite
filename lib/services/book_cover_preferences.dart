import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connectivity_status.dart';
import 'theme_package.dart';
import 'theme_package_files.dart';

/// Device-only images live in a separate directory from exported theme assets.
final bookCoverFiles = ThemePackageFiles(
  supportDirectory: () async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}${Platform.pathSeparator}cover-presets');
  },
);

enum CoverRatio {
  original('跟随布局', null),
  portrait('2∶3', 2 / 3),
  standard('3∶4', 3 / 4),
  square('方形', 1.0);

  const CoverRatio(this.label, this.value);
  final String label;
  final double? value;
}

@immutable
class CoverDesign {
  const CoverDesign({
    this.spec = const ThemeCoverSpec(),
    this.title = true,
    this.author = true,
    this.ratio = CoverRatio.original,
  });
  final ThemeCoverSpec spec;
  final bool title;
  final bool author;
  final CoverRatio ratio;

  Iterable<String> get paths => [?spec.defaultCoverPath, ...spec.albumPaths];

  CoverDesign copyWith({
    ThemeCoverSpec? spec,
    bool? title,
    bool? author,
    CoverRatio? ratio,
  }) => CoverDesign(
    spec: spec ?? this.spec,
    title: title ?? this.title,
    author: author ?? this.author,
    ratio: ratio ?? this.ratio,
  );

  factory CoverDesign.fromJson(Object? raw) {
    if (raw is! Map) return const CoverDesign();
    return CoverDesign(
      spec: ThemeCoverSpec.fromJson(raw['spec']),
      title: raw['title'] != false,
      author: raw['author'] != false,
      ratio: CoverRatio.values.asNameMap()[raw['ratio']] ?? CoverRatio.original,
    );
  }
  Map<String, dynamic> toJson() => {
    'spec': spec.toJson(),
    'title': title,
    'author': author,
    'ratio': ratio.name,
  };
}

@immutable
class BookCoverOptions {
  const BookCoverOptions({
    this.custom = false,
    this.nightFollowsDay = true,
    this.day = const CoverDesign(),
    this.night = const CoverDesign(),
    this.preferTemplate = false,
    this.wifiOnly = false,
  });
  final bool custom;
  final bool nightFollowsDay;
  final CoverDesign day;
  final CoverDesign night;
  final bool preferTemplate;
  final bool wifiOnly;
  bool get active => custom || preferTemplate || wifiOnly;
  Iterable<String> get paths => [...day.paths, ...night.paths];
  CoverDesign design(Brightness brightness) =>
      brightness == Brightness.dark && !nightFollowsDay ? night : day;

  BookCoverOptions copyWith({
    bool? custom,
    bool? nightFollowsDay,
    CoverDesign? day,
    CoverDesign? night,
    bool? preferTemplate,
    bool? wifiOnly,
  }) => BookCoverOptions(
    custom: custom ?? this.custom,
    nightFollowsDay: nightFollowsDay ?? this.nightFollowsDay,
    day: day ?? this.day,
    night: night ?? this.night,
    preferTemplate: preferTemplate ?? this.preferTemplate,
    wifiOnly: wifiOnly ?? this.wifiOnly,
  );

  String encode() => jsonEncode({
    'custom': custom,
    'nightFollowsDay': nightFollowsDay,
    'day': day.toJson(),
    'night': night.toJson(),
    'preferTemplate': preferTemplate,
    'wifiOnly': wifiOnly,
  });
  factory BookCoverOptions.decode(Object? raw) {
    if (raw is! String) return const BookCoverOptions();
    try {
      final data = jsonDecode(raw);
      if (data is Map) {
        return BookCoverOptions(
          custom: data['custom'] == true,
          nightFollowsDay: data['nightFollowsDay'] != false,
          day: CoverDesign.fromJson(data['day']),
          night: CoverDesign.fromJson(data['night']),
          preferTemplate: data['preferTemplate'] == true,
          wifiOnly: data['wifiOnly'] == true,
        );
      }
    } on FormatException {
      // A damaged local setting never blocks opening the library.
    }
    return const BookCoverOptions();
  }
}

class BookCoverPreferences extends ChangeNotifier {
  BookCoverPreferences({this.observeWifi = watchWifiOnly, this.lookupCached});
  final Future<String?> Function(String)? lookupCached;
  static final instance = BookCoverPreferences();
  static const key = 'book_cover_local_v1';
  final VoidCallback Function(ValueChanged<bool>) observeWifi;
  BookCoverOptions _value = const BookCoverOptions();
  BookCoverOptions get value => _value;
  bool _wifi = false;
  bool get offlineOnly => value.wifiOnly && !_wifi;
  VoidCallback? _stop;
  void load(SharedPreferences prefs) =>
      _replace(BookCoverOptions.decode(prefs.get(key)));
  void _replace(BookCoverOptions options) {
    _value = options;
    if (!options.wifiOnly) {
      _stop?.call();
      _stop = null;
      _wifi = false;
    } else {
      _stop ??= observeWifi((connected) {
        if (_wifi == connected) return;
        _wifi = connected;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  Future<void> save(BookCoverOptions options) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = options.encode();
    try {
      if (!await prefs.setString(key, encoded)) {
        throw StateError('Cover settings not saved');
      }
    } catch (_) {
      // Legacy SharedPreferences updates its in-memory map before disk I/O.
      await prefs.reload();
      rethrow;
    }
    _replace(BookCoverOptions.decode(encoded));
  }

  @override
  void dispose() {
    _stop?.call();
    super.dispose();
  }
}

class BookCoverScope extends InheritedNotifier<BookCoverPreferences> {
  const BookCoverScope({
    super.key,
    required super.notifier,
    required super.child,
  });
  static BookCoverPreferences of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BookCoverScope>()?.notifier ??
      BookCoverPreferences.instance;
}
