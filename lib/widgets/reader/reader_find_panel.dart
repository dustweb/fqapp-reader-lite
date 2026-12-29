import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show
        Drag,
        GestureBinding,
        PointerDeviceKind,
        PointerDownEvent,
        PointerEvent,
        PointerMoveEvent,
        PointerPanZoomStartEvent,
        PointerPanZoomUpdateEvent,
        PointerScrollEvent,
        PointerSignalEvent,
        VerticalDragGestureRecognizer;
import 'package:flutter/rendering.dart'
    show
        GrowthDirection,
        RenderObject,
        RenderObjectVisitor,
        RenderSliverList,
        RenderViewport,
        ViewportOffset;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/desktop_platform.dart' show isMediaDesktop;
import '../../services/reader_preferences.dart';
import '../../services/reader_search_options.dart';
import '../../services/reader_search_isolate.dart';
import '../app_ui/app_ui_scope.dart';
import '../wenku/app_search_field.dart';
import '../wenku/wenku_archive.dart';
import '../wenku/wenku_glass.dart';
import 'reader_panel_scroll_anchor.dart';
import 'reader_theme.dart';
import 'settings/reader_settings_widgets.dart';

@immutable
class ReaderFindParagraph {
  const ReaderFindParagraph({required this.start, required this.text});

  /// Global display offset from ReaderChapterLayout.blocks. The caller omits
  /// title and image blocks; offsets therefore need not be contiguous.
  final int start;
  final String text;
}

@immutable
class ReaderFindMatch {
  const ReaderFindMatch({
    required this.start,
    required this.end,
    required this.paragraph,
  });

  /// Global, UTF-16 display offsets; [end] is exclusive.
  final int start;
  final int end;
  final int paragraph;
}

@immutable
class ReaderFindPanelSelection {
  const ReaderFindPanelSelection({
    required this.query,
    required this.options,
    required this.matches,
    required this.selectedIndex,
  });

  final String query;
  final ReaderSearchOptions options;
  final List<ReaderFindMatch> matches;
  final int selectedIndex;
}

class ReaderFindResult {
  ReaderFindResult(List<ReaderFindMatch> matches, {this.truncated = false})
    : matches = List.unmodifiable(matches);

  const ReaderFindResult.empty() : matches = const [], truncated = false;

  final List<ReaderFindMatch> matches;
  final bool truncated;
}

ReaderFindResult _searchParagraphs(
  ({
    List<ReaderFindParagraph> paragraphs,
    String query,
    ReaderSearchOptions options,
  })
  input,
) {
  final pattern = compileReaderSearchPattern(input.query, input.options);
  final matches = <ReaderFindMatch>[];
  for (var index = 0; index < input.paragraphs.length; index++) {
    final paragraph = input.paragraphs[index];
    for (final match in pattern.allMatches(paragraph.text)) {
      if (match.start == match.end) continue;
      if (matches.length == 500) {
        return ReaderFindResult(matches, truncated: true);
      }
      matches.add(
        ReaderFindMatch(
          start: paragraph.start + match.start,
          end: paragraph.start + match.end,
          paragraph: index,
        ),
      );
    }
  }
  return ReaderFindResult(matches);
}

Object? _searchParagraphsIsolate(Object? input) => _searchParagraphs(
  input!
      as ({
        List<ReaderFindParagraph> paragraphs,
        String query,
        ReaderSearchOptions options,
      }),
);

/// Literal searches above 64 Ki code units run off the UI isolate. Regular
/// expressions always run in a cancellable worker with a deadline.
Future<ReaderFindResult> findInReader(
  List<ReaderFindParagraph> paragraphs,
  String query, {
  ReaderSearchOptions options = const ReaderSearchOptions(),
  ReaderSearchCancellation? cancellation,
}) async {
  final term = query.trim();
  if (term.isEmpty || term.length > 120) {
    return const ReaderFindResult.empty();
  }
  if (options.regularExpression) {
    compileReaderSearchPattern(term, options);
  }
  final input = (
    paragraphs: List<ReaderFindParagraph>.of(paragraphs),
    query: term,
    options: options,
  );
  final length = paragraphs.fold<int>(0, (sum, p) => sum + p.text.length);
  if (options.regularExpression) {
    return runReaderSearchBounded<ReaderFindResult>(
      _searchParagraphsIsolate,
      input,
      deadline: const Duration(seconds: 2),
      cancellation: cancellation,
    );
  }
  return length > 64 * 1024
      ? compute(_searchParagraphs, input)
      : _searchParagraphs(input);
}

/// Ported from Wenku8_Flutter ebcd7f1 lib/reader_find.dart: header, glass search
/// field, sliver spacing and excerpt geometry. Returns a global display match.
class ReaderFindPanel extends StatefulWidget {
  const ReaderFindPanel({
    super.key,
    required this.paragraphs,
    required this.preset,
    this.autofocus = false,
    this.initialQuery = '',
    this.previousSelection,
    this.initialOptions = const ReaderSearchOptions(),
    this.preferredParagraph,
    this.preferredOffset,
    this.onCancellationStartedForTesting,
  });

  final List<ReaderFindParagraph> paragraphs;
  final ReaderThemePreset preset;
  final bool autofocus;
  final ReaderFindPanelSelection? previousSelection;
  final ReaderSearchOptions initialOptions;

  /// 来自校对报告的定位目标：结果列表优先展示该段、离 [preferredOffset]
  /// 最近的命中。
  final int? preferredParagraph;
  final int? preferredOffset;

  @visibleForTesting
  final ValueChanged<ReaderSearchCancellation>? onCancellationStartedForTesting;

  /// 预填的查找词。重复与冗余报告用它把用户带到重复的那一句。
  final String initialQuery;

  /// The field and the reader use the same desktop shortcuts. Leave key
  /// repeats, platform shortcuts and input method confirmation alone.
  static int? navigationStep(KeyEvent event) {
    if (!isMediaDesktop || event is! KeyDownEvent) return null;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return null;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return null;
    }
    return keyboard.isShiftPressed ? -1 : 1;
  }

  /// Both debounce and explicit submission must wait for the IME to commit.
  static bool isComposing(TextEditingValue value) =>
      value.composing.isValid && !value.composing.isCollapsed;

  @override
  State<ReaderFindPanel> createState() => _ReaderFindPanelState();
}

typedef _FindLayout = ({
  Size size,
  TextScaler scaler,
  bool classic,
  bool compact,
});

class _ReaderFindPanelState extends State<ReaderFindPanel> {
  final _query = TextEditingController();
  late final _queryFocus = FocusNode(onKeyEvent: _onFieldKey);
  int? _pendingStep;
  final _scroll = ScrollController(keepScrollOffset: false);
  final _headerScroll = ScrollController();
  ScrollHoldController? _headerHold;
  Drag? _headerDrag;
  late var _anchor = ReaderPanelScrollAnchor(_scroll);
  late TextEditingValue _lastInput;
  int _origin = 0;
  bool _browsing = false;
  ({int index, double inset})? _deferredRow;
  bool _expandAfterScroll = false;
  _FindLayout? _layout;
  Timer? _debounce;
  int _generation = 0;
  ReaderSearchCancellation? _cancellation;
  bool _searching = false;
  bool _failed = false;
  String? _searchError;
  ReaderSearchOptions _options = const ReaderSearchOptions();
  ReaderFindResult _result = const ReaderFindResult.empty();
  int _currentIndex = -1;
  bool _captureScheduled = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.trim().isNotEmpty) {
      // 先填词再挂监听，避免赋值时触发 setState。
      _query.text = widget.initialQuery;
    }
    _options = widget.initialOptions;
    _lastInput = _query.value;
    _query.addListener(_inputChanged);
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search();
      });
    }
    // Row geometry is only safe to read after layout. Capturing on scroll and
    // after builds keeps the anchor fresh for a style switch.
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    // Movement after a resize supersedes the pre-resize position.
    _deferredRow = null;
    if (_scroll.hasClients) {
      final position = _scroll.position;
      // Ignore overscroll on a list that already fits in the viewport.
      _browsing =
          position.pixels
              .clamp(position.minScrollExtent, position.maxScrollExtent)
              .abs() >
          .5;
    }
    _scheduleAnchorCapture();
  }

  void _scheduleAnchorCapture() {
    if (_captureScheduled) return;
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (mounted) _anchor.capture();
    });
  }

  bool _onScrollEnd(ScrollEndNotification notification) {
    if (notification.depth == 0 &&
        (_deferredRow != null || _expandAfterScroll)) {
      // Capture the final drag or fling delta before rebuilding taller rows.
      WidgetsBinding.instance.endOfFrame.then((_) {
        if (mounted &&
            (_deferredRow != null || _expandAfterScroll) &&
            _scroll.hasClients &&
            !_scroll.position.isScrollingNotifier.value) {
          setState(() {});
        }
      });
    }
    return false;
  }

  // Reflow from a stable row, not a pixel offset accumulated across rows
  // whose heights have changed. Height-only changes can keep the same list.
  double? _updateLayout(
    Size size,
    TextScaler scaler,
    bool classic,
    bool compact,
  ) {
    final old = _layout;
    final next = (
      size: size,
      scaler: scaler,
      classic: classic,
      compact: compact,
    );
    final deferred = _deferredRow;
    if (old == next && deferred == null) return null;
    _layout = next;
    final sameStyle =
        old != null &&
        old.scaler == scaler &&
        old.classic == classic &&
        old.compact == compact;
    // The viewport aligns an unbrowsed list itself. Recenter a browsed list
    // when its row heights or wrapping may have changed.
    if (deferred == null &&
        (old == null ||
            (sameStyle && (old.size.width == size.width || !_browsing)))) {
      return null;
    }
    // Dismissing the keyboard can resize the panel during a drag. Keep the
    // active scrollable attached until the gesture ends.
    final row = deferred ?? (_browsing ? _anchor.visibleRow : null);
    if (_scroll.hasClients && _scroll.position.isScrollingNotifier.value) {
      _deferredRow = row;
      return null;
    }
    _deferredRow = null;
    if (row == null || row.index >= _result.matches.length) return null;
    // Consecutive width changes usually keep the same split. Preserve the
    // scrollable and its mounted rows when only their wrapping changes.
    if (_origin != row.index) {
      _origin = row.index;
      _anchor = ReaderPanelScrollAnchor(_scroll);
    }
    _scheduleAnchorCapture();
    return row.inset;
  }

  @override
  void didUpdateWidget(ReaderFindPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.paragraphs, widget.paragraphs)) _edited();
  }

  void _inputChanged() {
    final value = _query.value;
    final old = _lastInput;
    _lastInput = value;
    if (old.text.trim() == value.text.trim() &&
        ReaderFindPanel.isComposing(old) ==
            ReaderFindPanel.isComposing(value)) {
      return;
    }
    _edited();
  }

  void _edited() {
    // Keys and measured positions only belong to one result set.
    _anchor = ReaderPanelScrollAnchor(_scroll);
    _pendingStep = null;
    _cancellation?.cancel();
    _debounce?.cancel();
    _generation++;
    final term = _query.text.trim();
    final ready =
        !ReaderFindPanel.isComposing(_query.value) &&
        term.isNotEmpty &&
        term.length <= 120;
    setState(() {
      _failed = false;
      _searchError = null;
      _result = const ReaderFindResult.empty();
      _currentIndex = -1;
      _origin = 0;
      _layout = null;
      _deferredRow = null;
      _expandAfterScroll = false;
      _browsing = false;
      _searching = ready;
    });
    if (ready) {
      _debounce = Timer(const Duration(milliseconds: 180), _search);
    }
  }

  Future<void> _search() async {
    _debounce?.cancel();
    if (ReaderFindPanel.isComposing(_query.value)) return;
    _cancellation?.cancel();
    final generation = ++_generation;
    final cancellation = _cancellation = ReaderSearchCancellation();
    widget.onCancellationStartedForTesting?.call(cancellation);
    setState(() {
      _searching = true;
      _failed = false;
    });
    try {
      final result = await findInReader(
        widget.paragraphs,
        _query.text,
        options: _options,
        cancellation: cancellation,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _result = _prioritize(result);
        _currentIndex = _previousIndex();
        _origin = math.max(0, _currentIndex);
        _layout = null;
        _deferredRow = null;
        _expandAfterScroll = false;
        _browsing = false;
        _searching = false;
      });
      final step = _pendingStep;
      _pendingStep = null;
      if (step != null && _queryFocus.hasPrimaryFocus) {
        _openMatch(step);
      }
    } on FormatException catch (error) {
      if (!mounted || generation != _generation) return;
      _pendingStep = null;
      setState(() {
        _searchError = error.message;
        _searching = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      _pendingStep = null;
      setState(() {
        _failed = true;
        _searching = false;
      });
    }
  }

  ReaderFindResult _prioritize(ReaderFindResult result) {
    final preferredParagraph = widget.preferredParagraph;
    if (preferredParagraph == null ||
        result.matches.isEmpty ||
        !result.matches.any((m) => m.paragraph == preferredParagraph)) {
      return result;
    }
    final preferredOffset = widget.preferredOffset;
    final indexed = result.matches.indexed.toList(growable: false);
    indexed.sort((a, b) {
      final aPreferred = a.$2.paragraph == preferredParagraph;
      final bPreferred = b.$2.paragraph == preferredParagraph;
      if (aPreferred != bPreferred) return aPreferred ? -1 : 1;
      if (aPreferred && preferredOffset != null) {
        final aDistance = (a.$2.start - preferredOffset).abs();
        final bDistance = (b.$2.start - preferredOffset).abs();
        if (aDistance != bDistance) return aDistance.compareTo(bDistance);
      }
      return a.$1.compareTo(b.$1);
    });
    return ReaderFindResult([
      for (final item in indexed) item.$2,
    ], truncated: result.truncated);
  }

  KeyEventResult _onFieldKey(FocusNode node, KeyEvent event) {
    final step = ReaderFindPanel.navigationStep(event);
    if (step == null || ReaderFindPanel.isComposing(_query.value)) {
      return KeyEventResult.ignored;
    }
    if (_searching || _failed) {
      // Reuse a running search. Edits cancel both the search and the jump.
      _pendingStep = step;
      if (_failed || _debounce?.isActive == true) unawaited(_search());
    } else {
      _openMatch(step);
    }
    return KeyEventResult.handled;
  }

  // Reopening the panel can reorder preferred matches. Locate the previous
  // hit by its display range, rather than reusing an index in the new list.
  int _previousIndex() {
    final previous = widget.previousSelection;
    if (previous == null ||
        previous.selectedIndex < 0 ||
        previous.selectedIndex >= previous.matches.length ||
        previous.query != _query.text.trim() ||
        previous.options != _options ||
        widget.preferredParagraph != null) {
      return -1;
    }
    final hit = previous.matches[previous.selectedIndex];
    return _result.matches.indexWhere(
      (m) => m.start == hit.start && m.end == hit.end,
    );
  }

  void _openMatch(int step) {
    final total = _result.matches.length;
    if (total == 0 || ModalRoute.isCurrentOf(context) == false) return;
    final current = _currentIndex;
    final index = current < 0
        ? (step > 0 ? 0 : total - 1)
        : (current + step) % total;
    Navigator.pop(context, _selectionFor(index));
  }

  Widget _searchOptions() {
    final options = ReaderSearchOptionControls(
      value: _options,
      onChanged: (value) {
        _options = value;
        _edited();
      },
    );
    final enabled = !_searching && !_failed && _result.matches.isNotEmpty;
    final density = isMediaDesktop
        ? VisualDensity.compact
        : VisualDensity.standard;
    return Row(
      children: [
        Expanded(child: options),
        IconButton(
          key: const ValueKey('reader-find-previous'),
          tooltip: isMediaDesktop ? '上一个匹配项（Shift + Enter）' : '上一个匹配项',
          visualDensity: density,
          onPressed: enabled ? () => _openMatch(-1) : null,
          icon: const Icon(Icons.keyboard_arrow_up, size: 18),
        ),
        IconButton(
          key: const ValueKey('reader-find-next'),
          tooltip: isMediaDesktop ? '下一个匹配项（Enter）' : '下一个匹配项',
          visualDensity: density,
          onPressed: enabled ? () => _openMatch(1) : null,
          icon: const Icon(Icons.keyboard_arrow_down, size: 18),
        ),
      ],
    );
  }

  String get _status {
    if (ReaderFindPanel.isComposing(_query.value)) return '完成输入后查找';
    if (_searchError != null) return '正则表达式无效：$_searchError';
    if (_failed) return '查找失败，请重试';
    if (_searching) return '正在查找…';
    if (_query.text.trim().isEmpty) return '仅查找已加载的本章正文，点按结果跳到原文。';
    if (_query.text.trim().length > 120) return '查找文字请控制在 120 字以内';
    if (_result.matches.isEmpty) return '本章没有匹配文字';
    final index = _currentIndex;
    if (index >= 0) {
      final position = '第 ${index + 1} / ${_result.matches.length} 处匹配';
      return _result.truncated ? '$position · 仅显示前 500 处' : position;
    }
    if (_result.truncated) return '显示前 500 处匹配，请缩短查找范围';
    return '${_result.matches.length} 处匹配';
  }

  Widget _statusText(Color color) => Semantics(
    liveRegion: !_searching && !ReaderFindPanel.isComposing(_query.value),
    child: Text(
      _status,
      key: const ValueKey('reader-find-status'),
      style: TextStyle(fontSize: 12, color: color),
    ),
  );

  @override
  void dispose() {
    _cancellation?.cancel();
    _generation++;
    _debounce?.cancel();
    _anchor.cancel();
    _scroll.removeListener(_onScroll);
    _queryFocus.dispose();
    _query.dispose();
    _cancelHeaderDrag();
    _headerScroll.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleAnchorCapture();
    return Theme(
      data: widget.preset.theme(Theme.of(context)),
      child: Builder(
        builder: (context) => AppUiScope.isClassic(context)
            ? _buildClassic(context)
            : _buildArchive(context),
      ),
    );
  }

  // Keep navigation reachable when restoring a distant match. On short
  // screens the controls scroll independently, leaving room for a result.
  Widget _panelBody({
    required List<Widget> header,
    required Widget results,
    bool scrollResultsFromHeader = false,
  }) => LayoutBuilder(
    builder: (context, bounds) {
      final reserve = math.min(72.0, bounds.maxHeight * .4);
      final controls = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: header,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: bounds.maxHeight - reserve),
            child: scrollResultsFromHeader
                ? _archiveHeader(context, controls)
                : SingleChildScrollView(primary: false, child: controls),
          ),
          Expanded(child: results),
        ],
      );
    },
  );

  Widget _archiveHeader(BuildContext context, Widget controls) {
    final behavior = ScrollConfiguration.of(context);
    return Actions(
      actions: {ScrollIntent: _FindResultsScrollAction(_scroll)},
      child: Listener(
        onPointerSignal: (event) => _scrollResultsFromHeader(context, event),
        child: RawGestureDetector(
          gestures: <Type, GestureRecognizerFactory>{
            _FindHeaderDragRecognizer:
                GestureRecognizerFactoryWithHandlers<_FindHeaderDragRecognizer>(
                  _FindHeaderDragRecognizer.new,
                  (recognizer) {
                    recognizer.supportedDevices = behavior.dragDevices;
                    recognizer.gestureSettings =
                        MediaQuery.maybeGestureSettingsOf(context);
                    recognizer.velocityTrackerBuilder = behavior
                        .velocityTrackerBuilder(context);
                    recognizer.canStart = (dy) => _headerDragTarget(dy) != null;
                    recognizer.onDown = _holdHeaderScroll;
                    recognizer.onStart = (details) =>
                        _startHeaderDrag(recognizer, details);
                    recognizer.onUpdate = (details) =>
                        _headerDrag?.update(details);
                    recognizer.onEnd = (details) => _headerDrag?.end(details);
                    recognizer.onCancel = _cancelHeaderDrag;
                  },
                ),
          },
          excludeFromSemantics: true,
          // Use one drag recognizer for the header and the results. The header
          // scrollable still owns wheel events, keyboard actions and semantics.
          child: ScrollConfiguration(
            behavior: behavior.copyWith(dragDevices: const {}),
            child: SingleChildScrollView(
              primary: false,
              controller: _headerScroll,
              child: ScrollConfiguration(behavior: behavior, child: controls),
            ),
          ),
        ),
      ),
    );
  }

  void _scrollResultsFromHeader(
    BuildContext context,
    PointerSignalEvent event,
  ) {
    if (event is! PointerScrollEvent) return;
    final swapAxes =
        event.kind == PointerDeviceKind.mouse &&
        HardwareKeyboard.instance.logicalKeysPressed.any(
          ScrollConfiguration.of(context).pointerAxisModifiers.contains,
        );
    final delta = swapAxes ? event.scrollDelta.dx : event.scrollDelta.dy;
    final position = _scrollablePosition(_scroll);
    if (position == null || delta == 0) return;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return;

    // The header's Scrollable is hit first and wins whenever it can scroll.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      position.pointerScroll(delta);
      event.respond(allowPlatformDefault: false);
    });
  }

  ScrollPosition? _scrollablePosition(ScrollController controller) {
    if (!controller.hasClients) return null;
    final position = controller.position;
    if (!position.hasContentDimensions ||
        !position.physics.shouldAcceptUserOffset(position)) {
      return null;
    }
    return position;
  }

  ScrollPosition? _headerDragTarget(double dy) {
    if (dy == 0) return null;
    final header = _scrollablePosition(_headerScroll);
    if (header != null && _canDrag(header, dy)) return header;
    final results = _scrollablePosition(_scroll);
    return results != null && _canDrag(results, dy) ? results : null;
  }

  bool _canDrag(ScrollPosition position, double dy) => dy < 0
      ? position.pixels < position.maxScrollExtent
      : position.pixels > position.minScrollExtent;

  void _holdHeaderScroll(DragDownDetails details) {
    if (!_headerScroll.hasClients) return;
    final position = _headerScroll.position;
    if (position.isScrollingNotifier.value) {
      _headerHold = position.hold(() => _headerHold = null);
    }
  }

  void _startHeaderDrag(
    _FindHeaderDragRecognizer recognizer,
    DragStartDetails details,
  ) {
    final target = _headerDragTarget(recognizer.distance);
    if (target != null) {
      recognizer.minFlingDistance = target.physics.minFlingDistance;
      recognizer.minFlingVelocity = target.physics.minFlingVelocity;
      recognizer.maxFlingVelocity = target.physics.maxFlingVelocity;
      _headerDrag = target.drag(details, () => _headerDrag = null);
    }
    _headerHold?.cancel();
  }

  void _cancelHeaderDrag() {
    _headerHold?.cancel();
    _headerDrag?.cancel();
  }

  String _rowId(int index) {
    final match = _result.matches[index];
    return '${match.start}:${match.end}';
  }

  // Place the selected result at scroll offset zero. Earlier rows grow
  // upwards and later rows downwards, regardless of their individual heights.
  Widget _results({
    required bool classic,
  }) => NotificationListener<ScrollEndNotification>(
    onNotification: _onScrollEnd,
    child: LayoutBuilder(
      builder: (context, bounds) {
        final scaler = MediaQuery.textScalerOf(context);
        final short = bounds.maxHeight < scaler.scale(140);
        // Keyboard dismissal can share a frame with the latest drag.
        // Keep the compact rows until that movement has been laid out,
        // then expand from the final visible row, including any fling.
        _expandAfterScroll =
            !short &&
            _layout?.compact == true &&
            _scroll.hasClients &&
            _scroll.position.isScrollingNotifier.value;
        final compact = short || _expandAfterScroll;
        final previousAnchor = _anchor;
        final focused = FocusManager.instance.primaryFocus;
        final inset = _updateLayout(bounds.biggest, scaler, classic, compact);
        var restoreFocus =
            previousAnchor != _anchor &&
                focused is _FindResultFocusNode &&
                focused.anchor == previousAnchor
            ? focused.index
            : null;
        if (restoreFocus != null) {
          // Lazy rows built by a later scroll must not take keyboard focus.
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => restoreFocus = null,
          );
        }
        Widget builder(BuildContext context, int index) => _resultRow(
          index,
          _preview(
            context,
            index,
            classic: classic,
            compact: compact,
            restoreFocus: index == restoreFocus,
          ),
        );
        const center = ValueKey('reader-find-origin');
        final split = _origin;
        final count = _result.matches.length;
        return Padding(
          key: ObjectKey(_anchor),
          padding: EdgeInsets.symmetric(horizontal: classic ? 0 : 14),
          child: _FindResultsView(
            key: const ValueKey('reader-find-results'),
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            center: center,
            alignmentLayout:
                split > 0 && _deferredRow == null && !_expandAfterScroll
                ? _layout
                : null,
            restoreInset: inset,
            semanticChildCount: count,
            slivers: [
              if (split > 0)
                _FindResultSliver(
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => builder(context, split - i - 1),
                    childCount: split,
                    semanticIndexCallback: (_, i) => split - i - 1,
                  ),
                ),
              _FindResultSliver(
                key: center,
                delegate: SliverChildBuilderDelegate(
                  (context, i) => builder(context, split + i),
                  childCount: count - split,
                  semanticIndexOffset: split,
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  Widget _resultRow(int index, Widget child) {
    return KeyedSubtree(
      key: _anchor.keyFor(_rowId(index), index: index),
      child: index != _currentIndex
          ? child
          : Semantics(
              selected: true,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: widget.preset
                      .paletteOf(context)
                      .accentColor
                      .withValues(alpha: .12),
                  border: Border(
                    left: BorderSide(
                      width: 3,
                      color: widget.preset.paletteOf(context).textColor,
                    ),
                  ),
                ),
                child: child,
              ),
            ),
    );
  }

  /// Classic: the pre-#291 Material panel — search field, status/retry row,
  /// divider and a plain result list inside the shared reader sheet frame.
  Widget _buildClassic(BuildContext context) {
    final preset = widget.preset;
    return ReaderSettingsSheetFrame(
      preset: preset,
      title: '章内查找',
      closeTooltip: '关闭章内查找',
      scrollKey: const ValueKey('reader-find-scroll'),
      maxHeightFactor: MediaQuery.viewInsetsOf(context).bottom > 0 ? 1 : .78,
      body: _panelBody(
        header: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
            child: _classicSearchField(preset),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _searchOptions(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: _statusText(preset.paletteOf(context).mutedTextColor),
                ),
                if (_failed)
                  TextButton(
                    onPressed: _search,
                    style: TextButton.styleFrom(
                      foregroundColor: preset.paletteOf(context).accentColor,
                    ),
                    child: const Text('重试'),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: preset.paletteOf(context).borderColor),
        ],
        results: _classicResults(preset),
      ),
    );
  }

  Widget _classicResults(ReaderThemePreset preset) {
    if (_searching || _failed) return const SizedBox.shrink();
    if (_query.text.trim().isEmpty) {
      return Center(
        child: Text(
          '输入要找的文字',
          style: TextStyle(color: preset.paletteOf(context).mutedTextColor),
        ),
      );
    }
    return _result.matches.isEmpty
        ? const SizedBox.shrink()
        : _results(classic: true);
  }

  Widget _classicSearchField(ReaderThemePreset preset) =>
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: _query,
        builder: (context, value, _) => TextField(
          key: const ValueKey('reader-find-field'),
          focusNode: _queryFocus,
          controller: _query,
          autofocus: true,
          textInputAction: TextInputAction.search,
          style: TextStyle(
            color: preset.paletteOf(context).textColor,
            fontSize: 14,
          ),
          onSubmitted: (_) => _search(),
          decoration: InputDecoration(
            hintText: '查找当前章节文字',
            hintStyle: TextStyle(
              color: preset.paletteOf(context).mutedTextColor,
            ),
            prefixIcon: Icon(
              LucideIcons.search,
              size: 20,
              color: preset.paletteOf(context).mutedTextColor,
            ),
            suffixIcon: value.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清空',
                    color: preset.paletteOf(context).mutedTextColor,
                    onPressed: _query.clear,
                    icon: const Icon(LucideIcons.x),
                  ),
            filled: true,
            fillColor: preset.paletteOf(context).fieldColor,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: preset.isEink
                  ? BorderSide(color: preset.paletteOf(context).borderColor)
                  : BorderSide.none,
            ),
          ),
        ),
      );

  ReaderFindPanelSelection _selectionFor(int index) => ReaderFindPanelSelection(
    query: _query.text.trim(),
    options: _options,
    matches: List.unmodifiable(_result.matches),
    selectedIndex: index,
  );

  Widget _preview(
    BuildContext context,
    int index, {
    required bool classic,
    required bool compact,
    required bool restoreFocus,
  }) {
    final palette = widget.preset.paletteOf(context);
    final match = _result.matches[index];
    final paragraph = widget.paragraphs[match.paragraph];
    final text = paragraph.text;
    final localStart = match.start - paragraph.start;
    final localEnd = match.end - paragraph.start;
    var start = compact ? localStart : math.max(0, localStart - 24);
    // A regex can span the entire paragraph. Bound only the rendered excerpt.
    var previewEnd = math.min(localEnd, localStart + 192);
    if (previewEnd < localEnd && _isLowSurrogate(text.codeUnitAt(previewEnd))) {
      previewEnd++;
    }
    var end = previewEnd < localEnd
        ? previewEnd
        : math.min(text.length, localEnd + 56);
    // Do not cut a supplementary character at preview edges.
    if (start > 0 && _isLowSurrogate(text.codeUnitAt(start))) start--;
    if (end < text.length && _isLowSurrogate(text.codeUnitAt(end))) end++;
    void select() {
      FocusScope.of(context).unfocus();
      Navigator.pop(context, _selectionFor(index));
    }

    final title =
        '第 ${match.paragraph + 1} 段 · ${classic ? '第 ${index + 1} 处' : index + 1}';
    final child = Padding(
      padding: compact
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 4)
          : classic
          ? const EdgeInsets.fromLTRB(20, 8, 16, 8)
          : const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!compact) ...[
            Text(
              title,
              style: TextStyle(
                fontSize: classic ? 11 : 12,
                color: classic
                    ? palette.mutedTextColor
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            SizedBox(height: classic ? 4 : 5),
          ],
          Text.rich(
            TextSpan(
              style: classic
                  ? TextStyle(
                      fontSize: 14,
                      height: 1.45,
                      color: palette.textColor,
                    )
                  : null,
              children: [
                TextSpan(
                  text:
                      '${start > 0 ? '…' : ''}'
                      '${text.substring(start, localStart)}',
                ),
                TextSpan(
                  text: text.substring(localStart, previewEnd),
                  style: TextStyle(
                    color: classic ? palette.accentColor : null,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                TextSpan(
                  text:
                      '${text.substring(previewEnd, end)}'
                      '${end < text.length ? '…' : ''}',
                ),
              ],
            ),
            maxLines: compact ? 1 : 4,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
    final content = compact
        ? Semantics(
            label: title,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Align(
                alignment: Alignment.centerLeft,
                heightFactor: 1,
                child: child,
              ),
            ),
          )
        : child;
    return _FindResultTap(
      anchor: _anchor,
      index: index,
      classic: classic,
      restoreFocus: restoreFocus,
      onTap: select,
      child: content,
    );
  }

  Widget _buildArchive(BuildContext context) => SizedBox(
    key: const ValueKey('reader-find-scroll'),
    height: math.min(520, MediaQuery.sizeOf(context).height * .64),
    child: _panelBody(
      scrollResultsFromHeader: true,
      header: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 14, 8),
          child: Row(
            children: [
              const Expanded(
                child: ArchiveSection(
                  title: '章内查找',
                  code: 'READER / TEXT QUERY',
                ),
              ),
              GlassIconButton(
                icon: CupertinoIcons.xmark,
                label: '关闭章内查找',
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppSearchField(
                inputKey: const ValueKey('reader-find-field'),
                focusNode: _queryFocus,
                controller: _query,
                hint: '查找当前章节文字',
                autofocus: widget.autofocus,
                onSubmitted: (_) => _search(),
              ),
              _searchOptions(),
              const SizedBox(height: 12),
              _statusText(Theme.of(context).colorScheme.onSurfaceVariant),
              if (_failed)
                GlassTextButton(onPressed: _search, child: const Text('重试')),
            ],
          ),
        ),
      ],
      results: _searching || _failed || _result.matches.isEmpty
          ? const SizedBox.shrink()
          : _results(classic: false),
    ),
  );

  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;
}

/// Claim a header gesture only when one of its scroll positions can move in
/// that direction. Otherwise let the enclosing sheet handle the drag.
class _FindHeaderDragRecognizer extends VerticalDragGestureRecognizer {
  _FindHeaderDragRecognizer() {
    onlyAcceptDragOnThreshold = true;
  }

  late bool Function(double dy) canStart;
  bool _tracking = false;
  double distance = 0;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      !_tracking && super.isPointerAllowed(event);

  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) =>
      !_tracking && super.isPointerPanZoomAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _tracking = true;
    distance = 0;
    super.addAllowedPointer(event);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    _tracking = true;
    distance = 0;
    super.addAllowedPointerPanZoom(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    switch (event) {
      case PointerMoveEvent():
        distance += event.delta.dy;
      case PointerPanZoomUpdateEvent():
        distance = event.pan.dy;
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind kind,
    double? deviceTouchSlop,
  ) =>
      super.hasSufficientGlobalDistanceToAccept(kind, deviceTouchSlop) &&
      canStart(distance);

  @override
  void didStopTrackingLastPointer(int pointer) {
    _tracking = false;
    super.didStopTrackingLastPointer(pointer);
  }
}

class _FindResultFocusNode extends FocusNode {
  _FindResultFocusNode(this.anchor, this.index);

  final ReaderPanelScrollAnchor anchor;
  final int index;
}

class _FindResultTap extends StatefulWidget {
  const _FindResultTap({
    required this.anchor,
    required this.index,
    required this.classic,
    required this.restoreFocus,
    required this.onTap,
    required this.child,
  });

  final ReaderPanelScrollAnchor anchor;
  final int index;
  final bool classic;
  final bool restoreFocus;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_FindResultTap> createState() => _FindResultTapState();
}

class _FindResultTapState extends State<_FindResultTap> {
  late final _focus = _FindResultFocusNode(widget.anchor, widget.index);

  @override
  void initState() {
    super.initState();
    if (widget.restoreFocus) _focus.requestFocus();
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = ValueKey('reader-find-result-${widget.index}');
    return widget.classic
        ? InkWell(
            key: key,
            focusNode: _focus,
            onTap: widget.onTap,
            child: widget.child,
          )
        : JellyTapSurface(
            key: key,
            focusNode: _focus,
            onTap: widget.onTap,
            child: widget.child,
          );
  }
}

/// Reveal clipped header controls and status first, then scroll the results.
class _FindResultsScrollAction extends ScrollAction {
  _FindResultsScrollAction(this.controller);

  final ScrollController controller;

  @override
  void invoke(ScrollIntent intent, [BuildContext? context]) {
    final header = context == null
        ? null
        : Scrollable.maybeOf(context)?.position;
    if (header != null && header.hasContentDimensions) {
      final canScrollHeader = switch (intent.direction) {
        AxisDirection.up => header.pixels > header.minScrollExtent + .5,
        AxisDirection.down => header.pixels < header.maxScrollExtent - .5,
        _ => false,
      };
      if (canScrollHeader) {
        super.invoke(intent, context);
        return;
      }
    }
    if (controller.hasClients) {
      final position = controller.position;
      final results = position.context.notificationContext;
      if (results != null &&
          position.hasContentDimensions &&
          position.maxScrollExtent > position.minScrollExtent &&
          axisDirectionToAxis(intent.direction) == Axis.vertical) {
        super.invoke(intent, results);
        return;
      }
    }
    super.invoke(intent, context);
  }
}

class _FindResultsView extends CustomScrollView {
  const _FindResultsView({
    super.key,
    required super.controller,
    required super.keyboardDismissBehavior,
    required super.center,
    required super.semanticChildCount,
    required super.slivers,
    required this.alignmentLayout,
    required this.restoreInset,
  });

  final _FindLayout? alignmentLayout;
  final double? restoreInset;

  @override
  Widget buildViewport(
    BuildContext context,
    ViewportOffset offset,
    AxisDirection axisDirection,
    List<Widget> slivers,
  ) => _FindResultsViewport(
    axisDirection: axisDirection,
    crossAxisDirection: Viewport.getDefaultCrossAxisDirection(
      context,
      axisDirection,
    ),
    offset: offset,
    center: center,
    slivers: slivers,
    alignmentLayout: alignmentLayout,
    restoreInset: restoreInset,
  );
}

class _FindResultsViewport extends Viewport {
  _FindResultsViewport({
    required super.axisDirection,
    required super.crossAxisDirection,
    required super.offset,
    required super.center,
    required super.slivers,
    required this.alignmentLayout,
    required this.restoreInset,
  });

  final _FindLayout? alignmentLayout;
  final double? restoreInset;

  @override
  _RenderFindResultsViewport createRenderObject(BuildContext context) =>
      _RenderFindResultsViewport(
        axisDirection: axisDirection,
        crossAxisDirection: crossAxisDirection!,
        offset: offset,
        alignmentLayout: alignmentLayout,
        restoreInset: restoreInset,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFindResultsViewport renderObject,
  ) {
    renderObject
      ..axisDirection = axisDirection
      ..crossAxisDirection = crossAxisDirection!
      ..offset = offset
      ..alignmentLayout = alignmentLayout
      ..restoreInset = restoreInset;
  }
}

class _FindResultSliver extends SliverList {
  const _FindResultSliver({super.key, required super.delegate});

  @override
  _RenderFindResultSliver createRenderObject(BuildContext context) =>
      _RenderFindResultSliver(
        childManager: context as SliverMultiBoxAdaptorElement,
      );
}

class _RenderFindResultSliver extends RenderSliverList {
  _RenderFindResultSliver({required super.childManager});

  double? firstRowHeight;

  @override
  void performLayout() {
    super.performLayout();
    if (constraints.growthDirection == GrowthDirection.reverse) return;
    final row = firstChild;
    firstRowHeight = row != null && row.hasSize && indexOf(row) == 0
        ? row.size.height
        : null;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (constraints.growthDirection == GrowthDirection.forward) {
      super.visitChildrenForSemantics(visitor);
      return;
    }
    // The backward sliver's children are stored from the center upwards.
    for (var child = lastChild; child != null; child = childBefore(child)) {
      visitor(child);
    }
  }
}

/// Align the short tail in the layout that measured it, before painting.
/// The two slivers provide their extents without building the entire list.
class _RenderFindResultsViewport extends RenderViewport {
  _RenderFindResultsViewport({
    required super.axisDirection,
    required super.crossAxisDirection,
    required super.offset,
    required this._alignmentLayout,
    required this._restoreInset,
  });

  _FindLayout? _alignmentLayout;
  _FindLayout? _alignedLayout;
  double? _restoreInset;
  double _spaceAbove = 0;
  double _tailAnchor = 0;

  @override
  double get anchor => _tailAnchor;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    // Scrollable takes its scroll index from the first visible semantic node.
    // The default viewport visits the forward sliver before the backward one.
    final children = <RenderObject>[];
    super.visitChildrenForSemantics(children.add);
    children.reversed.forEach(visitor);
  }

  set alignmentLayout(_FindLayout? value) {
    if (_alignmentLayout == value) return;
    _alignmentLayout = value;
    markNeedsLayout();
  }

  set restoreInset(double? value) {
    if (_restoreInset == value) return;
    _restoreInset = value;
    if (value != null) markNeedsLayout();
  }

  @override
  void performLayout() {
    final height = size.height;
    final inset = _restoreInset;
    _restoreInset = null;
    if (inset != null && offset.pixels != 0) {
      // Measure the first row of the forward sliver even when its old
      // inset would hide the row at the new size.
      offset.correctBy(-offset.pixels);
    }
    // Keep the previous pixel alignment while an active gesture defers reflow.
    _tailAnchor = height > 0 ? (_spaceAbove / height).clamp(0.0, 1.0) : 0;
    super.performLayout();
    _alignTail(height);

    final forward = center;
    final position = offset;
    if (inset == null ||
        forward is! _RenderFindResultSliver ||
        position is! ScrollPosition) {
      return;
    }
    // Keep the row visible if reflow made it shorter than the saved inset.
    final target = inset < (forward.firstRowHeight ?? 0) ? inset : 0.0;
    final delta = math.min(target, position.maxScrollExtent) - position.pixels;
    if (delta.abs() > .5) {
      position.correctBy(delta);
      super.performLayout();
    }
  }

  void _alignTail(double height) {
    if (_alignmentLayout == _alignedLayout) return;
    _alignedLayout = _alignmentLayout;
    final selected = center;
    if (_alignmentLayout == null || selected == null || height == 0) return;

    final tail = selected.geometry!.scrollExtent;
    final bottom = anchor * height - offset.pixels + tail;
    if (offset.pixels.abs() > .5 && bottom >= height - .5) return;

    final space = math.max(0.0, height - tail);
    if ((space - anchor * height).abs() > .5) {
      _spaceAbove = space;
      _tailAnchor = space / height;
      super.performLayout();
    }

    // Now the earlier sliver has had enough room to lay out all the rows
    // needed to fill the space. If it runs out, align the first row instead.
    final preceding = childBefore(selected)?.geometry?.scrollExtent ?? 0;
    if (space - preceding > .5) {
      _spaceAbove = preceding;
      _tailAnchor = preceding / height;
      super.performLayout();
    }
  }
}
