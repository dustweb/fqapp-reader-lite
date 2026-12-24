import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as paths;
import '../services/app_theme_style.dart';
import '../services/shelf_store.dart';

import '../models/media_item.dart';
import '../services/book_cover_preferences.dart';
import '../services/theme_package.dart';
import '../services/theme_package_files.dart';
import '../widgets/book_cover_template.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_widgets.dart';

class BookCoverSettingsPage extends StatefulWidget {
  const BookCoverSettingsPage({super.key, this.files});
  final ThemePackageFiles? files;
  @override
  State<BookCoverSettingsPage> createState() => _BookCoverSettingsPageState();
}

class _BookCoverSettingsPageState extends State<BookCoverSettingsPage> {
  final _store = BookCoverPreferences.instance;
  late final _files = widget.files ?? bookCoverFiles;
  late BookCoverOptions _draft = _store.value;
  final _created = <String>{};
  bool _night = false;
  bool _busy = false;
  bool _saving = false;

  Brightness get _brightness => _night ? Brightness.dark : Brightness.light;
  CoverDesign get _current => _draft.design(_brightness);
  void _set(BookCoverOptions next) => setState(() => _draft = next);
  void _update(CoverDesign next) =>
      _set(_night ? _draft.copyWith(night: next) : _draft.copyWith(day: next));

  Future<void> _discard(Iterable<String> candidates) async {
    final unused = candidates.toSet()..removeAll(_store.value.paths);
    if (unused.isEmpty) return;
    try {
      // A user may also paste a preset path (including a file URI) into
      // the single-book editor. Never delete on an incomplete shelf snapshot.
      final shelf = ShelfStore.instance;
      final revision = shelf.listenable.value;
      final ready = shelf.isReady;
      final draftOnly = _created.toSet();
      final referenced = <String>{};
      if (ready) {
        for (final entry in shelf.records()) {
          final value = entry.item.cover.trim();
          if (value.isEmpty ||
              value.startsWith('http:') ||
              value.startsWith('https:')) {
            continue;
          }
          final local = value.toLowerCase().startsWith('file:')
              ? Uri.parse(value).toFilePath()
              : value;
          // Preset names are unique. Comparing names also covers aliased
          // directories and avoids filesystem I/O for every local book.
          referenced.add(paths.basename(paths.normalize(local)).toLowerCase());
        }
      }
      await _files.discardDraftBackgrounds(
        unused,
        retainedPackages: AppThemeStyleStore.instance.themes,
        canDelete: (path) =>
            (ready
                ? shelf.isReady && shelf.listenable.value == revision
                : draftOnly.contains(path)) &&
            !referenced.contains(paths.basename(path).toLowerCase()) &&
            !_store.value.paths.contains(path),
      );
    } on Exception {
      // A cleanup failure must not undo a successfully saved preference.
    }
  }

  @override
  void dispose() {
    if (!_saving) unawaited(_discard(_created));
    super.dispose();
  }

  Future<void> _pick(bool album) async {
    if (_busy) return;
    final design = _current;
    final spec = design.spec;
    if (album && spec.albumPaths.length >= ThemeCoverSpec.maxAlbumImages) {
      return;
    }
    setState(() => _busy = true);
    try {
      final path = await _files.pickImageAsset();
      if (path == null) return;
      if (!mounted) {
        await _discard([path]);
        return;
      }
      _created.add(path);
      _update(
        design.copyWith(
          spec: album
              ? spec.copyWith(
                  albumPaths: [...spec.albumPaths, path],
                  rotateAlbum: true,
                )
              : spec.copyWith(defaultCoverPath: path),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法读取图片，请换一张重试')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _saving = true;
    });
    final old = _store.value;
    try {
      await _store.save(_draft);
      unawaited(_discard([...old.paths, ..._created]));
      _created.clear();
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('封面设置未保存，请重试')));
      } else {
        unawaited(_discard(_created));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _saving = false;
        });
      }
    }
  }

  Widget _switch(
    String label,
    bool on,
    ValueChanged<bool> change, {
    String? note,
  }) => SettingsRow(
    title: label,
    subtitle: note,
    showChevron: false,
    onTap: () => change(!on),
    trailing: SettingsSwitch(
      value: on,
      onChanged: change,
      semanticLabel: label,
    ),
  );

  Widget _preview(CoverDesign design) {
    final p = HomePalette.of(context);
    final ink = _night ? Colors.white : const Color(0xff362c26);
    final sample = MediaItem(
      id: 'preview',
      title: '山海来信',
      author: '林间',
      cover: '',
      badge: '',
      ep: '',
      kind: 'book',
    );
    Widget cover(double width) {
      final spec = design.spec;
      Widget art = BookCoverTemplate(
        item: sample,
        design: design,
        brightness: _brightness,
      );
      if (spec.overlay) {
        art = Stack(
          fit: StackFit.expand,
          children: [
            art,
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Color(0x99000000)],
                ),
              ),
            ),
          ],
        );
      }
      return SizedBox(
        width: width,
        height: width * 1.4,
        child: fitBookCover(
          spec.shape == 'oval'
              ? ClipOval(child: art)
              : ClipRRect(
                  borderRadius: BorderRadius.circular(
                    spec.shape == 'square' ? 0 : 6,
                  ),
                  child: art,
                ),
          design.ratio,
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      decoration: BoxDecoration(
        color: _night ? const Color(0xff222126) : const Color(0xfff5eae0),
        borderRadius: BorderRadius.circular(HomePalette.panelRadiusOf(context)),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          Expanded(flex: 4, child: Center(child: cover(86))),
          Container(height: 88, width: 1, color: ink.withValues(alpha: .12)),
          const SizedBox(width: 12),
          Expanded(
            flex: 6,
            child: Row(
              children: [
                cover(44),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        sample.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ink,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        sample.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: ink.withValues(alpha: .7),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _images(ThemeCoverSpec spec) {
    final full = spec.albumPaths.length >= ThemeCoverSpec.maxAlbumImages;
    return SettingsGroupCard(
      children: [
        SettingsRow(
          title: '默认图片',
          subtitle: spec.defaultCoverPath != null
              ? '轻点更换图片'
              : spec.albumPaths.isEmpty
              ? '未选择时使用文字封面'
              : '未选择时使用图集封面',
          onTap: () => _pick(false),
          trailing: spec.defaultCoverPath == null
              ? null
              : IconButton(
                  tooltip: '移除默认图片',
                  icon: const Icon(Icons.close),
                  onPressed: () => _update(
                    _current.copyWith(
                      spec: spec.copyWith(clearDefaultCover: true),
                    ),
                  ),
                ),
        ),
        SettingsRow(
          title: '封面图集',
          subtitle:
              '${spec.albumPaths.length} / ${ThemeCoverSpec.maxAlbumImages} 张',
          enabled: !full,
          onTap: full ? null : () => _pick(true),
          trailing: full
              ? null
              : const Icon(Icons.add_photo_alternate_outlined),
        ),
        if (spec.albumPaths.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (index, path) in spec.albumPaths.indexed)
                  Semantics(
                    button: true,
                    label: '移除第 ${index + 1} 张',
                    child: InkWell(
                      onTap: () {
                        final paths = [...spec.albumPaths]..removeAt(index);
                        _update(
                          _current.copyWith(
                            spec: spec.copyWith(
                              albumPaths: paths,
                              rotateAlbum: paths.isNotEmpty && spec.rotateAlbum,
                            ),
                          ),
                        );
                      },
                      child: Stack(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: Image.file(
                              File(path),
                              width: 56,
                              height: 76,
                              cacheWidth: 150,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => const SizedBox(
                                width: 56,
                                height: 76,
                                child: Icon(Icons.broken_image_outlined),
                              ),
                            ),
                          ),
                          const Positioned(
                            right: 0,
                            top: 0,
                            child: CircleAvatar(
                              radius: 11,
                              backgroundColor: Colors.black54,
                              child: Icon(
                                Icons.close,
                                size: 15,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _switch(
            '按书分配图集',
            spec.rotateAlbum,
            (v) =>
                _update(_current.copyWith(spec: spec.copyWith(rotateAlbum: v))),
            note: '同一本书固定使用同一张图，优先于默认图片',
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final themeSpec = Theme.of(context).extension<ThemePresentation>()?.covers;
    final design = _draft.custom
        ? _current
        : CoverDesign(
            spec: themeSpec ?? const ThemeCoverSpec(),
            title: themeSpec?.resolveCoverPath() == null,
            author: themeSpec?.resolveCoverPath() == null,
          );
    final spec = design.spec;
    final editable = _draft.custom && (!_night || !_draft.nightFollowsDay);
    return SettingsPresentation(
      child: PopScope(
        canPop: !_busy,
        child: SettingsScaffold(
          title: '封面设置',
          actions: [
            TextButton(
              key: const Key('cover-apply'),
              onPressed: _busy ? null : _apply,
              child: Text(_saving ? '保存中' : '应用'),
            ),
          ],
          body: SafeArea(
            top: false,
            child: AbsorbPointer(
              absorbing: _busy,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Expanded(
                              child: SettingsSectionHeader(title: '模板预览'),
                            ),
                            for (final night in [false, true])
                              TextButton(
                                onPressed: () => setState(() => _night = night),
                                style: TextButton.styleFrom(
                                  foregroundColor: night == _night
                                      ? p.accentText
                                      : p.muted,
                                  backgroundColor: night == _night
                                      ? p.soft
                                      : null,
                                ),
                                child: Text(night ? '夜间' : '日间'),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        _preview(design),
                        const SizedBox(height: 14),
                        SettingsGroupCard(
                          children: [
                            _switch(
                              '自定义封面',
                              _draft.custom,
                              (v) => _set(_draft.copyWith(custom: v)),
                              note: _draft.custom ? '仅在本机生效，保留原主题包' : '当前跟随主题',
                            ),
                            if (_draft.custom && _night)
                              _switch(
                                '夜间沿用日间',
                                _draft.nightFollowsDay,
                                (v) =>
                                    _set(_draft.copyWith(nightFollowsDay: v)),
                                note: '关闭后可单独编辑夜间模板',
                              ),
                          ],
                        ),
                        if (editable) ...[
                          Row(
                            children: [
                              Expanded(
                                child: SettingsSectionHeader(
                                  title: _night ? '夜间模板' : '日间模板',
                                ),
                              ),
                              TextButton(
                                onPressed: () => _update(const CoverDesign()),
                                child: const Text('恢复默认'),
                              ),
                            ],
                          ),
                          _images(spec),
                          const SizedBox(height: 12),
                          SettingsGroupCard(
                            children: [
                              SettingsRow(
                                title: '封面形状',
                                trailing: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    value: spec.shape,
                                    items: const [
                                      DropdownMenuItem(
                                        value: 'rounded',
                                        child: Text('圆角'),
                                      ),
                                      DropdownMenuItem(
                                        value: 'square',
                                        child: Text('直角'),
                                      ),
                                      DropdownMenuItem(
                                        value: 'oval',
                                        child: Text('椭圆'),
                                      ),
                                    ],
                                    onChanged: (v) => _update(
                                      design.copyWith(
                                        spec: spec.copyWith(shape: v),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              SettingsRow(
                                title: '显示比例',
                                trailing: DropdownButtonHideUnderline(
                                  child: DropdownButton<CoverRatio>(
                                    value: design.ratio,
                                    items: [
                                      for (final ratio in CoverRatio.values)
                                        DropdownMenuItem(
                                          value: ratio,
                                          child: Text(ratio.label),
                                        ),
                                    ],
                                    onChanged: (v) =>
                                        _update(design.copyWith(ratio: v)),
                                  ),
                                ),
                              ),
                              _switch(
                                '显示书名',
                                design.title,
                                (v) => _update(design.copyWith(title: v)),
                              ),
                              _switch(
                                '显示作者',
                                design.author,
                                (v) => _update(design.copyWith(author: v)),
                              ),
                              _switch(
                                '底部渐变遮罩',
                                spec.overlay,
                                (v) => _update(
                                  design.copyWith(
                                    spec: spec.copyWith(overlay: v),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 20),
                        const SettingsSectionHeader(title: '加载规则'),
                        const SizedBox(height: 10),
                        SettingsGroupCard(
                          children: [
                            _switch(
                              '优先使用默认封面',
                              _draft.preferTemplate,
                              (v) => _set(_draft.copyWith(preferTemplate: v)),
                              note: '保留单书指定的封面',
                            ),
                            _switch(
                              '仅 Wi-Fi 加载网络封面',
                              _draft.wifiOnly,
                              (v) => _set(_draft.copyWith(wifiOnly: v)),
                              note: '其他网络下使用已缓存图片或默认封面',
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            '适用于书架、搜索和详情中的书籍封面。短剧和漫剧海报保持原样。',
                            style: TextStyle(color: p.muted, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
