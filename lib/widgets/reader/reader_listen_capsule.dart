import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../pages/audio_page.dart' show ReaderAudioBridge;
import '../../services/system_tts.dart';

/// A view of the borrowed player, with only the operations its engine supports.
class ReaderMenuPlayback {
  const ReaderMenuPlayback({
    required this.playing,
    required this.progress,
    required this.rate,
    required this.onToggle,
    required this.onStop,
    required this.onMore,
    this.onPreviousSentence,
    this.onNextSentence,
    this.onPreviousChapter,
    this.onNextChapter,
    this.onSeek,
    this.onRate,
    this.sleepMinutes = 0,
    this.sleepAtChapterEnd = false,
    this.onSleepMinutes,
  });

  final bool playing;
  final double progress;
  final double rate;
  final VoidCallback? onToggle;
  final VoidCallback onStop;
  final VoidCallback onMore;
  final VoidCallback? onPreviousSentence;
  final VoidCallback? onNextSentence;
  final VoidCallback? onPreviousChapter;
  final VoidCallback? onNextChapter;
  final ValueChanged<double>? onSeek;
  final ValueChanged<double>? onRate;
  final int sleepMinutes;
  final bool sleepAtChapterEnd;
  final ValueChanged<int>? onSleepMinutes;
}

/// Keeps TTS preference I/O outside the menu's frequently rebuilt playback view.
class ReaderClassicPlaybackHost extends StatefulWidget {
  const ReaderClassicPlaybackHost({
    super.key,
    required this.bookId,
    required this.builder,
  });

  final String bookId;
  final Widget Function(BuildContext, ReaderMenuPlayback?) builder;

  @override
  State<ReaderClassicPlaybackHost> createState() =>
      _ReaderClassicPlaybackHostState();
}

class _ReaderClassicPlaybackHostState extends State<ReaderClassicPlaybackHost> {
  double? _rate;
  Future<void> _rateWrites = Future<void>.value();

  @override
  void initState() {
    super.initState();
    unawaited(_loadRate());
  }

  Future<void> _loadRate() async {
    final preferences = await SystemTtsPreferences.load();
    if (mounted) setState(() => _rate = preferences.rate);
  }

  void _setRate(double rate) {
    setState(() => _rate = rate);
    // Preserve slider event order: a slow native reply must not save an older
    // value after the user's final drag or step.
    _rateWrites = _rateWrites
        .then((_) async {
          if (!mounted) return;
          await ReaderAudioBridge.setClassicSystemRate(context, rate);
        })
        .catchError((Object error) async {
          if (!mounted) return;
          await _loadRate();
          if (!mounted) return;
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('语速设置失败，请重试')));
        });
  }

  @override
  Widget build(BuildContext context) => ReaderAudioBridge.buildClassicMenu(
    context,
    bookId: widget.bookId,
    systemRate: _rate,
    onSystemRate: _setRate,
    builder: widget.builder,
  );
}

/// Borrows the global player without binding it to the book being read.
class ReaderListenCapsuleHost extends StatelessWidget {
  const ReaderListenCapsuleHost({
    super.key,
    required this.monochrome,
    this.onOpenBook,
  });

  final bool monochrome;

  /// 点封面「回到书页」：菜单本身就长在书页上，收起菜单即可，不再叠层。
  final VoidCallback? onOpenBook;

  @override
  Widget build(BuildContext context) => ReaderAudioBridge.buildMenuPlayer(
    context,
    monochrome: monochrome,
    onOpenBook: onOpenBook,
  );
}

/// 阅读页向菜单里的胶囊开放「换引擎接续」的通道。
///
/// 胶囊三点选完引擎要立即按新引擎把这本书接上，别让用户关掉再重进。其
/// 中「作品音频 → 系统朗读」需要整本正文来构造 [SystemTtsBook]，只有
/// 阅读页拿得出，所以胶囊在菜单里时由阅读页把这个 Inherited 挂在祖先链
/// 上：胶囊经 [ReaderAudioBridge.resumeWithEngine] 查到它，交给阅读页自
/// 己的起播逻辑。阅读页不在场（听书页、全局胶囊）自然查不到，走降级。
class ReaderEngineSwitch extends InheritedWidget {
  const ReaderEngineSwitch({
    super.key,
    required this.bookId,
    required this.onSwitch,
    required super.child,
  });

  /// 接续只认这本书：胶囊挂着别书会话时不抢。
  final String bookId;

  /// 按新偏好从当前页起播；阅读页传 `_openListening(fromPage: true)`。
  final Future<void> Function() onSwitch;

  static ReaderEngineSwitch? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ReaderEngineSwitch>();

  @override
  bool updateShouldNotify(ReaderEngineSwitch oldWidget) =>
      bookId != oldWidget.bookId;
}
