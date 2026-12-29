import 'dart:convert';

import '../models/legado_book_source.dart';

/// Named fields are a projection of a single JSON draft. Extensions not listed
/// here remain editable in JSON and round-trip when another field changes.
const _bookFields = {
  'name': '书名',
  'author': '作者',
  'intro': '简介',
  'kind': '分类',
  'lastChapter': '最新章节',
  'updateTime': '更新时间',
  'coverUrl': '封面地址',
  'wordCount': '字数',
};
const _listFields = {'bookList': '书籍列表', 'bookUrl': '详情地址', ..._bookFields};

const sourceEditorSections = <String, Map<String, String>>{
  '基本': {
    'bookSourceName': '书源名称',
    'bookSourceUrl': '书源地址（唯一标识）',
    'bookSourceGroup': '分组',
    'bookSourceComment': '备注',
    'bookSourceType': '类型（0 文本、1 音频、2 漫画、3 文件、4 视频）',
    'enabled': '启用书源',
    'enabledExplore': '启用发现',
    'bookUrlPattern': '详情地址正则',
    'customOrder': '自定义顺序',
    'weight': '权重',
    'lastUpdateTime': '更新时间（毫秒）',
    'respondTime': '响应时间（毫秒）',
  },
  '请求': {
    'header': '请求头',
    'enabledCookieJar': '保存 Cookie',
    'concurrentRate': '并发频率',
    'loginUrl': '登录地址',
    'loginUi': '登录界面',
    'loginCheckJs': '登录检查脚本',
    'jsLib': '公共脚本',
    'variableComment': '变量说明',
    'coverDecodeJs': '封面解码脚本',
    'eventListener': '监听事件',
    'customButton': '自定义按钮',
  },
  '搜索': {'searchUrl': '搜索地址', 'checkKeyWord': '校验关键词', ..._listFields},
  '发现': {'exploreUrl': '发现地址', 'exploreScreen': '发现筛选', ..._listFields},
  '详情': {
    'init': '初始化',
    ..._bookFields,
    'tocUrl': '目录地址',
    'canReName': '允许更新名称',
    'downloadUrls': '下载地址',
  },
  '目录': {
    'preUpdateJs': '目录预处理',
    'chapterList': '章节列表',
    'chapterName': '章节名称',
    'chapterUrl': '章节地址',
    'formatJs': '标题格式脚本',
    'isVolume': '分卷',
    'isVip': 'VIP 章节',
    'isPay': '已付费',
    'updateTime': '更新时间',
    'nextTocUrl': '目录下一页',
  },
  '正文': {
    'content': '正文',
    'subContent': '副正文',
    'title': '章节标题',
    'nextContentUrl': '正文下一页',
    'webJs': '网页脚本',
    'sourceRegex': '资源正则',
    'replaceRegex': '替换规则',
    'imageStyle': '图片样式',
    'imageDecode': '图片解码脚本',
    'payAction': '购买操作',
    'callBackJs': '回调脚本',
  },
  '评论': {
    'ideas': '段评统计',
    'comments': '段评',
    'chapterComments': '章评',
    'reviews': '书评',
    'replies': '回复',
  },
  '段评规则': {
    'reviewUrl': '段评地址',
    'avatarRule': '头像',
    'contentRule': '段评内容',
    'postTimeRule': '发布时间',
    'reviewQuoteUrl': '回复地址',
    'voteUpUrl': '点赞地址',
    'voteDownUrl': '取消点赞地址',
    'postReviewUrl': '发送段评地址',
    'postQuoteUrl': '发送回复地址',
    'deleteUrl': '删除段评地址',
  },
};

class LegadoSourceDraft {
  LegadoSourceDraft(Map<String, dynamic> original)
    : data = jsonDecode(jsonEncode(original)) as Map<String, dynamic>;

  LegadoSourceDraft._parsed(this.data);

  final Map<String, dynamic> data;
  static const _rules = {
    '搜索': 'ruleSearch',
    '发现': 'ruleExplore',
    '详情': 'ruleBookInfo',
    '目录': 'ruleToc',
    '正文': 'ruleContent',
    '评论': 'ruleComment',
    '段评规则': 'ruleReview',
  };
  static const switches = {
    'enabled',
    'enabledExplore',
    'enabledCookieJar',
    'eventListener',
    'customButton',
  };
  static const numbers = {
    'bookSourceType',
    'customOrder',
    'weight',
    'lastUpdateTime',
    'respondTime',
  };
  static const _root = {'searchUrl', 'exploreUrl', 'exploreScreen'};
  static String? container(String section, String key) =>
      _root.contains(key) ? null : _rules[section];

  Object? get(String section, String key) {
    final rule = container(section, key);
    final map = rule == null ? data : data[rule];
    final value = map is Map ? map[key] : null;
    if (value == null && switches.contains(key)) {
      return key == 'enabled' ||
          key == 'enabledExplore' ||
          key == 'enabledCookieJar';
    }
    if (value is Map || value is List) return jsonEncode(value);
    return value;
  }

  void set(String section, String key, Object value) {
    final rule = container(section, key);
    if (rule != null && data[rule] is! Map<String, dynamic>) {
      data[rule] = <String, dynamic>{};
    }
    final map = rule == null ? data : data[rule] as Map<String, dynamic>;
    if (value is String && value.isEmpty) {
      map.remove(key);
      if (map.isEmpty && rule != null) data.remove(rule);
    } else {
      map[key] = numbers.contains(key)
          ? int.tryParse(value.toString().trim()) ?? value
          : value;
    }
  }

  factory LegadoSourceDraft.parse(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('请填写单个书源 JSON 对象');
    }
    final draft = LegadoSourceDraft._parsed(decoded);
    draft.validate(requireIdentity: false);
    return draft;
  }

  void validate({bool requireIdentity = true}) {
    for (final key in ['bookSourceName', 'bookSourceUrl']) {
      final value = data[key];
      if (value != null && value is! String) throw FormatException('$key 应为文本');
      if (requireIdentity &&
          (value == null || (value as String).trim().isEmpty)) {
        throw const FormatException('请填写书源名称和地址');
      }
    }
    if (data.keys.any((key) => key.startsWith('_fq'))) {
      throw const FormatException('本地标识不能在书源 JSON 中设置');
    }
    for (final key in numbers) {
      if (data[key] != null && data[key] is! int) {
        throw FormatException('$key 应为整数');
      }
    }
    for (final key in switches) {
      if (data[key] != null && data[key] is! bool) {
        throw FormatException('$key 应为 true 或 false');
      }
    }
    for (final entry in _rules.entries) {
      final rule = data[entry.value];
      if (rule == null) continue;
      if (rule is! Map<String, dynamic>) {
        throw FormatException('${entry.value} 应为 JSON 对象');
      }
      for (final key in sourceEditorSections[entry.key]!.keys) {
        final value = rule[key];
        if (value is Map || value is List) {
          throw FormatException('${entry.value}.$key 应为文本');
        }
      }
    }
    for (final key in [
      'bookSourceGroup',
      'bookSourceComment',
      'bookUrlPattern',
      'searchUrl',
      'jsLib',
      'loginUrl',
      'loginCheckJs',
      'concurrentRate',
      'variableComment',
    ]) {
      if (data[key] != null && data[key] is! String) {
        throw FormatException('$key 应为文本');
      }
    }
  }

  LegadoBookSource source() {
    validate();
    return LegadoBookSource.tryFromJson(data)!;
  }

  String pretty() => const JsonEncoder.withIndent('  ').convert(data);
}
