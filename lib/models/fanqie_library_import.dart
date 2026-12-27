/// Credential-free projection shared by Android import and the local converter.
/// Only explicit novel records enter the reader; audio/comic identities differ.
library;

import 'media_item.dart';

bool resolveFanqieChapter(Map<String, dynamic> record, List<Chapter> chapters) {
  final chapterId = record['chapterId'];
  if (chapterId == null) return false;
  final index = chapters.indexWhere((c) => c.itemId == chapterId);
  if (index < 0) return false;
  record['episode'] = index;
  record['chapterCount'] = chapters.length;
  record['progress'] = index / chapters.length;
  record['ep'] = '第 ${index + 1} 章';
  return true;
}

class FanqieShelfCoverage {
  const FanqieShelfCoverage({
    required this.expected,
    required this.received,
    required this.problem,
  });

  final int? expected;
  final int received;
  final String? problem;

  Map<String, dynamic> toJson() => {
    'expected': ?expected,
    'received': received,
    'problem': ?problem,
  };

  static FanqieShelfCoverage? fromJson(Object? value) {
    if (value is! Map || value['received'] is! int) return null;
    return FanqieShelfCoverage(
      expected: value['expected'] as int?,
      received: value['received'] as int,
      problem: value['problem'] as String?,
    );
  }

  bool get verified => expected == received && problem == null;
  bool get incomplete => problem != null || (expected != null && !verified);
  bool get unverified => !verified && !incomplete;

  String get message {
    final counts = expected == null
        ? '上游未提供总数，实收 $received 本'
        : '应有 $expected 本，实收 $received 本';
    if (verified) return '书架对账一致：$counts。';
    if (incomplete) {
      return '书架未导入：$counts。${problem ?? '数量不一致'}，请重新采集。';
    }
    return '书架无法核对：$counts，可能不完整。';
  }
}

class FanqieLibraryImport {
  final Map<String, Map<String, dynamic>> _books = {};
  final Map<String, Map<String, dynamic>> _positions = {};
  final Set<String> _shelfIds = {};
  final Set<String> _deletedShelfIds = {};
  final Set<String> _activeShelfIds = {};
  // Untyped folder items are provisional until an explicit book type arrives.
  final Set<String> _nonNovelIds = {};
  final Set<String> _untypedShelfIds = {};
  final Set<String> _historyIds = {};
  final Set<String> _folders = <String>{};
  final Set<String> _listedFolders = <String>{};
  final Map<String, String> _folderNamesById = {};
  final Map<String, String> _groupHints = {};
  final Map<String, String> _groupIdHints = {};
  final Map<String, String> _folderMemberships = {};
  final Map<String, int> _pendingPages = {};
  int? _expected;
  String? _shelfProblem;
  bool _hasShelfSource = false;
  bool _shelfSourceFailed = false;
  bool _observedShelf = false;
  int received = 0;
  int failed = 0;
  int incomplete = 0;
  int skipped = 0;

  static bool isShelfResource(Object? resource) =>
      resource == 'shelf_list' ||
      resource == 'shelf_info' ||
      resource == 'folder_list' ||
      resource == 'folder_detail';

  static bool _isDeleted(Map raw) =>
      raw['is_delete'] == true ||
      raw['is_delete'] == 1 ||
      raw['is_delete'] == '1';

  FanqieShelfCoverage get shelfCoverage => FanqieShelfCoverage(
    expected: _expected,
    received: _activeShelfIds.length,
    problem: _shelfProblem ?? (_pendingPages.isNotEmpty ? '书架分页未完成' : null),
  );

  FanqieShelfCoverage? get observedCoverage =>
      _observedShelf ? shelfCoverage : null;

  void markShelfIncomplete(String reason) => _shelfProblem ??= reason;

  void _recordExpected(int total) {
    if (_expected != null && _expected != total) {
      _shelfProblem ??= '上游书架总数发生变化';
    } else {
      _expected = total;
    }
  }

  static int? _listCount(Map data) {
    for (final field in [
      'book_shelf_info_all',
      'book_shelf_info',
      'book_list',
      'data_list',
      'items',
    ]) {
      final value = data[field];
      if (value is List) return value.length;
    }
    return null;
  }

  void _observePage(Map<String, dynamic> source, dynamic data) {
    final resource = source['resource'];
    final snapshot = resource == 'shelf_list' || resource == 'shelf_info';
    if (data is! Map) {
      if (data is! List) _shelfProblem ??= '书架响应缺少数据';
      return;
    }
    final key = '$resource:${source['folderId'] ?? ''}';
    final offset = int.tryParse('${source['offset'] ?? 0}');
    if ((_pendingPages.remove(key) ?? 0) != offset) {
      markShelfIncomplete('书架分页不连续');
    }
    final more = data['has_more'];
    final all = data['is_all'];
    if ((more != null && more is! bool) || (all != null && all is! bool)) {
      markShelfIncomplete('书架分页标记无效');
    } else if (more == true || all == false) {
      final next = nextPageOffset(data, offset, allowItems: snapshot);
      if (more == false ||
          next == null ||
          offset == null ||
          next <= offset ||
          next > 100000) {
        markShelfIncomplete('书架分页未完成，缺少有效的下一页');
      } else {
        _pendingPages[key] = next;
      }
    }
    if (!snapshot) return;
    const listFields = [
      'book_shelf_info_all',
      'book_shelf_info',
      'book_list',
      'data_list',
      'items',
    ];
    final present = listFields.where(data.containsKey).toList();
    if (present.isNotEmpty && !present.any((field) => data[field] is List)) {
      markShelfIncomplete('书架响应缺少有效列表');
    }
    final listCount = _listCount(data);
    final snapshotLimit = source['snapshotLimit'];
    if (offset == 0 &&
        !data.containsKey('total') &&
        !data.containsKey('total_count') &&
        snapshotLimit is int &&
        snapshotLimit > 0 &&
        listCount != null &&
        listCount < snapshotLimit &&
        more != true &&
        all != false) {
      // A snapshot shorter than the requested upstream count bound proves no
      // further rows exist even though this endpoint omits an explicit total.
      _recordExpected(listCount);
    }
    for (final field in ['total_count', 'total']) {
      if (!data.containsKey(field)) continue;
      final total = int.tryParse('${data[field]}');
      if (total == null || total < 0) {
        _shelfProblem ??= '书架总数无效';
      } else {
        _recordExpected(total);
      }
    }
  }

  /// 公共主页 `bookshelf/v` 风格：`items[]` 分页没有 `next_offset`，
  /// 但每页返回的条数就是偏移步长。其它书架接口仍要求显式游标。
  static int? nextPageOffset(
    Map data,
    int? offset, {
    required bool allowItems,
  }) {
    if (data.containsKey('next_offset')) {
      return int.tryParse('${data['next_offset']}');
    }
    if (!allowItems ||
        data['has_more'] != true ||
        offset == null ||
        data.containsKey('is_all')) {
      return null;
    }
    final items = data['items'];
    if (items is! List || items.isEmpty) return null;
    final next = offset + items.length;
    return next > offset && next <= 100000 ? next : null;
  }

  void addSource(Map<String, dynamic> source) {
    final resource = source['resource'];
    final status = source['status'];
    final shelf = isShelfResource(resource);
    if (shelf) _observedShelf = true;
    if (status == 'received') {
      received++;
    } else if (status == 'incomplete') {
      // 采集层已判定这一来源没有走完（分页中断、分页标记缺失或达到上限）。
      // 已收到的条目仍可供历史导入使用，但书架不能被当作完整快照。
      incomplete++;
      if (shelf) {
        _shelfSourceFailed = true;
        _shelfProblem ??= '书架分页未完成';
      }
    } else {
      failed++;
      if (shelf) {
        _shelfSourceFailed = true;
        _shelfProblem ??= '书架接口读取失败';
      }
      return;
    }
    final payload = source['payload'];
    if (payload is! Map || !const [0, '0'].contains(payload['code'])) {
      if (shelf) {
        _shelfSourceFailed = true;
        _shelfProblem ??= status == 'incomplete' ? '书架分页未完成' : '书架接口响应无效';
      }
      return;
    }
    final data = payload['data'];
    if (resource == 'book_detail') {
      if (data is Map) _metadata(data);
      return;
    }
    if (resource == 'history' && data is Map) {
      for (final raw in data['data_list'] as List? ?? const []) {
        if (raw is! Map) continue;
        if (!_novel(raw) || _isDeleted(raw)) {
          skipped++;
          continue;
        }
        final record = _include(raw);
        if (record == null) continue;
        _historyIds.add(record['id'] as String);
        final time = _time(raw);
        if (time > (record['time'] as int)) record['time'] = time;
      }
    } else if (shelf) {
      _observePage(source, data);
      _hasShelfSource = true;
      if (resource == 'folder_list') {
        _collectFolderList(data);
        return;
      }
      if (resource == 'folder_detail') {
        _collectFolderDetail(data, requestId: _id(source['folderId']));
        return;
      }
      if (data is! Map) {
        _visitShelfValue(data);
        return;
      }
      for (final name in [
        'book_shelf_info_all',
        'book_shelf_info',
        'book_list',
        'data_list',
        'items',
      ]) {
        if (data[name] is List) _visitShelfValue(data[name]);
      }
    } else if ((resource == 'progress_list' || resource == 'progress_batch') &&
        data is List) {
      for (final raw in data) {
        if (raw is! Map || !_novel(raw)) continue;
        final record = _include(raw);
        final chapter = _id(raw['item_id']);
        if (record == null) continue;
        final id = record['id'] as String;
        _historyIds.add(id);
        if (chapter == null) continue;
        final time = _time(raw);
        final previous = _positions[id];
        if (previous != null && time < (previous['time'] as int)) continue;
        _positions[id] = {
          'time': time,
          'chapterId': chapter,
          // Preserve evidence, never reinterpret paragraph offsets as UTF-16.
          'officialAnchor': {
            for (final key in [
              'order',
              'real_chapter_order',
              'paragraph_id',
              'paragraph_offset',
              'item_progress_rate',
              'progress_rate',
            ])
              if (raw[key] is num || raw[key] is String) key: raw[key],
          },
        };
      }
    }
  }

  static const _detailKeys = [
    'book',
    'book_detail',
    'book_info',
    'detail',
    'item_detail',
  ];

  void _visitShelfValue(
    dynamic value, {
    String? folderName,
    bool folderItems = false,
  }) {
    if (value is List) {
      for (final item in value) {
        _visitShelfValue(
          item,
          folderName: folderName,
          folderItems: folderItems,
        );
      }
      return;
    }
    if (value is! Map) return;
    var id = _id(value['book_id_str']) ?? _id(value['book_id']);
    var fromItemId = false;
    var deleted = _isDeleted(value);
    var hasType = value.containsKey('book_type');
    var type = int.tryParse('${value['book_type']}');
    if (folderItems) {
      for (final key in _detailKeys) {
        final nested = value[key];
        if (nested is! Map) continue;
        final nestedId = _id(nested['book_id_str']) ?? _id(nested['book_id']);
        if (id != null && nestedId != null && nestedId != id) continue;
        id ??= nestedId;
        deleted |= _isDeleted(nested);
        if (nested.containsKey('book_type')) {
          final nestedType = int.tryParse('${nested['book_type']}');
          if (!hasType || type == 0) type = nestedType;
          hasType = true;
        }
      }
      if (id == null) {
        id = _id(value['item_id_str']) ?? _id(value['item_id']);
        fromItemId = id != null;
      }
    }
    final hasBookFields =
        value.containsKey('book_type') ||
        value.containsKey('book_id') ||
        value.containsKey('book_id_str');
    final isFolderItem =
        folderItems &&
        (value.containsKey('item_id') || value.containsKey('item_id_str'));
    if (id == null && (hasBookFields || isFolderItem)) {
      skipped++;
      _shelfProblem ??= '书架条目缺少有效 ID 或类型';
      return;
    }
    if (id != null && (hasBookFields || isFolderItem)) {
      if (deleted) {
        skipped++;
        _deletedShelfIds.add(id);
        _untypedShelfIds.remove(id);
        _activeShelfIds.remove(id);
        _shelfIds.remove(id);
        _folderMemberships.remove(id);
        _groupHints.remove(id);
        _groupIdHints.remove(id);
        return;
      }
      if (_deletedShelfIds.contains(id)) {
        skipped++;
        return;
      }
      if (type == null && (hasType || !folderItems)) {
        skipped++;
        _shelfProblem ??= '书架条目缺少有效 ID 或类型';
        return;
      }
      final isNovel = hasType ? type == 0 : !_nonNovelIds.contains(id);
      // 书架总数按真实书架身份对账；文件夹里非小说条目的 item_id 可能是
      // 另一套媒体 ID，不能拿来冒充书架总数。
      if (!isNovel) {
        _nonNovelIds.add(id);
        if (_untypedShelfIds.remove(id)) {
          _shelfIds.remove(id);
          _activeShelfIds.remove(id);
          _folderMemberships.remove(id);
        }
        if (!fromItemId) _activeShelfIds.add(id);
        skipped++;
        return;
      }
      _activeShelfIds.add(id);
      if (hasType) {
        _untypedShelfIds.remove(id);
      } else if (!_shelfIds.contains(id)) {
        _untypedShelfIds.add(id);
      }
      // A book record's nested maps/lists are its own fields (author info,
      // nested recommendations), not more shelf entries. Recursing into them
      // would import recommendations and related books as if the user had shelved them.
      final record = _include(value, fallbackId: id);
      if (record == null) return;
      _shelfIds.add(id);
      final time = _time(value);
      if (time > (record['time'] as int)) record['time'] = time;
      if (folderName != null) {
        _registerFolder(folderName);
        _folderMemberships[id] = folderName;
      } else {
        _noteGroupHint(id, value);
      }
      return;
    }
    for (final entry in value.entries) {
      final key = entry.key.toString().toLowerCase();
      if (key.contains('recommend') ||
          key.contains('delete') ||
          key == 'booklist' ||
          key == 'bookshelf_tab') {
        continue;
      }
      final child = entry.value;
      if (child is Map || child is List) {
        _visitShelfValue(
          child,
          folderName: folderName,
          folderItems: folderItems,
        );
      }
    }
  }

  static String? _folderName(dynamic value) {
    if (value is! String) return null;
    final name = value.trim();
    if (name.isEmpty || name.length > 30) return null;
    return name;
  }

  String? _registerFolder(dynamic value, {bool listed = false}) {
    final name = _folderName(value);
    if (name == null) return null;
    _folders.add(name);
    if (listed) _listedFolders.add(name);
    return name;
  }

  void _noteGroupHint(String id, Map raw) {
    final name = _registerFolder(raw['group_name'] ?? raw['folder_name']);
    if (name != null) _groupHints.putIfAbsent(id, () => name);
    final groupId = _id(raw['group_id']) ?? _id(raw['folder_id']);
    if (groupId != null) _groupIdHints.putIfAbsent(id, () => groupId);
  }

  void _collectFolderList(dynamic data) {
    if (data is Map) {
      final folders = data['folders'] ?? data['folder_list'] ?? data['groups'];
      if (folders is! List) return;
      for (final raw in folders) {
        if (raw is Map) _collectFolderDetail(raw);
      }
    } else if (data is List) {
      for (final raw in data) {
        if (raw is Map) _collectFolderDetail(raw);
      }
    }
  }

  void _collectFolderDetail(dynamic data, {String? requestId}) {
    if (data is! Map) {
      _visitShelfValue(
        data,
        folderName: _folderNamesById[requestId],
        folderItems: true,
      );
      return;
    }
    if (_isDeleted(data)) return;
    final folderId =
        _id(data['folder_id_str']) ?? _id(data['folder_id']) ?? requestId;
    final folderName =
        _registerFolder(
          data['folder_name'] ?? data['name'] ?? data['group_name'],
          listed: true,
        ) ??
        (folderId == null ? null : _folderNamesById[folderId]);
    if (folderId != null && folderName != null) {
      _folderNamesById[folderId] = folderName;
    }
    const itemFields = {
      'items',
      'book_list',
      'book_shelf_info_all',
      'book_shelf_info',
      'data_list',
    };
    for (final entry in data.entries) {
      final key = entry.key.toString();
      final value = entry.value;
      if (key == 'folders' || key == 'sub_folders') {
        if (value is List) {
          for (final child in value) {
            _collectFolderDetail(child);
          }
        }
      } else if (itemFields.contains(key) && value is List) {
        _visitShelfValue(value, folderName: folderName, folderItems: true);
      }
    }
  }

  bool _novel(Map raw) => raw['book_type']?.toString() == '0';

  Map<String, dynamic>? _include(Map raw, {String? fallbackId}) {
    final id = _id(raw['book_id_str']) ?? _id(raw['book_id']) ?? fallbackId;
    if (id == null) return null;
    final record = _books.putIfAbsent(
      id,
      () => {
        'id': id,
        'bookId': id,
        'kind': 'book',
        'title': '',
        'cover': '',
        'author': '',
        'time': 0,
        'fanqieImported': true,
      },
    );
    _fill(record, raw);
    for (final key in _detailKeys) {
      final nested = raw[key];
      if (nested is Map) _fill(record, nested);
    }
    return record;
  }

  void _metadata(Map raw) {
    final id = _id(raw['book_id']);
    // Metadata alone is not proof of a shelf/history relationship.
    if (id == null) return;
    final record = _books[id];
    if (record != null) _fill(record, raw);
  }

  void _fill(Map<String, dynamic> record, Map raw) {
    for (final field in {
      'title': 'book_name',
      'cover': 'thumb_url',
      'author': 'author',
    }.entries) {
      final value = raw[field.value];
      if (value is String && value.isNotEmpty && value.length <= 8192) {
        if (field.key == 'cover') {
          final uri = Uri.tryParse(value);
          if (uri == null ||
              !const ['http', 'https'].contains(uri.scheme) ||
              uri.host.isEmpty ||
              uri.userInfo.isNotEmpty) {
            continue;
          }
        }
        record[field.key] = value;
      }
    }
  }

  Set<String> get shelfIds => Set<String>.unmodifiable(_shelfIds);

  Iterable<String> missingTitles(Iterable<String> ids) =>
      ids.where((id) => _books[id]?['title'] == '');

  Map<String, dynamic> shelfRecord(String id) => Map.unmodifiable(_books[id]!);

  /// 番茄书架里有名字的分组（含空分组）。文件夹接口返回的顺序优先，
  /// 仅出现在书架条目 group_name 的分组按首次出现追加。
  List<String> get folderNames => List<String>.unmodifiable([
    ..._listedFolders,
    for (final name in _folders)
      if (!_listedFolders.contains(name)) name,
  ]);

  /// 已导入书架的小说 → 所属番茄分组名称。
  Map<String, String> get bookFolders {
    final result = <String, String>{};
    for (final id in _shelfIds) {
      final name =
          _folderMemberships[id] ??
          _groupHints[id] ??
          _folderNamesById[_groupIdHints[id]];
      if (name != null && _folders.contains(name)) result[id] = name;
    }
    return result;
  }

  bool get hasShelfSource => _hasShelfSource;

  bool get shelfSourceFailed => _shelfSourceFailed;

  List<Map<String, dynamic>> get shelfRecords => [
    for (final record in records)
      if (_shelfIds.contains(record['id'])) record,
  ];

  List<Map<String, dynamic>> get records => [
    // A later shelf deletion or type correction must not manufacture history.
    for (final entry in _books.entries)
      if (_shelfIds.contains(entry.key) || _historyIds.contains(entry.key))
        {
          ...entry.value,
          if (_positions[entry.key] case final position?) ...{
            'chapterId': position['chapterId'],
            'officialAnchor': position['officialAnchor'],
            'time': (entry.value['time'] as int) > (position['time'] as int)
                ? entry.value['time']
                : position['time'],
          },
        },
  ];

  static int _time(Map raw) {
    final ms = int.tryParse('${raw['read_timestamp_ms']}') ?? 0;
    final seconds = int.tryParse('${raw['read_timestamp']}') ?? 0;
    final time = ms > 0 ? ms : seconds * 1000;
    return time >= 0 && time <= 8640000000000000 ? time : 0;
  }

  static String? _id(dynamic value) {
    final text = value?.toString() ?? '';
    return RegExp(r'^[0-9]{1,20}$').hasMatch(text) &&
            !RegExp(r'^0+$').hasMatch(text)
        ? text
        : null;
  }
}
