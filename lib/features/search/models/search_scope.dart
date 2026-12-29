import 'dart:async';

import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SearchScope - 搜尋範圍管理
/// (對標 Legado SearchScope.kt)
///
/// 支援三種模式：
/// - 全部書源 (scope == '')
/// - 書源分組 (scope == 'group1,group2,...')
/// - 單一書源 (scope == 'sourceName::sourceUrl')
class SearchScope {
  String _scope;

  static const String _prefKey = 'search_scope';

  SearchScope([this._scope = '']);

  factory SearchScope.fromSource(BookSource source) {
    final name = source.bookSourceName.replaceAll(':', '');
    return SearchScope('$name::${source.bookSourceUrl}');
  }

  factory SearchScope.fromGroups(List<String> groups) {
    return SearchScope(groups.join(','));
  }

  @override
  String toString() => _scope;

  /// 是否為單一書源模式
  bool get isSource => _scope.contains('::');

  /// 是否為全部書源
  bool get isAll => _scope.isEmpty;

  /// 顯示名稱
  String get display {
    if (_scope.contains('::')) {
      return _scope.substring(0, _scope.indexOf('::'));
    }
    if (_scope.isEmpty) {
      return '全部書源';
    }
    return _scope;
  }

  /// 顯示名稱列表
  List<String> get displayNames {
    if (_scope.contains('::')) {
      return [_scope.substring(0, _scope.indexOf('::'))];
    }
    if (_scope.isEmpty) return [];
    return _scope.split(',').where((s) => s.isNotEmpty).toList();
  }

  /// 更新為全部
  void updateAll() {
    _scope = '';
    save();
  }

  /// 移除某個分組
  void removeGroup(String group) {
    if (isSource) {
      _scope = '';
    } else {
      final groups = _scope.split(',').where((s) => s != group).toList();
      _scope = groups.join(',');
    }
    save();
  }

  /// 一次讀幾個完整書源。
  static const int _readSize = 24;

  /// 照書源管理的先後（[BookSourceDao.getAllPart]）；範圍只從裡面篩，不再重排。
  static Future<List<BookSource>> _searchable(BookSourceDao dao) =>
      readFull(dao, wanted: (part) => part.isSearchEnabledByRuntime);

  /// 照書源管理的先後讀出 [wanted] 的完整書源。
  ///
  /// 完整的書源帶著整份規則，幾百個一次解析會讓畫面停住好幾格（按下搜尋時
  /// 正在收鍵盤、換成結果）：先讀不含規則的那幾欄挑出要哪些，再分批讀。
  static Future<List<BookSource>> readFull(
    BookSourceDao dao, {
    required bool Function(BookSource part) wanted,
  }) async {
    final urls = [
      for (final part in await dao.getAllPart())
        if (wanted(part)) part.bookSourceUrl,
    ];
    return [
      for (var start = 0; start < urls.length; start += _readSize)
        // 讀的途中被改掉的（停用、標了失效）以讀到的為準。
        for (final source in await dao.getByUrls(
          urls.skip(start).take(_readSize),
        ))
          if (wanted(source)) source,
    ];
  }

  /// 取得搜尋範圍內的書源列表 (對標 getBookSourceParts)
  Future<List<BookSource>> getBookSources() async {
    final dao = getIt<BookSourceDao>();

    if (_scope.isEmpty) {
      // 全部啟用書源
      return _searchable(dao);
    }

    if (_scope.contains('::')) {
      // 單一書源：同 Legado，使用者指定了就用它，不看啟用與校驗標記
      // （停用的、被標搜尋失效的也能試它修好了沒）；夜讀打不開的類型
      // 照樣不搜。書源不在了退回全部。
      final url = _scope.substring(_scope.indexOf('::') + 2);
      final source = await dao.getByUrl(url);
      if (source != null && source.isOpenableSource) {
        return [source];
      }
      _scope = '';
      return _searchable(dao);
    }

    // 分組模式
    final groups = _scope.split(',').where((s) => s.isNotEmpty).toList();
    final allEnabled = await _searchable(dao);
    final found = <String>{};
    final result = <BookSource>[];
    for (final source in allEnabled) {
      final matched = splitSourceGroups(source.bookSourceGroup)
          .where(groups.contains)
          .toList();
      if (matched.isEmpty) continue;
      found.addAll(matched);
      result.add(source);
    }

    // 若分組內已無可用書源，退回全部
    if (result.isEmpty) {
      _scope = '';
      return allEnabled;
    }

    // 清理無效分組
    final validGroups = groups.where(found.contains).toList();
    if (validGroups.length != groups.length) {
      _scope = validGroups.join(',');
      unawaited(save());
    }

    return result;
  }

  /// 寫入偏好設定；使用者在範圍面板選定的範圍由 SearchProvider 呼叫。
  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKey, _scope);
  }

  /// 上次選定的範圍。偏好設定開 App 時已經讀好，搜尋頁推入的第一幀就照它畫。
  static SearchScope fromPrefs(SharedPreferences prefs) =>
      SearchScope(prefs.getString(_prefKey) ?? '');
}
