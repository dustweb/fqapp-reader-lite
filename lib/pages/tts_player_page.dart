import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/audio_floating_routes.dart';
import '../services/audio_page_theme.dart';
import '../services/book_cover_preferences.dart';
import '../services/audio_playback_choice.dart';
import '../services/narration_roles.dart';
import '../services/system_tts.dart';
import '../widgets/app_motion.dart';
import '../widgets/audio/audio_sleep_timer.dart';
import '../widgets/audio/audio_quick_rows.dart' show sleepTimerLabel;
import '../widgets/audio/tts_live_control_sheet.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_sheet.dart';
import '../widgets/shelf/shelf_cover_image.dart';
import 'system_tts_settings_page.dart';
import 'legado_http_tts_page.dart';

part '../widgets/audio/tts_transcript.dart';
part '../widgets/audio/tts_atmosphere.dart';
part '../widgets/audio/tts_player_panel.dart';

Color _accent(HomePalette p) =>
    p.eink ? Colors.black : p.custom?.accent ?? const Color(0xffe53935);

enum _Mode {
  focus('沉浸'),
  scene('情景'),
  text('原文');

  const _Mode(this.label);
  final String label;
}

typedef _Cue = ({int start, int end, int? line});

/// 本地文本没有封面时，用本书标题排一个可随主题变化的书封。
class _BookJacket extends StatelessWidget {
  const _BookJacket({required this.title, required this.width});
  final String title;
  final double width;

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final ink = p.eink ? p.ink : Color.lerp(p.ink, p.accentText, .3)!;
    return CustomPaint(
      painter: _JacketArt(p.surface, ink, p.eink),
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(width * .12),
          child: Text(
            title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Home Serif',
              fontWeight: FontWeight.bold,
              fontSize: width * .115,
              height: 1.5,
              letterSpacing: width * .012,
              color: ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// The session belongs to AudioPlaybackScope. Switching the presentation must
/// never reopen a chapter or enqueue another utterance.
class TtsPlayerPage extends StatefulWidget {
  const TtsPlayerPage({super.key, required this.tts, this.switchEngine});
  final VoidCallback? switchEngine;
  final SystemTtsPlayback tts;

  @override
  State<TtsPlayerPage> createState() => _TtsPlayerPageState();
}

class _TtsPlayerPageState extends State<TtsPlayerPage> {
  SystemTtsPlayback get tts => widget.tts;
  _Mode _mode = _Mode.focus;
  bool _selected = false;
  String get _modeKey =>
      'tts_mode_v1_${tts.isHttpTts ? "http" : "system"}_${tts.book.bookId}';

  Future<void> _restoreMode() async {
    try {
      final mode = (await SharedPreferences.getInstance()).getString(_modeKey);
      if (!mounted || _selected || tts.closed) return;
      final saved = _Mode.values.where((v) => v.name == mode).firstOrNull;
      if (saved != null &&
          (saved != _Mode.scene ||
              (!tts.isHttpTts && tts.roles?.enabled != false))) {
        setState(() => _mode = saved);
      }
    } catch (_) {
      // A missing preference should not prevent opening the player.
    }
  }

  Future<void> _chooseMode(_Mode mode) async {
    _selected = true;
    setState(() => _mode = mode);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_mode == mode) await prefs.setString(_modeKey, mode.name);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能记住本书模式')));
      }
    }
  }

  Color? _tint;
  int? _preview;
  (String, String, int, NarrationRoles?)? _source;
  List<_Cue> _cues = const [];

  @override
  void initState() {
    super.initState();
    tts.addListener(_changed);
    unawaited(_restoreMode());
    _readChapter();
    if (tts.closed) _changed();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AudioFloatingRouteScope.configure(context, hidden: true);
    if (!_requestedColor &&
        !BookCoverScope.of(context).offlineOnly &&
        !HomePalette.of(context).eink &&
        RegExp(r'^https?://').hasMatch(tts.book.coverUrl)) {
      _requestedColor = true;
      fetchCoverDominant(tts.book.coverUrl).then((color) {
        if (mounted && color != null) setState(() => _tint = color);
      });
    }
  }

  bool _requestedColor = false;

  @override
  void dispose() {
    tts.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (tts.closed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
      return;
    }
    setState(_readChapter);
  }

  void _readChapter() {
    final source = (tts.speechId, tts.spokenText, tts.speechLimit, tts.roles);
    if (source == _source) return;
    _source = source;
    _preview = null;
    final cues = <_Cue>[];
    var pos = 0;
    while (true) {
      final cue = tts.nextCue(pos);
      if (cue == null) break;
      cues.add((start: cue.start, end: cue.end, line: cue.line));
      pos = cue.end;
    }
    _cues = cues;
    if (_mode == _Mode.scene && tts.roles != null && !tts.roles!.enabled) {
      _mode = _Mode.focus;
      _fullscreen = false;
    }
  }

  int get _current {
    var lo = 0, hi = _cues.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_cues[mid].start <= tts.spokenOffset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return math.max(0, lo - 1);
  }

  Future<void> _directory() async {
    final chapters = tts.directory;
    final active = tts.directoryId;
    final height = math.max(
      56.0,
      MediaQuery.textScalerOf(context).scale(16) * 2.6,
    );
    final scroll = ScrollController(
      initialScrollOffset: math.max(0, tts.directoryIndex - 2) * height,
    );
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) => HomeSheetFrame(
        title: '目录',
        body: ListView.builder(
          controller: scroll,
          itemCount: chapters.length,
          itemExtent: height,
          itemBuilder: (context, i) => ListTile(
            selected: chapters[i].itemId == active,
            title: Text(
              chapters[i].title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => Navigator.pop(context, chapters[i].itemId),
          ),
        ),
      ),
    );
    scroll.dispose();
    if (chosen == null || !mounted || tts.closed) return;
    final target = tts.directory.indexWhere((c) => c.itemId == chosen);
    if (target >= 0 && target != tts.directoryIndex) {
      await tts.openDirectoryEntry(target);
    }
  }

  Future<void> _timer() async {
    final choice = await showHomeSheet<SleepTimerChoice>(
      context: context,
      title: '定时关闭',
      children: [
        AudioSleepTimerOptions(current: tts.sleepChoice, autoAdvance: true),
      ],
    );
    if (choice != null && !tts.closed) tts.setSleepTimer(choice);
  }

  bool _fullscreen = false;
  _Panel? _panel;

  void _dismissOverlay() {
    setState(() {
      _fullscreen = false;
      _panel = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final scene = !tts.isHttpTts && tts.roles?.enabled == true;
    final mode = _mode == _Mode.scene && !scene ? _Mode.focus : _mode;
    final full = _fullscreen && mode == _Mode.scene;
    final focus = _preview ?? _current;
    final media = MediaQuery.of(context);
    final animate = !p.eink && AppMotion.enabled(context);
    final overlay = p.dark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
      ),
      child: PopScope(
        canPop: !full && _panel == null,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && mounted) _dismissOverlay();
        },
        child: Scaffold(
          backgroundColor: p.canvas,
          body: Stack(
            fit: StackFit.expand,
            children: [
              if (!p.oled && !p.eink)
                _Atmosphere(
                  tint: _tint,
                  moving: animate && !full && tts.wantPlay && _panel == null,
                  cover: !animate || tts.book.coverUrl.isEmpty
                      ? null
                      : _coverItem,
                ),
              SafeArea(
                minimum:
                    media.size.height >= 780 &&
                        media.orientation == Orientation.portrait
                    ? const EdgeInsets.only(top: 36, bottom: 22)
                    : EdgeInsets.zero,
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final h = bounds.maxHeight;
                    final w = bounds.maxWidth;
                    final landscape = w > h && w >= 520;
                    final small = h < 560;
                    final tiny = h < 445;
                    final inset = landscape
                        ? 34.0
                        : w < 360
                        ? 18.0
                        : 24.0;
                    final bottom = tiny
                        ? 4.0
                        : small
                        ? 16.0
                        : 26.0;
                    final dock = tiny ? 96.0 : 126.0;
                    final maxWidth = landscape ? 980.0 : 760.0;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: maxWidth),
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                inset,
                                tiny
                                    ? 0
                                    : small
                                    ? 10
                                    : 18,
                                inset,
                                full ? 0 : bottom,
                              ),
                              child: Column(
                                children: [
                                  _header(p, scene, mode, full),
                                  if (!full &&
                                      !tiny &&
                                      (scene || tts.isHttpTts))
                                    _status(p, scene),
                                  SizedBox(height: small ? 4 : 10),
                                  Expanded(
                                    child: _stage(
                                      p,
                                      focus,
                                      mode,
                                      landscape: landscape,
                                      short: h < 660,
                                      small: small,
                                      full: full,
                                      animate: animate,
                                    ),
                                  ),
                                  if (!full && !tiny) ...[
                                    SizedBox(height: small ? 8 : 14),
                                    _progress(p, focus),
                                    SizedBox(height: small ? 8 : 12),
                                  ],
                                  if (!full) SizedBox(height: dock),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (_panel != null) ...[
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _dismissOverlay,
                            child: const ColoredBox(color: Colors.black12),
                          ),
                          Positioned(
                            left: inset,
                            right: inset,
                            bottom: bottom + dock + 10,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: 640,
                                  maxHeight: math.max(
                                    0,
                                    h - bottom - dock - 22,
                                  ),
                                ),
                                child: _PlayerPanel(
                                  key: ValueKey(_panel),
                                  panel: _panel!,
                                  tts: tts,
                                  dismiss: _dismissOverlay,
                                  directory: _directory,
                                  timer: _timer,
                                  switchEngine: widget.switchEngine,
                                  openRoles: (name) => showTtsRolesSheet(
                                    context,
                                    tts,
                                    pickVoice: name,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (!full)
                          Positioned(
                            left: inset,
                            right: inset,
                            bottom: bottom,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 640,
                                ),
                                child: _controls(p, focus, tiny),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(HomePalette p, bool scene, _Mode selected, bool full) {
    Widget circle(String hint, IconData icon, VoidCallback tap) => IconButton(
      tooltip: hint,
      onPressed: tap,
      icon: Icon(icon, size: 21),
      style: IconButton.styleFrom(
        fixedSize: const Size.square(42),
        foregroundColor: p.ink,
        backgroundColor: Colors.white.withValues(alpha: .14),
        side: p.eink ? BorderSide(color: p.ink) : null,
      ),
    );
    return SizedBox(
      height: 46,
      child: Row(
        children: [
          circle(
            full ? '退出全屏' : '收起朗读',
            LucideIcons.chevron_down,
            full ? _dismissOverlay : () => Navigator.maybePop(context),
          ),
          Expanded(
            child: Center(
              child: full
                  ? Text(
                      tts.chapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : Container(
                      width: scene ? 188 : 132,
                      height: 32,
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: .15),
                        borderRadius: BorderRadius.circular(10),
                        border: p.eink ? Border.all(color: p.ink) : null,
                      ),
                      child: Row(
                        spacing: 3,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final m in _Mode.values)
                            if (m != _Mode.scene || scene)
                              Expanded(
                                child: Semantics(
                                  selected: selected == m,
                                  child: TextButton(
                                    style: TextButton.styleFrom(
                                      padding: EdgeInsets.zero,
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                      backgroundColor: selected == m
                                          ? _accent(p)
                                          : Colors.transparent,
                                      foregroundColor: selected == m
                                          ? p.onAccent
                                          : p.ink,
                                    ),
                                    onPressed: () {
                                      if (m == _Mode.scene && selected == m) {
                                        setState(() => _fullscreen = true);
                                      } else {
                                        _chooseMode(m);
                                      }
                                    },
                                    child: FittedBox(
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            m.label,
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: selected == m
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                            ),
                                          ),
                                          if (selected == _Mode.scene &&
                                              m == selected)
                                            const Text(
                                              ' 全屏',
                                              style: TextStyle(fontSize: 8),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                        ],
                      ),
                    ),
            ),
          ),
          if (full)
            const SizedBox(width: 48)
          else
            circle(
              '朗读设置',
              LucideIcons.settings,
              () => showTtsLiveControlSheet(context, tts),
            ),
        ],
      ),
    );
  }

  Widget _status(HomePalette p, bool scene) {
    final label = scene
        ? tts.loading
              ? '正在分配当前章节角色…'
              : '当前章节角色已分配 · ${_cues.length} 个片段'
        : 'HTTP 朗读 · ${tts.httpRule!.name}';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => scene
            ? showTtsRolesSheet(context, tts)
            : showTtsLiveControlSheet(context, tts),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            children: [
              if (tts.loading)
                const Padding(
                  padding: EdgeInsets.only(right: 10),
                  child: SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, height: 1.42, color: p.ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  MediaItem get _coverItem => MediaItem(
    id: tts.book.bookId,
    title: tts.book.title,
    cover: tts.book.coverUrl,
    author: '',
    badge: '',
    ep: '',
    kind: 'book',
  );

  Widget _cover(HomePalette p, double width) => Container(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(12),
      boxShadow: p.eink
          ? null
          : const [
              BoxShadow(
                color: Color(0x35000000),
                blurRadius: 12,
                offset: Offset(0, 4),
              ),
            ],
    ),
    child: ShelfCoverImage(
      item: _coverItem,
      width: width,
      height: width * 4 / 3,
      fit: BoxFit.contain,
      radius: 12,
      fallback: _BookJacket(title: tts.book.title, width: width),
    ),
  );

  Widget _identity(HomePalette p, bool compact, bool left) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: left
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        Text(
          tts.book.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: p.ink,
            fontSize: compact ? 15 : 17,
            height: 1.35,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          tts.chapterTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: p.ink.withValues(alpha: .89),
            height: 1.4,
            fontSize: compact ? 11 : 12,
          ),
        ),
      ],
    );
  }

  Widget _stage(
    HomePalette p,
    int current,
    _Mode mode, {
    required bool landscape,
    required bool short,
    required bool small,
    required bool full,
    required bool animate,
  }) {
    if (tts.error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              Text(tts.error!, style: TextStyle(color: p.ink)),
              TextButton(onPressed: tts.resume, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_cues.isEmpty) {
      return Center(
        child: tts.loading
            ? const CircularProgressIndicator()
            : Text('等待朗读', style: TextStyle(color: p.ink)),
      );
    }
    final id = tts.speechId;
    final cues = _cues;

    return LayoutBuilder(
      builder: (context, box) {
        final h = box.maxHeight;
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final compact = small || landscape;
        if (mode != _Mode.focus) {
          return Column(
            children: [
              if (!full && h > 190 * scale) ...[
                _identity(p, compact, false),
                SizedBox(height: compact ? 10 : 16),
              ],
              Expanded(
                child: _Transcript(
                  key: ValueKey((_cues, mode)),
                  tts: tts,
                  cues: _cues,
                  scene: mode == _Mode.scene,
                  current: current,
                  fullscreen: full,
                  compact: compact && !full,
                  onSeek: (i) => tts.seekToSentence(id, cues[i].start),
                ),
              ),
            ],
          );
        }
        final cue = cues[current];
        final identity = h > 145 * scale;
        final gap = small ? 12.0 : 22.0;
        final preferred = small
            ? 128.0
            : short
            ? 164.0
            : 210.0;
        final width = landscape
            ? math.min(short ? 136.0 : 176.0, h * .73)
            : math.min(
                math.min(preferred, box.maxWidth * .75),
                (h - (compact ? 128 : 155) * scale - gap * 2) * .75,
              );
        final sentence = ClipRect(
          child: AnimatedSwitcher(
            duration: Duration(
              milliseconds: animate && _preview == null ? 260 : 0,
            ),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0, .2),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            ),
            child: SingleChildScrollView(
              key: ValueKey((id, cue.start)),
              primary: false,
              child: Text(
                tts.spokenText.substring(cue.start, cue.end).trim(),
                textAlign: landscape ? TextAlign.start : TextAlign.center,
                style: TextStyle(
                  color: p.ink,
                  fontWeight: FontWeight.w600,
                  height: 1.38,
                  fontSize: compact ? 24 : 28,
                ),
              ),
            ),
          ),
        );
        final body = Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: landscape
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            if (!landscape && width >= 86) ...[
              _cover(p, width),
              SizedBox(height: gap),
            ],
            if (identity) ...[
              _identity(p, compact, landscape),
              SizedBox(height: gap),
            ],
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: landscape
                      ? 0
                      : compact
                      ? 84
                      : 118,
                ),
                child: sentence,
              ),
            ),
          ],
        );
        if (!landscape || width < 72) return body;
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _cover(p, width),
            const SizedBox(width: 28),
            Flexible(child: body),
          ],
        );
      },
    );
  }

  Widget _progress(HomePalette p, int current) {
    final id = tts.speechId;
    final count = _cues.length;
    final cues = _cues;
    final canSeek = count > 1 && tts.canSeekSentence;
    return SizedBox(
      height: 32,
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 16,
          trackGap: 6,
          thumbShape: const HandleThumbShape(),
          thumbSize: const WidgetStatePropertyAll(Size(4, 26)),
          trackShape: const GappedSliderTrackShape(),
          overlayShape: SliderComponentShape.noOverlay,
          thumbColor: p.ink,
          disabledThumbColor: p.muted,
          activeTrackColor: p.ink,
          inactiveTrackColor: p.eink
              ? p.line
              : Colors.white.withValues(alpha: p.dark ? .19 : .64),
        ),
        child: Slider(
          key: const ValueKey('tts-progress'),
          padding: const EdgeInsets.symmetric(horizontal: 2),
          max: math.max(1, count - 1).toDouble(),
          value: current.toDouble(),
          semanticFormatterCallback: (n) => '第${n.round() + 1}句，共$count句',
          onChanged: !canSeek
              ? null
              : (n) {
                  if (identical(cues, _cues)) {
                    setState(() => _preview = n.round());
                  }
                },
          onChangeEnd: !canSeek
              ? null
              : (n) {
                  if (!identical(cues, _cues)) return;
                  setState(() => _preview = null);
                  tts.seekToSentence(id, cues[n.round()].start);
                },
        ),
      ),
    );
  }

  Widget _controls(HomePalette p, int current, bool tiny) {
    final motion = !p.eink && AppMotion.enabled(context);
    Widget transport(
      String name,
      IconData icon,
      VoidCallback? action, {
      bool main = false,
    }) {
      final size = tiny
          ? 46.0
          : main
          ? 68.0
          : 50.0;
      final fill = main
          ? Colors.white.withValues(alpha: .94)
          : Colors.white.withValues(alpha: p.dark ? .15 : .6);
      return JellyPress(
        enabled: motion && action != null,
        child: Material(
          shape: CircleBorder(
            side: p.eink || MediaQuery.highContrastOf(context)
                ? BorderSide(color: p.ink)
                : BorderSide.none,
          ),
          color: p.eink ? p.canvas : fill,
          elevation: main && motion ? 7 : 0,
          shadowColor: Colors.black38,
          child: SizedBox.square(
            dimension: size,
            child: IconButton(
              padding: EdgeInsets.zero,
              tooltip: name,
              onPressed: action,
              iconSize: main ? 32 : 25,
              color: main ? Colors.black87 : p.ink,
              disabledColor: p.muted.withValues(alpha: .54),
              icon: main && tts.loading
                  ? !motion
                        ? const Icon(Icons.hourglass_empty, size: 26)
                        : const SizedBox.square(
                            dimension: 26,
                            child: CircularProgressIndicator(
                              strokeWidth: 3,
                              color: Colors.black87,
                              backgroundColor: Colors.black12,
                            ),
                          )
                  : Icon(icon),
            ),
          ),
        ),
      );
    }

    Widget tool(
      _Panel panel,
      String name,
      IconData icon, {
      bool active = false,
    }) {
      final selected = panel == _panel;
      return Expanded(
        child: TextButton(
          onPressed: panel == _Panel.roles && tts.roles == null
              ? null
              : () => setState(() => _panel = selected ? null : panel),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: p.eink ? BorderSide(color: p.ink) : BorderSide.none,
            ),
            foregroundColor: selected
                ? p.onAccent
                : active
                ? p.accentText
                : p.ink,
            backgroundColor: selected
                ? _accent(p)
                : Colors.white.withValues(alpha: p.dark ? .16 : .62),
          ),
          child: FittedBox(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17),
                const SizedBox(width: 5),
                Text(name, style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
        ),
      );
    }

    final buttons = Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        transport(
          '上一章',
          Icons.skip_previous,
          tts.directoryIndex > 0 && !tts.loading
              ? () => tts.openDirectoryEntry(tts.directoryIndex - 1)
              : null,
        ),
        transport(
          tts.wantPlay ? '暂停朗读' : '继续朗读',
          tts.wantPlay ? Icons.pause : Icons.play_arrow,
          tts.toggle,
          main: true,
        ),
        transport(
          '下一章',
          Icons.skip_next,
          tts.directoryIndex + 1 < tts.directory.length && !tts.loading
              ? () => tts.openDirectoryEntry(tts.directoryIndex + 1)
              : null,
        ),
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tiny)
          Row(
            children: [
              Expanded(child: _progress(p, current)),
              const SizedBox(width: 8),
              SizedBox(width: 152, child: buttons),
            ],
          )
        else
          SizedBox(width: 264, child: buttons),
        SizedBox(height: tiny ? 8 : 14),
        Row(
          spacing: 10,
          children: [
            tool(_Panel.chapters, '目录', LucideIcons.list),
            tool(
              _Panel.timer,
              '定时',
              LucideIcons.alarm_clock,
              active: tts.hasSleepTimer,
            ),
            tool(_Panel.engine, '引擎', LucideIcons.settings),
            if (!tts.isHttpTts) tool(_Panel.roles, '角色', LucideIcons.user),
          ],
        ),
      ],
    );
  }
}
