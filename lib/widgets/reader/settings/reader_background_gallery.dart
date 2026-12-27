import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../services/reader_background_library.dart';
import '../../../services/reader_background_textures.dart';
import '../../../services/reader_preferences.dart';
import '../../app_ui/app_ui_scope.dart';
import '../../wenku/wenku_ui.dart';
import '../reader_theme.dart';
import 'reader_settings_widgets.dart';
import 'reader_texture_gallery.dart';

class ReaderBackgroundGallery extends StatefulWidget {
  const ReaderBackgroundGallery({
    super.key,
    required this.initial,
    required this.library,
    required this.onChanged,
    this.onSave,
    this.modeSuffix,
  });

  final ReaderPreferences initial;
  final ReaderBackgroundLibrary library;
  final ValueChanged<ReaderPreferences> onChanged;
  final Future<void> Function()? onSave;
  final String? modeSuffix;

  @override
  State<ReaderBackgroundGallery> createState() =>
      _ReaderBackgroundGalleryState();
}

class _ReaderBackgroundGalleryState extends State<ReaderBackgroundGallery> {
  late ReaderPreferences _value = widget.initial;
  late String _mode =
      widget.modeSuffix ?? (_value.themePreset.isDark ? 'Night' : '');
  final _selected = <String>{};
  List<ReaderGalleryImage> _images = [];
  Set<String>? _used;
  bool _busy = false;
  String? _message;

  bool get _managing => _used != null;
  Set<String> get _available => {
    for (final image in _images)
      if (image.owned && !_used!.contains(image.path)) image.path,
  };

  @override
  void initState() {
    super.initState();
    _run(_load, '背景列表读取失败，请重试');
  }

  Future<void> _load() async {
    _images = await widget.library.list(_value);
  }

  Future<void> _run(Future<void> Function() action, String error) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } catch (_) {
      _message = error;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() => _run(() async {
    final result = await widget.library.pick();
    if (!mounted) return;
    if (result.selected case final path?) {
      await _load();
      if (mounted) _apply(path, 2);
    }
    if (result.failed > 0) _message = '${result.failed} 张图片导入失败，请检查格式和存储空间';
  }, '图片导入失败，请重试');

  void _apply(String path, int type, {bool owned = true}) {
    final current =
        widget.modeSuffix == null || _mode == _value.styleModeSuffix;
    final custom = type == 2 && owned;
    final preset = _mode == 'Night'
        ? ReaderThemePreset.dark
        : widget.initial.themePreset.isDark || widget.initial.themePreset.isEink
        ? ReaderThemePreset.light
        : widget.initial.themePreset;
    final changes = <String, dynamic>{
      'bgType$_mode': type,
      'bgStr$_mode': path,
      'customImageOwned$_mode': custom,
    };
    if (_mode != _value.styleModeSuffix && widget.modeSuffix == null) {
      _value = _value.switchReaderMode(preset);
    }
    _value = _value.copyWith(
      themePreset: widget.modeSuffix == null ? preset : null,
      useCustomImage: current ? custom : null,
      customImageLightText: current && custom && !_value.useCustomImage
          ? _value.style.flag('customImageLightText$_mode', preset.isDark)
          : null,
      customImagePath: current && custom ? path : null,
      clearCustomImagePath: current && !custom,
      clearCustomBackground: current,
      style: _value.style.update(changes),
    );
    widget.onChanged(_value);
    setState(() {});
  }

  Future<void> _manage() => _run(() async {
    if (_managing) {
      _used = null;
      _selected.clear();
      return;
    }
    await widget.onSave?.call();
    _used = await widget.library.usage(_value);
  }, '无法核对背景使用情况，请先保存排版再重试');

  Future<void> _delete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除 ${_selected.length} 张背景？'),
        content: const Text('仅删除应用内的副本，原图会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _run(() async {
      final removed = await widget.library.delete({..._selected}, _value);
      if (removed.length < _selected.length) _message = '部分背景仍在使用或无法删除';
      _selected.clear();
      await _load();
      _used = await widget.library.usage(_value);
    }, '未能删除背景，请重试');
  }

  bool _active(String path, int type) {
    final code = _value.style.integer('bgType$_mode', -1);
    final ref = _value.style.text('bgStr$_mode');
    if (type == 1) {
      return code == 1 && ReaderBackgroundTextures.find(ref)?.fileName == path;
    }
    if (code == 2) return ref == path;
    return code < 1 &&
        _mode == _value.styleModeSuffix &&
        _value.useCustomImage &&
        path == _value.customImagePath;
  }

  Widget _tile(BuildContext context, int index) {
    final image = index < _images.length ? _images[index] : null;
    final texture = image == null
        ? ReaderBackgroundTextures.all[index - _images.length]
        : null;
    final name = image?.name ?? texture!.label;
    final path = image?.path ?? texture!.fileName;
    final type = image == null ? 1 : 2;
    final checked = _managing ? _selected.contains(path) : _active(path, type);
    final reason = !_managing
        ? null
        : _used!.contains(path)
        ? '使用中'
        : !image!.owned
        ? '外部'
        : null;
    final palette = _value.themePreset.paletteOf(context);
    Widget fallback(BuildContext context, Object e, StackTrace? trace) =>
        Center(
          child: Icon(LucideIcons.image_off, color: palette.mutedTextColor),
        );
    return ReaderBackgroundTile(
      tileKey: ValueKey('reader-gallery-$path'),
      palette: palette,
      compact: false,
      multiSelect: _managing,
      status: reason,
      label: image == null ? name : p.withoutExtension(name),
      selected: checked,
      preview: texture != null
          ? Image.asset(
              texture.assetPath,
              fit: BoxFit.cover,
              cacheWidth: 240,
              errorBuilder: fallback,
            )
          : Image.file(
              File(path),
              fit: BoxFit.cover,
              cacheWidth: 240,
              errorBuilder: fallback,
            ),
      onLongPress: () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('背景名称'),
          content: Text(name),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
          ],
        ),
      ),
      onTap: _busy || reason != null
          ? null
          : () {
              if (_managing) {
                setState(() {
                  if (!_selected.add(path)) _selected.remove(path);
                });
              } else if (image == null) {
                _apply(path, type);
              } else {
                _run(() async {
                  if (!await File(path).exists()) {
                    await _load();
                    _message = '图片已不存在，请重新导入';
                  } else if (mounted) {
                    _apply(path, type, owned: image.owned);
                  }
                }, '图片无法读取，请重试');
              }
            },
    );
  }

  Widget _grid(BuildContext context) {
    if (_managing && _images.isEmpty) {
      return Center(
        child: Text(
          '暂无可管理背景',
          style: TextStyle(
            color: _value.themePreset.paletteOf(context).mutedTextColor,
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        const gutter = ReaderPanelStyle.gutter;
        const gap = 10.0;
        final scaler = MediaQuery.textScalerOf(context);
        final columns =
            ((box.maxWidth - 2 * gutter + gap) / (scaler.scale(12) * 3 + 48))
                .floor()
                .clamp(2, 4);
        final width =
            (box.maxWidth - 2 * gutter - gap * (columns - 1)) / columns;
        final delegate = SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 14,
          crossAxisSpacing: gap,
          mainAxisExtent: width * 1.22 + 6 + scaler.scale(18),
        );
        Widget section(String title, int offset, int count) =>
            SliverMainAxisGroup(
              slivers: [
                SliverToBoxAdapter(
                  child: ReaderSettingsSectionHeader(title: title),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: gutter),
                  sliver: SliverGrid.builder(
                    gridDelegate: delegate,
                    itemCount: count,
                    itemBuilder: (context, i) => _tile(context, offset + i),
                  ),
                ),
              ],
            );
        return CustomScrollView(
          key: const ValueKey('reader-gallery-scroll'),
          slivers: [
            if (_images.isNotEmpty) section('我的背景', 0, _images.length),
            if (!_managing)
              section(
                '内置纹理',
                _images.length,
                ReaderBackgroundTextures.all.length,
              ),
          ],
        );
      },
    );
  }

  Widget _managementBar(BuildContext context) {
    final palette = _value.themePreset.paletteOf(context);
    final available = _available;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const ReaderSettingsDivider(),
        Padding(
          padding: ReaderPanelStyle.rowPadding,
          child: OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.center,
            children: [
              Text(
                '已选 ${_selected.length}',
                style: TextStyle(fontSize: 13, color: palette.mutedTextColor),
              ),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  TextButton(
                    onPressed: _busy || available.isEmpty
                        ? null
                        : () => setState(() => _selected.addAll(available)),
                    child: const Text('全选'),
                  ),
                  TextButton(
                    onPressed: _busy || available.isEmpty
                        ? null
                        : () => setState(() {
                            final other = available.difference(_selected);
                            _selected
                              ..clear()
                              ..addAll(other);
                          }),
                    child: const Text('反选'),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: Theme.of(context).colorScheme.error,
                    ),
                    onPressed: _busy || _selected.isEmpty
                        ? null
                        : () => _delete(context),
                    icon: const Icon(LucideIcons.trash, size: 16),
                    label: const Text('删除'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final preset = _value.themePreset;
    final palette = preset.paletteOf(context);
    final classic = AppUiScope.isClassic(context);
    final manage = Text(
      _managing ? '完成' : '管理',
      style: TextStyle(
        color: _busy ? palette.mutedTextColor : palette.accentColor,
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
    );
    return ReaderSettingsSheetFrame(
      preset: preset,
      title: _managing ? '管理背景' : '阅读背景',
      closeTooltip: '关闭图库',
      scrollKey: const ValueKey('reader-background-gallery'),
      actions: [
        if (!_managing)
          if (classic)
            IconButton(
              tooltip: '导入图片',
              onPressed: _busy ? null : _import,
              icon: Icon(LucideIcons.plus, size: 20, color: palette.textColor),
            )
          else
            GlassIconButton(
              label: '导入图片',
              icon: CupertinoIcons.plus,
              onPressed: _busy ? null : _import,
            ),
        if (!classic && !_managing) const SizedBox(width: 6),
        if (classic)
          TextButton(onPressed: _busy ? null : _manage, child: manage)
        else
          GlassTextButton(
            compact: true,
            onPressed: _busy ? null : _manage,
            child: manage,
          ),
        if (!classic) const SizedBox(width: 6),
      ],
      body: Builder(
        builder: (context) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_managing && widget.modeSuffix == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: ReaderSettingsChipRow(
                  children: [
                    for (final mode in const {'': '日间', 'Night': '夜间'}.entries)
                      ReaderSettingsChip(
                        label: mode.value,
                        selected: mode.key == _mode,
                        onTap: _busy
                            ? null
                            : () => setState(() => _mode = mode.key),
                      ),
                  ],
                ),
              ),
            if (_busy)
              LinearProgressIndicator(minHeight: 2, color: palette.accentColor),
            if (_message != null)
              TextButton(
                onPressed: () => _run(_load, '背景列表读取失败，请重试'),
                child: Text(_message!),
              ),
            Expanded(child: _grid(context)),
            if (_managing) _managementBar(context),
          ],
        ),
      ),
    );
  }
}
