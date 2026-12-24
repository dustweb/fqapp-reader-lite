part of '../../pages/audio_page.dart';

extension _AudioReview on _AudioPageState {
  Future<void> _showReview() async {
    final session = c;
    if (session._closed || session._chapters.isEmpty || session._index < 0) {
      return;
    }
    await showHomeSheet<void>(
      context: context,
      title: 'AI 听书回顾',
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
      children: [_ReviewPanel(session)],
    );
  }
}

class _ReviewPanel extends StatefulWidget {
  const _ReviewPanel(this.session);
  final _AudioPlaybackController session;
  @override
  State<_ReviewPanel> createState() => _ReviewPanelState();
}

class _ReviewPanelState extends State<_ReviewPanel> {
  final names = TextEditingController();
  ReaderAiRequestCancellation? request;
  String? message;
  @override
  void dispose() {
    request?.cancel();
    names.dispose();
    super.dispose();
  }

  Future<void> _run(ReviewKind kind) async {
    final c = widget.session;
    final book = c._bookId;
    final order = c._chapters.map((ch) => ch.itemId).toList();
    final index = c._index;
    if (request != null || c._closed || index < 0 || index >= order.length) {
      return;
    }
    final position = c._position.value;
    final generation = c._generation;
    final seek = c._seekGeneration;
    bool stillCurrent() =>
        mounted &&
        !c._closed &&
        c._generation == generation &&
        c._seekGeneration == seek &&
        c._bookId == book &&
        c._index == index &&
        index < c._chapters.length &&
        c._chapters[index].itemId == order[index] &&
        c._position.value >= position;
    final lines = c._review.excerpt(book, order, index, position, kind);
    final people = names.text.trim();
    if (kind == ReviewKind.people && people.isEmpty) {
      setState(() => message = '请先填写要查询的人物。');
      return;
    }
    if (lines.isEmpty) {
      setState(() => message = '还没有完整听过的同步字幕。请连续听几句后再试，估算字幕不会发送。');
      return;
    }
    final ok = await confirmArchiveAction(
      context,
      title: '生成${kind.label}？',
      message:
          '将本次收听的 ${lines.length} 句字幕${kind == ReviewKind.people ? '和输入的人名' : ''}发送到“人物卡提取”配置的服务商，可能产生费用。不会发送音频。',
      destructive: false,
      confirmLabel: '发送并生成',
    );
    if (!mounted || !ok) return;
    if (!stillCurrent()) {
      setState(() => message = '播放位置已变化，未发送字幕，请重新生成。');
      return;
    }
    final token = ReaderAiRequestCancellation();
    setState(() {
      request = token;
      message = null;
    });
    try {
      final result = await ReaderAiFeaturesStore.instance.reviewListening(
        bookId: book,
        chapterId: order[index],
        kind: kind,
        lines: lines,
        people: people,
        canSend: stillCurrent,
        cancellation: token,
      );
      if (!mounted || token.isCancelled) return;
      message = !stillCurrent()
          ? '播放位置已变化，请重新生成。'
          : '${kind.label} · 截至 ${formatAudioTime(position)}\n\n$result';
    } on AiNetworkException catch (e) {
      if (!token.isCancelled) message = e.message;
    } catch (_) {
      if (!token.isCancelled) message = '生成失败，请检查人物卡提取的服务商和模型设置。';
    } finally {
      if (mounted && request == token) setState(() => request = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget action(ReviewKind kind, String note) => SettingsRow(
      icon: LucideIcons.sparkles,
      title: kind.label,
      subtitle: note,
      onTap: request == null ? () => unawaited(_run(kind)) : null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Text('只使用本次播放中完整听过的同步字幕，最多 4000 字。AI 的判断可能有误，请对照引用的原句。'),
        ),
        AudioSettingsCard(
          child: Column(
            children: [
              action(ReviewKind.recap, '最近听过的情节，可跨章'),
              action(ReviewKind.chapter, '仅本章已听部分'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: names,
                  maxLength: 48,
                  decoration: const InputDecoration(labelText: '人物姓名，用空格分隔'),
                ),
              ),
              action(ReviewKind.people, '根据已听情节查找人物之间的联系'),
            ],
          ),
        ),
        if (request != null)
          TextButton(
            onPressed: () {
              request?.cancel();
              setState(() => request = null);
            },
            child: const Text('停止生成'),
          ),
        if (message != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(message!),
          ),
      ],
    );
  }
}
