import 'log_models.dart';

/// Shared text contract for capture, restored history, Rust polling and export.
class LogCodec {
  LogCodec._();

  // mpv and the desktop player can echo entire stream addresses in errors.
  // Even the path may be a signed credential. Keep status/decoder text but
  // never try to enumerate every CDN's query keys for these messages.
  static const playbackTags = {
    'mpv',
    'desktop-player',
    'player-native',
    'player-decoder',
    'player-load',
    'player-awake',
    'desktop-autoplay',
    'player-quality',
    'windows-audio',
    'drama',
    'drama-inline',
  };
  // Files can contain spaces. Stop at the closing quote or end of line.
  static final _mediaLocation = RegExp(
    r'''(?:https?|rtsp|rtmps?):(?:\\?/){2}[^\s"']+|'''
    r'''(?:file:(?:\\?/){2}|\b[a-z]:[\\/]|\\\\[^\s\\/]+[\\/])[^\r\n"|]*''',
    caseSensitive: false,
  );

  static String sanitizeMessage(String tag, String message) => sanitizeText(
    playbackTags.contains(tag.toLowerCase())
        ? message.replaceAll(_mediaLocation, '<redacted>')
        : message,
  );

  /// Capture, history and export use the same rules. Keep diagnostic fields
  /// such as episode IDs and timings, including long standalone hex IDs.
  static String sanitizeText(String input) {
    var out = input.replaceAllMapped(
      _sessionPathPattern,
      (_) => '/_session/<redacted>',
    );
    for (final pattern in _redactions) {
      out = out.replaceAllMapped(pattern, (match) {
        final prefix = match.group(1);
        final quote = match.groupCount > 1 ? match.group(2) : null;
        return quote == null
            ? '$prefix<redacted>'
            : '$prefix$quote<redacted>$quote';
      });
    }
    return out;
  }

  static final _redactions = [
    _windowsUser,
    _urlUserInfo,
    _header,
    _bareBearer,
    _sensitiveQueryPattern,
    _sensitiveAssignmentPattern,
  ];

  static final _sessionPathPattern = RegExp(r'''/_session/[^/\s?#'"<>]+''');
  static final _windowsUser = RegExp(
    r'''([a-z]:[\\/]{1,2}(?:Users|Documents and Settings)[\\/]{1,2})[^\\/:\r\n"<>|?*]+''',
    caseSensitive: false,
  );
  static final _urlUserInfo = RegExp(
    r'''(\b[a-z][a-z0-9+.-]{0,15}://)[^/\s@?#"']+(?=@)''',
    caseSensitive: false,
  );

  // Cookie and Digest credentials can contain spaces, commas or semicolons.
  // Remove whole headers through the end of the line. Quoted map keys
  // are handled with other assignments so the next JSON field survives.
  static final _header = RegExp(
    r'''((?:^|[\s{(,;|<:\[\]])(?:(?:proxy-)?authorization|(?:set-)?cookie)[ \t]*[:=][ \t]*(?:Bearer[ \t]+)?)\S[^\r\n]*''',
    caseSensitive: false,
  );

  // A quoted value can contain whitespace and escaped quotes. An incomplete
  // final line after an interrupted write must not expose the partial value.
  // Group 1 is always the prefix; group 2, if present, is the delimiter.
  static const _quoted = r'''(["'])(?:\\[^\r\n]|(?!\2)[^\\\r\n])*\2?''';

  static const _value =
      '(?:$_quoted|'
      r'''[^"'\s,}\]]+)''';

  static final _bareBearer = RegExp(
    r'(\bBearer[ \t]+)' + _value,
    caseSensitive: false,
  );

  static const _sensitiveKeys =
      'token|access[_-]?token|refresh[_-]?token|id[_-]?token|auth|authorization|'
      'password|passwd|pwd|secret|client[_-]?secret|api[_-]?key|key|'
      'key[_-]?hex|secret[_-]?key|access[_-]?key|capability|session|session[_-]?id|'
      'cookie|sign|signature|credential|credentials|private[_-]?key|spade_a|'
      'device[_-]?token|cdn[_-]?url|decryption[_-]?key|x-api-key|'
      'proxy-authorization|set-cookie';

  static final _sensitiveQueryPattern = RegExp(
    '([?&](?:$_sensitiveKeys)=)(?:$_quoted|[^&\\s"\'#]*)',
    caseSensitive: false,
  );

  static final _sensitiveAssignmentPattern = RegExp(
    r'''((?:^|[\s{"'(,\[])'''
    '(?:$_sensitiveKeys)'
    r'''["']?[ \t]*[:=][ \t]*)(?!Bearer[ \t])'''
    '$_value',
    caseSensitive: false,
  );

  /// 解析落盘行：形态是 `[级别] ISO 标签: 消息`。消息可以多行，匹配不上的行
  /// 按「上一条的续行」处理，多行异常栈回读后仍是同一条。
  static List<LogEntry> parseLines(
    List<String> lines, {
    bool unzonedTimestampsAreUtc = false,
  }) {
    final result = <LogEntry>[];
    LogLevel? level;
    DateTime? time;
    String? tag;
    final message = StringBuffer();

    void flushEntry() {
      final l = level;
      final t = time;
      final g = tag;
      if (l == null || t == null || g == null) return;
      result.add(
        LogEntry(
          time: t,
          level: l,
          tag: sanitizeText(g),
          message: sanitizeMessage(g, message.toString()),
        ),
      );
    }

    for (final line in lines) {
      final match = _entryPattern.firstMatch(line);
      if (match == null) {
        // 续行接到上一条；文件开头的无主续行直接忽略。
        if (level != null) {
          if (message.isNotEmpty) message.write('\n');
          message.write(line);
        }
        continue;
      }
      flushEntry();
      level = _levelFromToken(match.group(1)!);
      time = _parseTimestamp(
        match.group(2)!,
        unzonedTimestampsAreUtc: unzonedTimestampsAreUtc,
      );
      tag = match.group(3)!;
      message
        ..clear()
        ..write(match.group(4)!);
    }
    flushEntry();
    return result;
  }

  static final RegExp _entryPattern = RegExp(
    r'^\[([DIWE])\] (\S+) ([^:]*): (.*)$',
  );

  static DateTime _parseTimestamp(
    String stamp, {
    required bool unzonedTimestampsAreUtc,
  }) {
    final parsed = DateTime.tryParse(stamp);
    if (parsed == null) return DateTime.now();
    if (!unzonedTimestampsAreUtc || parsed.isUtc) return parsed;
    // Preserve wall-clock components, not the host's interpretation of them.
    // Legacy Rust core_log writes UTC without Z; application logs stay local.
    return DateTime.utc(
      parsed.year,
      parsed.month,
      parsed.day,
      parsed.hour,
      parsed.minute,
      parsed.second,
      parsed.millisecond,
      parsed.microsecond,
    );
  }

  static LogLevel _levelFromToken(String token) => switch (token) {
    'E' => LogLevel.error,
    'W' => LogLevel.warn,
    'I' => LogLevel.info,
    _ => LogLevel.debug,
  };

  /// A file's final newline is not a continuation of its last entry.
  static List<LogEntry> parseText(
    String text, {
    bool unzonedTimestampsAreUtc = false,
  }) {
    final lines = text.split(RegExp(r'\r\n|\n|\r'));
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    return parseLines(lines, unzonedTimestampsAreUtc: unzonedTimestampsAreUtc);
  }
}

/// Formats the complete snapshot, or its latest [maxLines] entries.
/// Redaction is repeated at this output boundary for caller-created entries.
String formatLogLines(List<LogEntry> entries, {int? maxLines}) {
  if (maxLines != null && maxLines < 0) {
    throw ArgumentError.value(maxLines, 'maxLines', 'must not be negative');
  }
  final omitted = maxLines != null && entries.length > maxLines
      ? entries.length - maxLines
      : 0;
  final lines = entries
      .skip(omitted)
      .map((entry) => LogCodec.sanitizeMessage(entry.tag, entry.format()));
  final text = lines.join('\n');
  return omitted == 0 ? text : '... 省略 $omitted 条 ...\n$text';
}
