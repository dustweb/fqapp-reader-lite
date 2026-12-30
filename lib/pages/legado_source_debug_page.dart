import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';
import '../services/legado_source_probe.dart';

enum _Entry {
  search('搜索', LegadoCheckStep.search),
  explore('发现', LegadoCheckStep.explore),
  info('详情地址', LegadoCheckStep.info),
  toc('目录地址', LegadoCheckStep.toc),
  content('正文地址', LegadoCheckStep.content);

  const _Entry(this.label, this.step);
  final String label;
  final LegadoCheckStep step;
}

class LegadoSourceDebugPage extends StatefulWidget {
  const LegadoSourceDebugPage({super.key, required this.source});
  final LegadoBookSource source;

  @override
  State<LegadoSourceDebugPage> createState() => _LegadoSourceDebugPageState();
}

class _LegadoSourceDebugPageState extends State<LegadoSourceDebugPage> {
  late _Entry _entry;
  final _input = TextEditingController();
  final _log = <({String stage, String message, bool ok})>[];
  LegadoSourceProbe? _running;
  LegadoSourceCheckResult? _result;
  String _stage = '';
  bool _follow = true;
  bool _failuresOnly = false;

  @override
  void initState() {
    super.initState();
    _select(
      !widget.source.supportsSearch && widget.source.supportsExplore
          ? _Entry.explore
          : _Entry.search,
    );
  }

  void _select(_Entry entry) {
    _entry = entry;
    _input.text = entry == _Entry.search ? widget.source.checkKeyword() : '';
    _clearResult();
  }

  void _clearResult() {
    _stage = '';
    _result = null;
    _failuresOnly = false;
    _log.clear();
  }

  @override
  void dispose() {
    _running?.close();
    _input.dispose();
    super.dispose();
  }

  void _cancel() {
    _running?.close();
  }

  Future<void> _run() async {
    if (_running != null) return;
    final value = _input.text.trim();
    final direct = _entry.index >= _Entry.info.index;
    if (direct && value.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('请输入${_entry.label}')));
      return;
    }
    FocusScope.of(context).unfocus();
    final probe = LegadoSourceProbe();
    final watch = Stopwatch()..start();
    final step = _entry.step;
    final steps = {
      step,
      if (_follow)
        for (final s in LegadoCheckStep.values)
          if (s.index > step.index && s.index >= LegadoCheckStep.info.index) s,
    };
    setState(() {
      _running = probe;
      _clearResult();
    });
    final result = await probe.run(
      widget.source,
      LegadoCheckOptions(
        steps: steps,
        keyword: direct ? '' : value,
        markGroups: false,
      ),
      interactive: true,
      bookUrl: direct && _entry != _Entry.content ? value : '',
      chapterUrl: _entry == _Entry.content ? value : '',
      onStage: (stage) {
        if (!mounted || _running != probe) return;
        setState(() => _stage = stage);
      },
      onLog: (stage, message, ok) {
        if (!mounted || _running != probe) return;
        setState(
          () => _log.add((
            stage: '$stage · ${watch.elapsedMilliseconds} ms',
            message: message,
            ok: ok,
          )),
        );
      },
    );
    if (!mounted || _running != probe) return;
    setState(() {
      _running = null;
      _result = result;
      if (_log.isEmpty && result.issue != LegadoCheckIssue.cancelled) {
        _log.add((stage: result.stage, message: result.message, ok: result.ok));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final running = _running != null;
    final result = _result;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('调试书源'),
        actions: [
          if (result != null)
            IconButton(
              tooltip: '清空调试结果',
              icon: const Icon(Icons.clear_all),
              onPressed: () => setState(_clearResult),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
          children: [
            Text(
              widget.source.bookSourceName,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            const Text('使用当前规则发起真实请求。可从指定步骤开始，沿首本书与首个可读章节检查后续结果。'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final entry in _Entry.values)
                  ChoiceChip(
                    label: Text(entry.label),
                    selected: _entry == entry,
                    onSelected: running
                        ? null
                        : (_) => setState(() => _select(entry)),
                  ),
              ],
            ),
            if (_entry != _Entry.explore)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: TextField(
                  controller: _input,
                  enabled: !running,
                  onChanged: (_) {
                    if (_result != null) setState(_clearResult);
                  },
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    labelText: _entry == _Entry.search
                        ? '关键词（默认“我的”）'
                        : _entry.label,
                  ),
                  onSubmitted: (_) => _run(),
                ),
              ),
            if (_entry != _Entry.content)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('继续调试到正文'),
                value: _follow,
                onChanged: running
                    ? null
                    : (v) => setState(() {
                        _follow = v;
                        _clearResult();
                      }),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(
              icon: Icon(running ? Icons.stop : Icons.play_arrow),
              label: Text(
                running
                    ? '停止'
                    : result?.canRetry == true
                    ? '重新调试'
                    : '开始调试',
              ),
              onPressed: running ? _cancel : _run,
            ),
            if (running) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(semanticsLabel: '正在调试$_stage'),
              const SizedBox(height: 6),
              Text('正在调试 · $_stage'),
            ],
            if (result != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        result.searchMissed
                            ? '搜索未命中 · ${result.elapsedMs} ms'
                            : result.ok
                            ? '通过 ${_log.length} 步 · ${result.elapsedMs} ms'
                            : result.failed
                            ? '${result.stage}失败 · ${result.elapsedMs} ms'
                            : '${result.stage} · ${result.issue!.label} · ${result.elapsedMs} ms',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: !result.ok && !result.failed
                              ? theme.colorScheme.onSurfaceVariant
                              : result.ok
                              ? theme.colorScheme.primary
                              : theme.colorScheme.error,
                        ),
                      ),
                    ),
                    if (result.canRetry && _log.any((item) => item.ok))
                      FilterChip(
                        label: const Text('只看失败'),
                        selected: _failuresOnly,
                        onSelected: (value) =>
                            setState(() => _failuresOnly = value),
                      ),
                  ],
                ),
              ),
            if (result?.issue == LegadoCheckIssue.cancelled)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('${result!.message}。'),
              ),
            if (result?.searchMissed == true)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('请换个关键词重试。'),
              )
            else
              for (final item in _log.where(
                (item) => !_failuresOnly || !item.ok,
              ))
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${item.ok ? '通过' : '失败'} · ${item.stage}',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: item.ok
                              ? theme.colorScheme.primary
                              : theme.colorScheme.error,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SelectableText(item.message),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
