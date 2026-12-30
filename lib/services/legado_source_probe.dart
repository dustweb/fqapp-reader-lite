import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/legado_book_source.dart';
import 'legado_book_service.dart';
import 'legado_check_error.dart';
import 'legado_http_client.dart';
import 'legado_webview_client.dart';

enum LegadoCheckStep {
  domain('域名'),
  search('搜索'),
  explore('发现'),
  info('详情'),
  toc('目录'),
  content('正文');

  const LegadoCheckStep(this.label);
  final String label;
}

class LegadoCheckOptions {
  const LegadoCheckOptions({
    this.steps = const {
      LegadoCheckStep.search,
      LegadoCheckStep.explore,
      LegadoCheckStep.info,
      LegadoCheckStep.toc,
      LegadoCheckStep.content,
    },
    this.concurrency = 4,
    this.timeout = const Duration(seconds: 180),
    this.keyword = '',
    this.markGroups = true,
  });

  static const quick = LegadoCheckOptions(
    steps: {LegadoCheckStep.search},
    timeout: Duration(seconds: 15),
    markGroups: false,
  );

  final Set<LegadoCheckStep> steps;
  final int concurrency;
  final Duration timeout;
  final String keyword;
  final bool markGroups;
  static const _key = 'fq_legado_check_options_v1';

  static Future<LegadoCheckOptions> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return const LegadoCheckOptions();
    try {
      final data = jsonDecode(raw);
      if (data is Map &&
          data['steps'] is List &&
          data['timeout'] is int &&
          data['concurrency'] is int &&
          data['keyword'] is String &&
          data['markGroups'] is bool) {
        final steps = LegadoCheckStep.values
            .where((s) => data['steps'].contains(s.name))
            .toSet();
        if (steps.isNotEmpty) {
          return LegadoCheckOptions(
            steps: steps,
            timeout: Duration(seconds: (data['timeout'] as int).clamp(1, 600)),
            concurrency: (data['concurrency'] as int).clamp(1, 64),
            keyword: data['keyword'],
            markGroups: data['markGroups'],
          );
        }
      }
    } on FormatException {
      // Invalid preferences do not prevent managing the installed sources.
    }
    return const LegadoCheckOptions();
  }

  Future<void> save() async {
    if (steps.isEmpty ||
        concurrency < 1 ||
        concurrency > 64 ||
        timeout.inSeconds < 1 ||
        timeout.inSeconds > 600) {
      throw const FormatException('请至少选择一项，设置 1–64 并发和 1–600 秒超时');
    }
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(
      _key,
      jsonEncode({
        'steps': [for (final step in steps) step.name],
        'timeout': timeout.inSeconds,
        'concurrency': concurrency,
        'keyword': keyword.trim(),
        'markGroups': markGroups,
      }),
    )) {
      throw StateError('无法保存校验设置');
    }
  }
}

typedef LegadoProbeLog = void Function(String step, String message, bool ok);

/// One isolated client per source. All stages share the same script context
/// for the run, and a timed-out client cannot be reused for another source.
class LegadoSourceProbe {
  LegadoSourceProbe({LegadoBookService? service, LegadoHttpClient? transport})
    : _service = service ?? LegadoBookService(),
      _transport = transport ?? LegadoHttpClient();

  final LegadoBookService _service;
  final LegadoHttpClient _transport;
  final _cancellation = LegadoHttpCancellation();
  bool get _closed => _cancellation.isCancelled;

  void close() {
    if (_closed) return;
    _cancellation.cancel();
    _service.close();
    _transport.close();
  }

  Future<LegadoSourceCheckResult> run(
    LegadoBookSource source,
    LegadoCheckOptions options, {
    void Function(String stage)? onStage,
    LegadoProbeLog? onLog,
    String bookUrl = '',
    String chapterUrl = '',
    bool interactive = false,
  }) async {
    final timer = Stopwatch()..start();
    final steps = options.steps;
    final checked = <String>{};
    final failures = <String, ({LegadoCheckIssue issue, String message})>{};
    var stage = '规则';
    var summary = '';
    var stopMessage = '已停止校验';
    var passed = 0;
    int? searchHitCount;
    final keyword = interactive
        ? options.keyword.trim()
        : source.checkKeyword(options.keyword);
    void begin(String label) {
      if (_closed) throw StateError('已停止');
      stage = label;
      checked.add('$stage失效');
      onStage?.call(stage);
    }

    void success(String message) {
      if (_closed) throw StateError('已停止');
      LegadoBackgroundProbe.current?.check();
      passed++;
      summary = message;
      onLog?.call(stage, message, true);
    }

    void fail(Object error, {String? reason}) {
      if (_closed) return;
      final issue = classifyLegadoCheckError(error);
      final message = reason ?? legadoCheckErrorMessage(error);
      if (issue == LegadoCheckIssue.cancelled) {
        if (error is LegadoWebViewUnavailableException ||
            message.contains('用户取消了 WebView')) {
          stopMessage = '已取消验证';
        }
        close();
        return;
      }
      failures[stage] = (issue: issue, message: message);
      onLog?.call(stage, message, false);
    }

    Future<void> follow(LegadoBookItem book, String branch) async {
      if (steps.contains(LegadoCheckStep.info)) {
        begin('$branch详情');
        book = await _service.bookInfo(source, book);
        success(
          '${book.name} · ${book.author}\n${book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl}',
        );
      }
      LegadoChapterItem? first;
      if (chapterUrl.isNotEmpty) {
        first = LegadoChapterItem(index: 0, title: '调试', url: chapterUrl);
      } else if (steps.contains(LegadoCheckStep.toc) ||
          steps.contains(LegadoCheckStep.content)) {
        begin('$branch目录');
        final chapters = await _service.probeToc(source, book);
        first = chapters.where((c) => !c.isVolume).firstOrNull;
        if (first == null) throw StateError('没有可读章节');
        final count = chapters.where((c) => !c.isVolume).length;
        success('共 $count 章 · ${first.title}\n${first.url}');
      }
      if (steps.contains(LegadoCheckStep.content) && first != null) {
        begin('$branch正文');
        final result = await _service.content(source, book, first);
        if (result.paragraphs.isEmpty) throw StateError('首章正文为空');
        final excerpt = onLog == null
            ? ''
            : String.fromCharCodes(result.rawText.runes.take(400));
        success(
          '${result.title} · ${result.paragraphs.length} 段${excerpt.isEmpty ? '' : '\n$excerpt'}',
        );
      }
    }

    Future<void> branch(bool explore) async {
      final label = explore ? '发现' : '搜索';
      begin(label);
      try {
        List<LegadoBookItem> books;
        if (explore) {
          final channels = await _service.parseExploreChannels(source);
          if (channels.isEmpty) throw StateError('未解析到发现频道');
          if (_closed) return;
          books = await _service.explore(source, channels.first.url);
        } else {
          books = await _service.search(
            source,
            keyword.isEmpty ? '我的' : keyword,
          );
          LegadoBackgroundProbe.current?.check();
          if (books.isEmpty) {
            // No book to follow. Preserve previous labels for this branch,
            // but still run and record any independent checks.
            searchHitCount = 0;
            checked.removeAll(const {'搜索失效', '规则失效'});
            onLog?.call(stage, '未搜到结果', true);
            return;
          }
          if (steps.length == 1 && steps.contains(LegadoCheckStep.search)) {
            searchHitCount = books.length;
          }
        }
        if (books.isEmpty) throw StateError('未搜到结果');
        final sample = books.first;
        success(
          onLog == null
              ? '找到 ${books.length} 本'
              : '找到 ${books.length} 本 · ${sample.name}\n${sample.bookUrl}',
        );
        await follow(sample, label);
      } catch (error) {
        // The JS engine may have caught or wrapped a request to open a
        // browser. A blocked interaction cannot validate any later stage.
        LegadoBackgroundProbe.current?.check();
        fail(error);
      }
    }

    Future<void> execute() async {
      if (steps.contains(LegadoCheckStep.domain)) {
        begin('域名');
        try {
          final uri = Uri.tryParse(source.bookSourceUrl);
          if (uri == null ||
              !{'http', 'https'}.contains(uri.scheme) ||
              uri.host.isEmpty) {
            throw StateError('书源地址不是 HTTP 域名');
          }
          // Any HTTP reply establishes reachability, including sites with a
          // restricted homepage or no HEAD handler.
          final response = await _transport.send(
            LegadoRequestSpec(url: uri.origin, method: 'HEAD'),
            source: source,
            bookStage: '域名',
            deferStatusCheck: true,
            followRedirects: false,
          );
          if (response.statusCode < 100 || response.statusCode >= 600) {
            throw LegadoHttpStatusError(response.statusCode, '未取得有效响应');
          }
          success('${uri.origin} · HTTP ${response.statusCode}');
        } catch (error) {
          fail(error);
        }
      }
      if (_closed) return;
      if (bookUrl.isNotEmpty || chapterUrl.isNotEmpty) {
        await follow(
          LegadoBookItem(
            sourceUrl: source.sourceId,
            sourceName: source.bookSourceName,
            bookUrl: bookUrl.isEmpty ? source.bookSourceUrl : bookUrl,
            name: '调试',
          ),
          '',
        );
        return;
      }

      final search = steps.contains(LegadoCheckStep.search);
      final explore = steps.contains(LegadoCheckStep.explore);
      final downstream = steps.any(
        (s) => s.index >= LegadoCheckStep.info.index,
      );
      if (!search && !explore && !downstream) return;
      checked.add('规则失效');
      // Auto-select an entry if the user only selected downstream stages.
      // Missing optional branches should not fail a search-only source.
      final useSearch = search
          ? !explore || source.supportsSearch
          : !explore && source.supportsSearch;
      final useExplore = explore
          ? !search || source.supportsExplore
          : !search && !useSearch && source.supportsExplore;
      if (!useSearch && !useExplore) {
        begin('规则');
        throw StateError('未配置搜索或发现规则');
      }
      if (useSearch) await branch(false);
      if (useExplore && !_closed) await branch(true);
    }

    Future<void> check() =>
        Future.any([_cancellation.run(execute), _cancellation.whenCancelled]);
    final bool cancelled;
    try {
      if (interactive) {
        await check().timeout(options.timeout);
      } else {
        await LegadoBackgroundProbe(() => !_closed).run(options.timeout, check);
      }
    } on TimeoutException catch (error) {
      fail(error, reason: '校验超时（${options.timeout.inSeconds} 秒）');
    } on LegadoWebViewUnavailableException catch (error) {
      fail(error, reason: interactive ? null : '请在调试页打开网页并完成验证');
    } catch (error) {
      fail(error);
    } finally {
      cancelled = _closed;
      close();
    }
    if (cancelled) {
      return LegadoSourceCheckResult(
        sourceUrl: source.sourceId,
        ok: false,
        elapsedMs: timer.elapsedMilliseconds,
        stage: stage,
        issue: LegadoCheckIssue.cancelled,
        message: stopMessage,
      );
    }
    // A domain or discovery failure takes precedence over an empty search.
    final missed = failures.isEmpty && searchHitCount == 0;
    final ok = failures.isEmpty && !missed && passed > 0;
    // When branches disagree, keep an inconclusive source enabled for a
    // retry. Do not add or clear failure labels on partial evidence.
    final issues = failures.values.map((failure) => failure.issue).toSet();
    final issue = issues.contains(LegadoCheckIssue.verification)
        ? LegadoCheckIssue.verification
        : issues.contains(LegadoCheckIssue.network)
        ? LegadoCheckIssue.network
        : issues.firstOrNull;
    final mark =
        options.markGroups && (issue == null || issue == LegadoCheckIssue.rule);
    return LegadoSourceCheckResult(
      sourceUrl: source.sourceId,
      ok: ok,
      issue: issue,
      elapsedMs: timer.elapsedMilliseconds,
      searchHitCount: failures.isEmpty ? searchHitCount : null,
      checkedAtMs: DateTime.now().millisecondsSinceEpoch,
      stage: missed
          ? '搜索'
          : ok
          ? (steps.length == 1 ? '$stage校验' : '校验通过')
          : failures.isEmpty
          ? '已停止'
          : failures.keys.join('、'),
      message: missed
          ? '未搜到结果'
          : ok
          ? summary
          : failures.values.map((failure) => failure.message).join('；'),
      checkedGroups: mark ? checked : const {},
      failedGroups: mark
          ? {for (final key in failures.keys) '$key失效'}
          : const {},
    );
  }
}

/// Distribute the next unclaimed source to each free worker. Stopping closes
/// all clients and discards any responses that arrive after cancellation.
class LegadoCheckBatch {
  final _active = <LegadoSourceProbe>{};
  bool _closed = false;

  void close() {
    _closed = true;
    for (final probe in _active) {
      probe.close();
    }
  }

  Future<void> run(
    List<LegadoBookSource> targets,
    LegadoCheckOptions options, {
    void Function(LegadoBookSource)? onStart,
    required void Function(LegadoBookSource, LegadoSourceCheckResult) onResult,
    Future<LegadoSourceCheckResult> Function(LegadoBookSource)? validator,
  }) async {
    var index = 0;
    Future<void> worker() async {
      while (!_closed && index < targets.length) {
        final source = targets[index++];
        onStart?.call(source);
        final timer = Stopwatch()..start();
        LegadoSourceCheckResult result;
        LegadoSourceProbe? probe;
        try {
          if (validator != null) {
            result = await validator(source).timeout(options.timeout);
          } else {
            probe = LegadoSourceProbe();
            _active.add(probe);
            result = await probe.run(source, options);
          }
        } catch (error) {
          result = LegadoSourceCheckResult(
            sourceUrl: source.sourceId,
            ok: false,
            issue: classifyLegadoCheckError(error),
            checkedAtMs: DateTime.now().millisecondsSinceEpoch,
            elapsedMs: timer.elapsedMilliseconds,
            stage: '校验',
            message: legadoCheckErrorMessage(error),
          );
        } finally {
          if (probe != null) {
            probe.close();
            _active.remove(probe);
          }
        }
        if (!_closed) onResult(source, result);
      }
    }

    await Future.wait([
      for (
        var i = 0;
        i < options.concurrency.clamp(1, 64) && i < targets.length;
        i++
      )
        worker(),
    ]);
  }
}
