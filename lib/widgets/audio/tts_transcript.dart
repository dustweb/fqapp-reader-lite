part of '../../pages/tts_player_page.dart';

class _Transcript extends StatefulWidget {
  const _Transcript({
    super.key,
    required this.tts,
    required this.cues,
    required this.scene,
    required this.fullscreen,
    required this.compact,
    required this.current,
    required this.onSeek,
  });
  final SystemTtsPlayback tts;
  final List<_Cue> cues;
  final bool scene, fullscreen, compact;
  final int current;
  final ValueChanged<int> onSeek;

  @override
  State<_Transcript> createState() => _TranscriptState();
}

class _TranscriptState extends State<_Transcript> {
  final _center = UniqueKey();
  final _scroll = ScrollController(keepScrollOffset: false);
  int? _browsing;
  late final Map<String, int> _cast = _castOrder();

  Map<String, int> _castOrder() {
    final roles = widget.tts.roles;
    final order = <String, int>{};
    if (roles != null && widget.scene) {
      for (var i = 0; i < roles.lines.length; i++) {
        final name = roles.speaker(i);
        if (name != NarrationRoles.narrator) {
          order.putIfAbsent(name, () => order.length);
        }
      }
    }
    return order;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _follow() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _browsing = null);
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final center = _browsing ?? widget.current;
    // Two lazy slivers keep the current cue at offset zero even with bubbles
    // of different heights. Freeze that origin while browsing older lines.
    final list = NotificationListener<UserScrollNotification>(
      onNotification: (event) {
        if (event.direction != ScrollDirection.idle && _browsing == null) {
          setState(() => _browsing = center);
        }
        return false;
      },
      child: CustomScrollView(
        controller: _scroll,
        center: _center,
        anchor: widget.fullscreen ? .45 : .36,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverList.builder(
            itemCount: center,
            itemBuilder: (_, i) => _row(center - 1 - i, p),
          ),
          SliverList.builder(
            key: _center,
            itemCount: widget.cues.length - center,
            itemBuilder: (_, i) => _row(center + i, p),
          ),
        ],
      ),
    );
    return Stack(
      children: [
        if (p.eink)
          list
        else
          ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0, .07, .93, 1],
              colors: [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
            ).createShader(rect),
            child: list,
          ),
        if (_browsing != null)
          Positioned(
            right: 14,
            bottom: 4,
            child: FilledButton.icon(
              onPressed: _follow,
              icon: const Icon(LucideIcons.locate, size: 16),
              style: FilledButton.styleFrom(
                backgroundColor: HomePalette.accentStrongOf(context),
                foregroundColor: p.onAccent,
              ),
              label: const Text('回到当前句'),
            ),
          ),
      ],
    );
  }

  Widget _bubble(
    String name,
    String text,
    bool current,
    HomePalette p,
    VoidCallback jump,
    VoidCallback correct,
  ) {
    final right = (_cast[name] ?? 0).isOdd;
    final full = widget.fullscreen;
    final mood = widget.tts.supportsDelivery
        ? widget.tts.roles?.deliveryFor(name)?.mood.resolve(text).label
        : null;
    final fill = right ? _accent(p) : p.surface;
    final color = right ? p.onAccent : p.ink;
    final avatar = IconButton(
      tooltip: '为$name选择音色',
      onPressed: () => showTtsRolesSheet(context, widget.tts, pickVoice: name),
      padding: EdgeInsets.zero,
      alignment: Alignment.topCenter,
      icon: CircleAvatar(
        radius: widget.compact ? 17 : 19,
        backgroundColor: Color.lerp(p.surface, _accent(p), right ? .23 : .12),
        foregroundColor: p.ink,
        child: Text(
          name.isEmpty ? '？' : name.characters.first,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
    );
    final body = Material(
      color: fill,
      elevation: p.eink
          ? 0
          : current
          ? 8
          : 3,
      shadowColor: Colors.black26,
      shape: RoundedRectangleBorder(
        side: p.eink || (current && !right)
            ? BorderSide(
                color: p.eink ? p.ink : _accent(p).withValues(alpha: .52),
              )
            : BorderSide.none,
        borderRadius: BorderRadius.circular(13),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: jump,
        onLongPress: correct,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: full ? 15 : 13,
            vertical: full ? 11 : 10,
          ),
          child: Column(
            crossAxisAlignment: right
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                textDirection: right ? TextDirection.rtl : TextDirection.ltr,
                children: [
                  Flexible(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: color.withValues(alpha: .88),
                      ),
                    ),
                  ),
                  if (mood != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      mood,
                      style: TextStyle(
                        color: color.withValues(alpha: .72),
                        fontSize: 10,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 5),
              Text(
                text,
                style: TextStyle(
                  color: color,
                  height: 1.5,
                  fontWeight: current ? FontWeight.w600 : FontWeight.w400,
                  fontSize: widget.compact
                      ? 14
                      : full
                      ? 16
                      : 15,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Align(
      alignment: right ? Alignment.centerRight : Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: full ? .88 : .86,
        child: Row(
          textDirection: right ? TextDirection.rtl : TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            avatar,
            Flexible(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: right ? null : -4,
                    right: right ? -4 : null,
                    top: 16,
                    child: Transform.rotate(
                      angle: math.pi / 4,
                      child: ColoredBox(
                        color: fill,
                        child: const SizedBox.square(dimension: 10),
                      ),
                    ),
                  ),
                  body,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(int i, HomePalette p) {
    final cue = widget.cues[i];
    final text = widget.tts.spokenText.substring(cue.start, cue.end).trim();
    final current = i == widget.current;
    final role = cue.line == null ? null : widget.tts.roles?.speaker(cue.line!);
    void jump() {
      _follow();
      widget.onSeek(i);
    }

    void correct() =>
        showTtsRolesSheet(context, widget.tts, correctLine: cue.line);
    return Semantics(
      key: ValueKey('tts-cue-$i'),
      selected: current,
      button: true,
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: widget.compact
              ? 5
              : widget.fullscreen || !widget.scene
              ? 7
              : 6,
        ),
        child: widget.scene && role != null && role != NarrationRoles.narrator
            ? _bubble(role, text, current, p, jump, correct)
            : InkWell(
                onTap: jump,
                onLongPress: widget.scene && cue.line != null ? correct : null,
                borderRadius: BorderRadius.circular(14),
                child: Padding(
                  padding: widget.scene
                      ? const EdgeInsets.symmetric(vertical: 6, horizontal: 14)
                      : EdgeInsets.zero,
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      height: widget.scene ? 1.55 : 1.4,
                      fontSize: widget.scene
                          ? widget.fullscreen
                                ? 14
                                : widget.compact
                                ? 12
                                : 13
                          : widget.compact
                          ? 20
                          : 23,
                      fontWeight: current ? FontWeight.w600 : FontWeight.w400,
                      color: p.eink
                          ? p.ink
                          : p.ink.withValues(
                              alpha: widget.scene
                                  ? current
                                        ? .9
                                        : .63
                                  : current
                                  ? .96
                                  : .4,
                            ),
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}
