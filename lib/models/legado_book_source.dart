import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Standard Legado 3.0 JSON book source model, implemented strictly from the
/// public Legado JSON format specification.
///
/// Unknown extra top-level JSON fields are preserved in [extraFields] so
/// community book sources round-trip without losing author metadata.
class LegadoBookSource {
  const LegadoBookSource({
    required this.bookSourceUrl,
    required this.bookSourceName,
    this.variantName,
    this.importedName,
    this.bookSourceGroup = '',
    this.bookSourceType = 0,
    this.bookSourceComment = '',
    this.bookUrlPattern = '',
    this.customOrder = 0,
    this.enabled = true,
    this.enabledExplore = true,
    this.enabledCookieJar = true,
    this.header = '',
    this.loginUrl = '',
    this.loginUi = '',
    this.loginCheckJs = '',
    this.concurrentRate = '',
    this.jsLib = '',
    this.variableComment = '',
    this.exploreUrl = '',
    this.searchUrl = '',
    this.lastUpdateTime = 0,
    this.respondTime = 180000,
    this.weight = 0,
    this.ruleExplore,
    this.ruleSearch,
    this.ruleBookInfo,
    this.ruleToc,
    this.ruleContent,
    this.ruleComment,
    this.extraFields = const {},
  });

  final String bookSourceUrl;
  final String bookSourceName;

  /// Local identity metadata. Neither value is part of exported Legado JSON.
  /// Existing sources retain their URL as the identity for shelf and cache IDs.
  /// A sibling keeps its original discriminator even after a local rename.
  final String? variantName;
  final String? importedName;
  String get sourceId => variantName == null
      ? bookSourceUrl
      : jsonEncode([bookSourceUrl, variantName]);

  /// Persisted login and cookie state belongs to a single web origin.
  bool sharesOrigin(Uri? target) {
    final source = Uri.tryParse(bookSourceUrl);
    return source != null &&
        target != null &&
        target.host.isNotEmpty &&
        source.scheme == target.scheme &&
        source.host == target.host &&
        source.port == target.port;
  }

  final String bookSourceGroup;

  /// `0` = text novel, `1` = audio, `2` = image/comic, `3` = file.
  final int bookSourceType;
  final String bookSourceComment;
  final String bookUrlPattern;
  final int customOrder;
  final bool enabled;
  final bool enabledExplore;
  final bool enabledCookieJar;
  final String header;
  final String loginUrl;
  final String loginUi;
  final String loginCheckJs;
  final String concurrentRate;
  final String jsLib;
  final String variableComment;
  final String exploreUrl;
  final String searchUrl;
  final int lastUpdateTime;
  final int respondTime;
  final int weight;

  final LegadoExploreRule? ruleExplore;
  final LegadoSearchRule? ruleSearch;
  final LegadoBookInfoRule? ruleBookInfo;
  final LegadoTocRule? ruleToc;
  final LegadoContentRule? ruleContent;

  /// Optional paragraph/chapter comments and book reviews.
  ///
  /// Not part of the public Legado JSON spec: this is an additive extension
  /// used by the built-in reader to render in-text paragraph bubbles and the
  /// comments sheet for sources that expose a comment protocol.
  final LegadoCommentRule? ruleComment;

  /// Preserves any non-standard fields present in imported community JSON.
  final Map<String, dynamic> extraFields;

  /// Stable collision-resistant ID derived from [sourceId] for isolated
  /// cookie/session/variable storage and scoped book/shelf IDs.
  String get sourceKey {
    final digest = sha256.convert(utf8.encode(sourceId.trim())).toString();
    return 'legado_${digest.substring(0, 16)}';
  }

  /// Parsed group tags split by `,` / `，` / `;` / `；`.
  List<String> get groups => splitGroups(bookSourceGroup);

  static List<String> splitGroups(String raw) {
    if (raw.isEmpty) return const [];
    return raw
        .split(RegExp(r'[,，;；]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  // Detail scripts can populate per-source state used by the chapter loader.
  // Replay them even if the directory itself is already available.
  bool get needsBookInitialization {
    final rule = ruleBookInfo;
    if (rule == null) return false;
    return rule.init.trim().isNotEmpty ||
        rule.toJson().values.whereType<String>().any(
          (value) =>
              value.toLowerCase().contains('@put:') ||
              value.contains('@js:') ||
              value.toLowerCase().contains('<js>') ||
              value.contains('{{'),
        );
  }

  bool get supportsSearch =>
      searchUrl.trim().isNotEmpty &&
      ((ruleSearch?.bookList.trim().isNotEmpty ?? false) ||
          // Some sources redirect an exact title straight to its detail page.
          (ruleBookInfo?.name.trim().isNotEmpty ?? false));

  /// Legado also accepts debugger commands in checkKeyWord. Only ordinary
  /// keywords are suitable for a batch search.
  String checkKeyword([String fallback = '我的']) {
    final value = ruleSearch?.checkKeyWord.trim() ?? '';
    if (value.isNotEmpty &&
        !value.toLowerCase().contains('http') &&
        !value.contains('::') &&
        !value.contains('++') &&
        !value.contains('--')) {
      return value;
    }
    return fallback.trim().isEmpty ? '我的' : fallback.trim();
  }

  bool get supportsExplore =>
      enabledExplore &&
      exploreUrl.trim().isNotEmpty &&
      ((ruleExplore?.bookList.trim().isNotEmpty ?? false) ||
          (ruleSearch?.bookList.trim().isNotEmpty ?? false));

  String get typeLabel => switch (bookSourceType) {
    1 => '音频',
    2 => '漫画',
    3 => '文件',
    4 => '视频',
    _ => '文本',
  };

  LegadoBookSource copyWith({
    String? variantName,
    String? importedName,
    String? bookSourceUrl,
    String? bookSourceName,
    String? bookSourceGroup,
    int? bookSourceType,
    String? bookSourceComment,
    String? bookUrlPattern,
    int? customOrder,
    bool? enabled,
    bool? enabledExplore,
    bool? enabledCookieJar,
    String? header,
    String? loginUrl,
    String? loginUi,
    String? loginCheckJs,
    String? concurrentRate,
    String? jsLib,
    String? variableComment,
    String? exploreUrl,
    String? searchUrl,
    int? lastUpdateTime,
    int? respondTime,
    int? weight,
    LegadoExploreRule? ruleExplore,
    LegadoSearchRule? ruleSearch,
    LegadoBookInfoRule? ruleBookInfo,
    LegadoTocRule? ruleToc,
    LegadoContentRule? ruleContent,
    LegadoCommentRule? ruleComment,
    Map<String, dynamic>? extraFields,
  }) {
    return LegadoBookSource(
      variantName: variantName ?? this.variantName,
      importedName: importedName ?? this.importedName,
      bookSourceUrl: bookSourceUrl ?? this.bookSourceUrl,
      bookSourceName: bookSourceName ?? this.bookSourceName,
      bookSourceGroup: bookSourceGroup ?? this.bookSourceGroup,
      bookSourceType: bookSourceType ?? this.bookSourceType,
      bookSourceComment: bookSourceComment ?? this.bookSourceComment,
      bookUrlPattern: bookUrlPattern ?? this.bookUrlPattern,
      customOrder: customOrder ?? this.customOrder,
      enabled: enabled ?? this.enabled,
      enabledExplore: enabledExplore ?? this.enabledExplore,
      enabledCookieJar: enabledCookieJar ?? this.enabledCookieJar,
      header: header ?? this.header,
      loginUrl: loginUrl ?? this.loginUrl,
      loginUi: loginUi ?? this.loginUi,
      loginCheckJs: loginCheckJs ?? this.loginCheckJs,
      concurrentRate: concurrentRate ?? this.concurrentRate,
      jsLib: jsLib ?? this.jsLib,
      variableComment: variableComment ?? this.variableComment,
      exploreUrl: exploreUrl ?? this.exploreUrl,
      searchUrl: searchUrl ?? this.searchUrl,
      lastUpdateTime: lastUpdateTime ?? this.lastUpdateTime,
      respondTime: respondTime ?? this.respondTime,
      weight: weight ?? this.weight,
      ruleExplore: ruleExplore ?? this.ruleExplore,
      ruleSearch: ruleSearch ?? this.ruleSearch,
      ruleBookInfo: ruleBookInfo ?? this.ruleBookInfo,
      ruleToc: ruleToc ?? this.ruleToc,
      ruleContent: ruleContent ?? this.ruleContent,
      ruleComment: ruleComment ?? this.ruleComment,
      extraFields: extraFields ?? this.extraFields,
    );
  }

  static const _knownKeys = <String>{
    '_fqVariantName',
    '_fqImportedName',
    'bookSourceUrl',
    'bookSourceName',
    'bookSourceGroup',
    'bookSourceType',
    'bookSourceComment',
    'bookUrlPattern',
    'customOrder',
    'enabled',
    'enabledExplore',
    'enabledCookieJar',
    'header',
    'loginUrl',
    'loginUi',
    'loginCheckJs',
    'concurrentRate',
    'jsLib',
    'variableComment',
    'exploreUrl',
    'searchUrl',
    'lastUpdateTime',
    'respondTime',
    'weight',
    'ruleExplore',
    'ruleSearch',
    'ruleBookInfo',
    'ruleToc',
    'ruleContent',
    'ruleComment',
  };

  static String _asStr(dynamic v) => v == null
      ? ''
      : v is Map || v is List
      ? jsonEncode(v)
      : v.toString();

  static int _asInt(dynamic v, [int fallback = 0]) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim()) ?? fallback;
    return fallback;
  }

  static bool _asBool(dynamic v, [bool fallback = true]) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final low = v.trim().toLowerCase();
      if (low == 'true' || low == '1') return true;
      if (low == 'false' || low == '0') return false;
    }
    return fallback;
  }

  // Older exports can contain a JSON-encoded object or an empty placeholder.
  // Dropping a malformed rule would turn an update into a partial replacement.
  static Map<String, dynamic>? _rule(String key, Object? value) {
    if (value == null) return null;
    if (value is String) {
      final text = value.trim();
      if (text.isEmpty || text == 'null') return null;
      try {
        value = jsonDecode(text);
      } on FormatException {
        throw FormatException('$key 格式无效');
      }
    }
    if (value is Map) return value.cast<String, dynamic>();
    throw FormatException('$key 格式无效');
  }

  static LegadoBookSource? tryFromJson(Map<String, dynamic> j) {
    try {
      return LegadoBookSource.fromJson(j);
    } on FormatException {
      return null;
    }
  }

  factory LegadoBookSource.fromJson(Map<String, dynamic> j) {
    final url = _asStr(j['bookSourceUrl']).trim();
    final name = _asStr(j['bookSourceName']).trim();
    if (url.isEmpty || name.isEmpty) {
      throw const FormatException('缺少名称或地址');
    }

    final extras = <String, dynamic>{};
    for (final entry in j.entries) {
      if (!_knownKeys.contains(entry.key)) {
        extras[entry.key] = entry.value;
      }
    }

    // Some search-only exports use [] for the unused discovery rule.
    // Keep rejecting arrays when a discovery URL actually needs the rule.
    final exploreUrl = _asStr(j['exploreUrl']);
    final exploreRule = j['ruleExplore'];
    final re =
        exploreRule is List && exploreRule.isEmpty && exploreUrl.trim().isEmpty
        ? null
        : _rule('ruleExplore', exploreRule);
    final rs = _rule('ruleSearch', j['ruleSearch']);
    final bi = _rule('ruleBookInfo', j['ruleBookInfo']);
    final rt = _rule('ruleToc', j['ruleToc']);
    final rc = _rule('ruleContent', j['ruleContent']);
    final rcm = _rule('ruleComment', j['ruleComment']);

    return LegadoBookSource(
      bookSourceUrl: url,
      bookSourceName: name,
      bookSourceGroup: _asStr(j['bookSourceGroup']),
      bookSourceType: _asInt(j['bookSourceType'], 0),
      bookSourceComment: _asStr(j['bookSourceComment']),
      bookUrlPattern: _asStr(j['bookUrlPattern']),
      customOrder: _asInt(j['customOrder'], 0),
      enabled: _asBool(j['enabled'], true),
      enabledExplore: _asBool(j['enabledExplore'], true),
      enabledCookieJar: _asBool(j['enabledCookieJar'], true),
      header: _asStr(j['header']),
      loginUrl: _asStr(j['loginUrl']),
      loginUi: _asStr(j['loginUi']),
      loginCheckJs: _asStr(j['loginCheckJs']),
      concurrentRate: _asStr(j['concurrentRate']),
      jsLib: _asStr(j['jsLib']),
      variableComment: _asStr(j['variableComment']),
      exploreUrl: exploreUrl,
      searchUrl: _asStr(j['searchUrl']),
      lastUpdateTime: _asInt(j['lastUpdateTime'], 0),
      respondTime: _asInt(j['respondTime'], 180000),
      weight: _asInt(j['weight'], 0),
      ruleExplore: re == null ? null : LegadoExploreRule.fromJson(re),
      ruleSearch: rs == null ? null : LegadoSearchRule.fromJson(rs),
      ruleBookInfo: bi == null ? null : LegadoBookInfoRule.fromJson(bi),
      ruleToc: rt == null ? null : LegadoTocRule.fromJson(rt),
      ruleContent: rc == null ? null : LegadoContentRule.fromJson(rc),
      ruleComment: rcm == null ? null : LegadoCommentRule.fromJson(rcm),
      extraFields: extras,
    );
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      ...extraFields,
      'bookSourceUrl': bookSourceUrl,
      'bookSourceName': bookSourceName,
      if (bookSourceGroup.isNotEmpty) 'bookSourceGroup': bookSourceGroup,
      'bookSourceType': bookSourceType,
      if (bookSourceComment.isNotEmpty) 'bookSourceComment': bookSourceComment,
      if (bookUrlPattern.isNotEmpty) 'bookUrlPattern': bookUrlPattern,
      'customOrder': customOrder,
      'enabled': enabled,
      'enabledExplore': enabledExplore,
      'enabledCookieJar': enabledCookieJar,
      if (header.isNotEmpty) 'header': header,
      if (loginUrl.isNotEmpty) 'loginUrl': loginUrl,
      if (loginUi.isNotEmpty) 'loginUi': loginUi,
      if (loginCheckJs.isNotEmpty) 'loginCheckJs': loginCheckJs,
      if (concurrentRate.isNotEmpty) 'concurrentRate': concurrentRate,
      if (jsLib.isNotEmpty) 'jsLib': jsLib,
      if (variableComment.isNotEmpty) 'variableComment': variableComment,
      if (exploreUrl.isNotEmpty) 'exploreUrl': exploreUrl,
      if (searchUrl.isNotEmpty) 'searchUrl': searchUrl,
      'lastUpdateTime': lastUpdateTime,
      'respondTime': respondTime,
      'weight': weight,
      if (ruleExplore != null) 'ruleExplore': ruleExplore!.toJson(),
      if (ruleSearch != null) 'ruleSearch': ruleSearch!.toJson(),
      if (ruleBookInfo != null) 'ruleBookInfo': ruleBookInfo!.toJson(),
      if (ruleToc != null) 'ruleToc': ruleToc!.toJson(),
      if (ruleContent != null) 'ruleContent': ruleContent!.toJson(),
      if (ruleComment != null) 'ruleComment': ruleComment!.toJson(),
    };
    return map;
  }

  /// Parse either a single JSON object or a JSON array of Legado book sources.
  static List<LegadoBookSource> parseJsonText(String rawJson) {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) return const [];
    final decoded = jsonDecode(trimmed);
    final out = <LegadoBookSource>[];
    if (decoded is Map) {
      final parsed = tryFromJson(decoded.cast<String, dynamic>());
      if (parsed != null) out.add(parsed);
    } else if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) {
          final parsed = tryFromJson(item.cast<String, dynamic>());
          if (parsed != null) out.add(parsed);
        }
      }
    }
    return out;
  }
}

// Preserve additional rule keys used by newer readers when editing a sibling field.
Map<String, dynamic> _extraRuleFields(
  Map<String, dynamic> json,
  Set<String> known,
) => {
  for (final entry in json.entries)
    if (!known.contains(entry.key)) entry.key: entry.value,
};

class LegadoExploreRule {
  const LegadoExploreRule({
    this.extraFields = const {},
    this.bookList = '',
    this.name = '',
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.bookUrl = '',
    this.coverUrl = '',
    this.wordCount = '',
  });

  final Map<String, dynamic> extraFields;
  final String bookList;
  final String name;
  final String author;
  final String intro;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String bookUrl;
  final String coverUrl;
  final String wordCount;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoExploreRule.fromJson(Map<String, dynamic> j) =>
      LegadoExploreRule(
        extraFields: _extraRuleFields(j, const {
          'bookList',
          'name',
          'author',
          'intro',
          'kind',
          'lastChapter',
          'updateTime',
          'bookUrl',
          'coverUrl',
          'wordCount',
        }),
        bookList: _s(j['bookList']),
        name: _s(j['name']),
        author: _s(j['author']),
        intro: _s(j['intro']),
        kind: _s(j['kind']),
        lastChapter: _s(j['lastChapter']),
        updateTime: _s(j['updateTime']),
        bookUrl: _s(j['bookUrl']),
        coverUrl: _s(j['coverUrl']),
        wordCount: _s(j['wordCount']),
      );

  Map<String, dynamic> toJson() => {
    ...extraFields,
    if (bookList.isNotEmpty) 'bookList': bookList,
    if (name.isNotEmpty) 'name': name,
    if (author.isNotEmpty) 'author': author,
    if (intro.isNotEmpty) 'intro': intro,
    if (kind.isNotEmpty) 'kind': kind,
    if (lastChapter.isNotEmpty) 'lastChapter': lastChapter,
    if (updateTime.isNotEmpty) 'updateTime': updateTime,
    if (bookUrl.isNotEmpty) 'bookUrl': bookUrl,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    if (wordCount.isNotEmpty) 'wordCount': wordCount,
  };
}

class LegadoSearchRule {
  const LegadoSearchRule({
    this.extraFields = const {},
    this.checkKeyWord = '',
    this.bookList = '',
    this.name = '',
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.bookUrl = '',
    this.coverUrl = '',
    this.wordCount = '',
  });

  final Map<String, dynamic> extraFields;
  final String checkKeyWord;
  final String bookList;
  final String name;
  final String author;
  final String intro;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String bookUrl;
  final String coverUrl;
  final String wordCount;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoSearchRule.fromJson(Map<String, dynamic> j) => LegadoSearchRule(
    extraFields: _extraRuleFields(j, const {
      'checkKeyWord',
      'bookList',
      'name',
      'author',
      'intro',
      'kind',
      'lastChapter',
      'updateTime',
      'bookUrl',
      'coverUrl',
      'wordCount',
    }),
    checkKeyWord: _s(j['checkKeyWord']),
    bookList: _s(j['bookList']),
    name: _s(j['name']),
    author: _s(j['author']),
    intro: _s(j['intro']),
    kind: _s(j['kind']),
    lastChapter: _s(j['lastChapter']),
    updateTime: _s(j['updateTime']),
    bookUrl: _s(j['bookUrl']),
    coverUrl: _s(j['coverUrl']),
    wordCount: _s(j['wordCount']),
  );

  Map<String, dynamic> toJson() => {
    ...extraFields,
    if (checkKeyWord.isNotEmpty) 'checkKeyWord': checkKeyWord,
    if (bookList.isNotEmpty) 'bookList': bookList,
    if (name.isNotEmpty) 'name': name,
    if (author.isNotEmpty) 'author': author,
    if (intro.isNotEmpty) 'intro': intro,
    if (kind.isNotEmpty) 'kind': kind,
    if (lastChapter.isNotEmpty) 'lastChapter': lastChapter,
    if (updateTime.isNotEmpty) 'updateTime': updateTime,
    if (bookUrl.isNotEmpty) 'bookUrl': bookUrl,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    if (wordCount.isNotEmpty) 'wordCount': wordCount,
  };
}

class LegadoBookInfoRule {
  const LegadoBookInfoRule({
    this.extraFields = const {},
    this.init = '',
    this.name = '',
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.coverUrl = '',
    this.tocUrl = '',
    this.wordCount = '',
    this.canReName = '',
  });

  final Map<String, dynamic> extraFields;
  final String init;
  final String name;
  final String author;
  final String intro;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String coverUrl;
  final String tocUrl;
  final String wordCount;
  final String canReName;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoBookInfoRule.fromJson(Map<String, dynamic> j) =>
      LegadoBookInfoRule(
        extraFields: _extraRuleFields(j, const {
          'init',
          'name',
          'author',
          'intro',
          'kind',
          'lastChapter',
          'updateTime',
          'coverUrl',
          'tocUrl',
          'wordCount',
          'canReName',
        }),
        init: _s(j['init']),
        name: _s(j['name']),
        author: _s(j['author']),
        intro: _s(j['intro']),
        kind: _s(j['kind']),
        lastChapter: _s(j['lastChapter']),
        updateTime: _s(j['updateTime']),
        coverUrl: _s(j['coverUrl']),
        tocUrl: _s(j['tocUrl']),
        wordCount: _s(j['wordCount']),
        canReName: _s(j['canReName']),
      );

  Map<String, dynamic> toJson() => {
    ...extraFields,
    if (init.isNotEmpty) 'init': init,
    if (name.isNotEmpty) 'name': name,
    if (author.isNotEmpty) 'author': author,
    if (intro.isNotEmpty) 'intro': intro,
    if (kind.isNotEmpty) 'kind': kind,
    if (lastChapter.isNotEmpty) 'lastChapter': lastChapter,
    if (updateTime.isNotEmpty) 'updateTime': updateTime,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    if (tocUrl.isNotEmpty) 'tocUrl': tocUrl,
    if (wordCount.isNotEmpty) 'wordCount': wordCount,
    if (canReName.isNotEmpty) 'canReName': canReName,
  };
}

class LegadoTocRule {
  const LegadoTocRule({
    this.extraFields = const {},
    this.preUpdateJs = '',
    this.chapterList = '',
    this.chapterName = '',
    this.chapterUrl = '',
    this.formatJs = '',
    this.isVolume = '',
    this.isVip = '',
    this.isPay = '',
    this.updateTime = '',
    this.nextTocUrl = '',
  });

  final Map<String, dynamic> extraFields;
  final String preUpdateJs;
  final String chapterList;
  final String chapterName;
  final String chapterUrl;
  final String formatJs;
  final String isVolume;
  final String isVip;
  final String isPay;
  final String updateTime;
  final String nextTocUrl;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoTocRule.fromJson(Map<String, dynamic> j) => LegadoTocRule(
    extraFields: _extraRuleFields(j, const {
      'preUpdateJs',
      'chapterList',
      'chapterName',
      'chapterUrl',
      'formatJs',
      'isVolume',
      'isVip',
      'isPay',
      'updateTime',
      'nextTocUrl',
    }),
    preUpdateJs: _s(j['preUpdateJs']),
    chapterList: _s(j['chapterList']),
    chapterName: _s(j['chapterName']),
    chapterUrl: _s(j['chapterUrl']),
    formatJs: _s(j['formatJs']),
    isVolume: _s(j['isVolume']),
    isVip: _s(j['isVip']),
    isPay: _s(j['isPay']),
    updateTime: _s(j['updateTime']),
    nextTocUrl: _s(j['nextTocUrl']),
  );

  Map<String, dynamic> toJson() => {
    ...extraFields,
    if (preUpdateJs.isNotEmpty) 'preUpdateJs': preUpdateJs,
    if (chapterList.isNotEmpty) 'chapterList': chapterList,
    if (chapterName.isNotEmpty) 'chapterName': chapterName,
    if (chapterUrl.isNotEmpty) 'chapterUrl': chapterUrl,
    if (formatJs.isNotEmpty) 'formatJs': formatJs,
    if (isVolume.isNotEmpty) 'isVolume': isVolume,
    if (isVip.isNotEmpty) 'isVip': isVip,
    if (isPay.isNotEmpty) 'isPay': isPay,
    if (updateTime.isNotEmpty) 'updateTime': updateTime,
    if (nextTocUrl.isNotEmpty) 'nextTocUrl': nextTocUrl,
  };
}

class LegadoContentRule {
  const LegadoContentRule({
    this.extraFields = const {},
    this.content = '',
    this.subContent = '',
    this.title = '',
    this.nextContentUrl = '',
    this.webJs = '',
    this.sourceRegex = '',
    this.replaceRegex = '',
    this.imageStyle = '',
    this.payAction = '',
  });

  final Map<String, dynamic> extraFields;
  final String content;
  final String subContent;
  final String title;
  final String nextContentUrl;
  final String webJs;
  final String sourceRegex;
  final String replaceRegex;
  final String imageStyle;
  final String payAction;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoContentRule.fromJson(Map<String, dynamic> j) =>
      LegadoContentRule(
        extraFields: _extraRuleFields(j, const {
          'content',
          'subContent',
          'title',
          'nextContentUrl',
          'webJs',
          'sourceRegex',
          'replaceRegex',
          'imageStyle',
          'payAction',
        }),
        content: _s(j['content']),
        subContent: _s(j['subContent']),
        title: _s(j['title']),
        nextContentUrl: _s(j['nextContentUrl']),
        webJs: _s(j['webJs']),
        sourceRegex: _s(j['sourceRegex']),
        replaceRegex: _s(j['replaceRegex']),
        imageStyle: _s(j['imageStyle']),
        payAction: _s(j['payAction']),
      );

  Map<String, dynamic> toJson() => {
    ...extraFields,
    if (content.isNotEmpty) 'content': content,
    if (subContent.isNotEmpty) 'subContent': subContent,
    if (title.isNotEmpty) 'title': title,
    if (nextContentUrl.isNotEmpty) 'nextContentUrl': nextContentUrl,
    if (webJs.isNotEmpty) 'webJs': webJs,
    if (sourceRegex.isNotEmpty) 'sourceRegex': sourceRegex,
    if (replaceRegex.isNotEmpty) 'replaceRegex': replaceRegex,
    if (imageStyle.isNotEmpty) 'imageStyle': imageStyle,
    if (payAction.isNotEmpty) 'payAction': payAction,
  };
}

enum LegadoCheckIssue {
  network('网络或站点异常'),
  verification('需要登录或验证'),
  rule('规则失效'),
  cancelled('已停止');

  const LegadoCheckIssue(this.label);
  final String label;
}

/// Result of checking whether a Legado book source is reachable and healthy.
class LegadoSourceCheckResult {
  const LegadoSourceCheckResult({
    required this.sourceUrl,
    required this.ok,
    required this.elapsedMs,
    this.searchHitCount,
    this.stage = '',
    this.message = '',
    this.checkedAtMs = 0,
    this.checkedGroups = const {},
    this.failedGroups = const {},
    LegadoCheckIssue? issue,
  }) : issue = ok || searchHitCount == 0
           ? null
           : issue ?? LegadoCheckIssue.rule;

  final String sourceUrl;
  final bool ok;
  final int elapsedMs;

  /// Search-only checks report the count. Multi-stage checks report zero
  /// only when search was empty and no other stage failed.
  final int? searchHitCount;

  final LegadoCheckIssue? issue;
  bool get searchMissed => searchHitCount == 0;
  bool get canRetry => issue != null && issue != LegadoCheckIssue.cancelled;

  /// Only confirmed failures participate in the manual disable action.
  bool get failed => issue == LegadoCheckIssue.rule;

  final String stage;
  final String message;
  final int checkedAtMs;
  final Set<String> checkedGroups;
  final Set<String> failedGroups;
}

/// Optional comment/review rules for text sources that expose a comment API.
///
/// Each field is a normal Legado rule / `@js:` script. The reader runs them
/// with its usual globals (`baseUrl`, `book`, `chapter`, `result`, `key`,
/// `page`) and expects compact JSON back:
///
/// * [ideas] -> `{"bubbles":[{"key":"<md5:8>","count":12,"hot":true}],
///   "chapterCount":34}` (also accepts a map of key -> count).
/// * [comments] -> `{"comments":[{"id":"…","user":"…","text":"…",
///   "likes":3,"time":"…"}],"total":12}`; `key` is the paragraph's md5 prefix.
/// * [chapterComments] -> same shape as [comments] for chapter-end comments.
/// * [reviews] -> same shape as [comments] for book reviews.
/// * [replies] -> `{"replies":[{"id":"…","user":"…","text":"…",
///   "likes":3,"time":"2026-01-01"}],"total":12,"hasMore":true,"next":2}`;
///   `key` is the paragraph's md5 prefix and `commentId` is the parent comment
///   whose replies are being paged.
class LegadoCommentRule {
  const LegadoCommentRule({
    this.extraFields = const {},
    this.ideas = '',
    this.comments = '',
    this.chapterComments = '',
    this.reviews = '',
    this.replies = '',
  });

  final Map<String, dynamic> extraFields;
  final String ideas;
  final String comments;
  final String chapterComments;
  final String reviews;
  final String replies;

  bool get hasIdeas => ideas.trim().isNotEmpty;
  bool get hasComments =>
      comments.trim().isNotEmpty || chapterComments.trim().isNotEmpty;
  bool get hasReviews => reviews.trim().isNotEmpty;
  bool get hasReplies => replies.trim().isNotEmpty;

  static String _s(dynamic v) => v == null ? '' : v.toString();

  factory LegadoCommentRule.fromJson(Map<String, dynamic> j) =>
      LegadoCommentRule(
        extraFields: _extraRuleFields(j, const {
          'ideas',
          'comments',
          'chapterComments',
          'reviews',
          'replies',
        }),
        ideas: _s(j['ideas']),
        comments: _s(j['comments']),
        chapterComments: _s(j['chapterComments']),
        reviews: _s(j['reviews']),
        replies: _s(j['replies']),
      );

  Map<String, dynamic> toJson() => {
    ...extraFields,
    if (ideas.isNotEmpty) 'ideas': ideas,
    if (comments.isNotEmpty) 'comments': comments,
    if (chapterComments.isNotEmpty) 'chapterComments': chapterComments,
    if (reviews.isNotEmpty) 'reviews': reviews,
    if (replies.isNotEmpty) 'replies': replies,
  };
}
