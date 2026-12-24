import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme_package.dart';

enum ComponentMaterial {
  liquid('液态玻璃'),
  frosted('磨砂玻璃'),
  solid('纯色');

  const ComponentMaterial(this.label);
  final String label;
}

/// Device settings are independent of the active package. A theme can still
/// supply a bundled typeface when the user has not chosen a local override.
class AppearancePreferences extends ChangeNotifier {
  static final instance = AppearancePreferences();
  static const _fontKey = 'appearance_font';
  static const _scaleKey = 'appearance_scale';
  static const _materialKey = 'appearance_material';
  static const fonts = {
    'theme': '跟随主题',
    'system': '系统默认字体',
    'serif': '系统衬线',
    'Home Serif': '内置宋体',
    'monospace': '等宽字体',
  };
  static const scales = [90, 95, 100, 105, 110, 115, 120];
  String _font = 'theme';
  int _scale = 100;
  ComponentMaterial _material = ComponentMaterial.liquid;
  String get font => _font;
  int get scale => _scale;
  ComponentMaterial get material => _material;

  void load(SharedPreferences prefs) {
    final font = prefs.get(_fontKey);
    final scale = prefs.get(_scaleKey);
    _font = font is String && fonts.containsKey(font) ? font : 'theme';
    _scale = scale is int && scales.contains(scale) ? scale : 100;
    _material = ComponentMaterial.values.firstWhere(
      (v) => v.name == prefs.get(_materialKey),
      orElse: () => ComponentMaterial.liquid,
    );
    notifyListeners();
  }

  Future<void> _write(
    Future<bool> Function(SharedPreferences) write,
    VoidCallback apply,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await write(prefs)) {
      throw StateError('Appearance preference not saved');
    }
    apply();
    notifyListeners();
  }

  Future<void> setFont(String value) {
    if (!fonts.containsKey(value)) throw ArgumentError.value(value);
    return _write((sp) => sp.setString(_fontKey, value), () => _font = value);
  }

  Future<void> setScale(int value) {
    if (!scales.contains(value)) throw ArgumentError.value(value);
    return _write((sp) => sp.setInt(_scaleKey, value), () => _scale = value);
  }

  Future<void> setMaterial(ComponentMaterial value) => _write(
    (sp) => sp.setString(_materialKey, value.name),
    () => _material = value,
  );

  ThemeData applyFont(ThemeData theme) {
    if (font == 'theme') return theme;
    return InterfaceFont(font == 'system' ? 'Roboto' : font).apply(theme);
  }

  TextScaler textScaler(TextScaler system) =>
      scale == 100 ? system : _InterfaceScaler(system, scale / 100);
}

/// Carries a device override across pages that rebuild their own ThemeData.
class InterfaceFont extends ThemeExtension<InterfaceFont> {
  const InterfaceFont(this.family);
  final String family;

  ThemeData apply(ThemeData theme) {
    final result = ThemeTypographySpec(fontFamily: family).apply(theme);
    return result.copyWith(extensions: [...result.extensions.values, this]);
  }

  @override
  InterfaceFont copyWith({String? family}) =>
      InterfaceFont(family ?? this.family);

  @override
  InterfaceFont lerp(InterfaceFont? other, double t) =>
      other == null || t < .5 ? this : other;
}

class _InterfaceScaler extends TextScaler {
  const _InterfaceScaler(this.system, this.factor);
  final TextScaler system;
  final double factor;
  @override
  double scale(double fontSize) => system.scale(fontSize) * factor;
  @override
  double get textScaleFactor => scale(14) / 14;
  @override
  bool operator ==(Object other) =>
      other is _InterfaceScaler &&
      other.system == system &&
      other.factor == factor;
  @override
  int get hashCode => Object.hash(system, factor);
}
