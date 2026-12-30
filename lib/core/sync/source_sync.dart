import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:night_reader/core/ai_repair/ai_repair_prompt.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sync_kind.dart';
import 'sync_records.dart';

/// 書源的同步：一個書源一筆，用書源網址對上（ADR 0039）。
///
/// 書源改了網址是同一個書源換了身分：這台以前的網址記在 [SourceMoves]，
/// 跟著新網址那筆送上去（`movedFrom`）；另一台套用時，舊網址記著的書、
/// 正文與登入資料照編輯書源時的同一套搬過去，不是新增一個、刪掉一個。
/// 重複書源併進一個（ADR 0062）也記在這裡：另一台已經有留下的那一個時，
/// 照合併的那一套把併掉的書源與它們的書併過去。
class SourceSync extends SyncKind {
  SourceSync({
    BookSourceDao? dao,
    BookDao? bookDao,
    SharedPreferences? prefs,
    Future<void> Function(BookSource source, String previousUrl)? move,
    Future<List<String>> Function(List<String> from, String into)? merge,
  }) : _dao = dao ?? getIt<BookSourceDao>(),
       _bookDao = bookDao ?? getIt<BookDao>(),
       _moves = SourceMoves(prefs ?? getIt<SharedPreferences>()),
       _move = move ?? _saveEdited,
       _merge = merge ?? BookSourceService().mergeSources;

  final BookSourceDao _dao;
  final BookDao _bookDao;
  final SourceMoves _moves;
  final Future<void> Function(BookSource source, String previousUrl) _move;
  final Future<List<String>> Function(List<String> from, String into) _merge;

  static Future<void> _saveEdited(BookSource source, String previousUrl) =>
      BookSourceService().saveEditedSource(source, previousUrl: previousUrl);

  /// 這台自己量出來或自己記的：回應時間與換源排序的權重照這台的網路變。
  /// 更新時間（規則這一版的時間）記在套用的這台：規則從另一台改過來、或是
  /// 這台新加的，記成套用的時候（[apply]）。不同步，套用時其餘照這台的。
  static const Set<String> _localFields = {
    'respondTime',
    'weight',
    'lastUpdateTime',
  };

  static const String kind = 'sources';

  /// 套用了另一台的書源（新增、修改、刪除），或從外面的連結、檔案匯入書源時
  /// 加一：把書源清單讀進記憶體的頁面（書源管理）聽它重讀。沒有實際改到這台
  /// 的書源時不加。
  static final ValueNotifier<int> applied = ValueNotifier(0);

  @override
  String get name => kind;

  static SyncRecord recordOf(BookSource source, {List<String>? movedFrom}) {
    // 繞一次 JSON：規則物件換成一般的 Map，指紋才穩定。
    final json = jsonDecode(jsonEncode(source.toJson())) as Map<String, dynamic>
      ..remove('bookSourceUrl')
      ..removeWhere((key, _) => _localFields.contains(key));
    if (movedFrom != null && movedFrom.isNotEmpty) {
      json['movedFrom'] = movedFrom;
    }
    return SyncRecord(time: 0, data: json);
  }

  @override
  Future<Map<String, SyncRecord>> local() async {
    final moves = _moves.read();
    return {
      for (final source in await _dao.getAll())
        if (source.bookSourceUrl.isNotEmpty)
          source.bookSourceUrl: recordOf(
            source,
            movedFrom: moves[source.bookSourceUrl],
          ),
    };
  }

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async {
    final deleted = [
      for (final entry in remote.entries)
        if (entry.value.deleted) entry.key,
    ];
    final before = await _byUrl();
    final upserts = <BookSource>[];
    final merges = <String, List<String>>{};
    final applied = <String, SyncRecord>{};
    var changed = deleted.any(before.containsKey);
    for (final MapEntry(:key, value: record) in remote.entries) {
      if (record.deleted) continue;
      final existing = before[key];
      final source = BookSource.fromJson({
        ...record.data,
        'bookSourceUrl': key,
        if (existing != null) ...{
          'respondTime': existing.respondTime,
          'weight': existing.weight,
          'lastUpdateTime': existing.lastUpdateTime,
        },
      });
      // 同步來的是另一台夜讀的書源，不照名稱補判類型（ADR 0051）：那台校驗
      // 或手動改過的類型照送。名稱空白的不收；類型夜讀不支援的照匯入停用，
      // 加上同一個分組。
      if (source.bookSourceName.trim().isEmpty) continue;
      if (source.sourceKind == BookSourceKind.unsupported) {
        source
          ..enabled = false
          ..enabledExplore = false
          ..addGroup(nonNovelSourceGroupTag);
      }
      if (existing == null || rulesChanged(existing, source)) {
        source.lastUpdateTime = DateTime.now().millisecondsSinceEpoch;
      }
      final movedFrom = [
        for (final url in record.data['movedFrom'] as List? ?? const [])
          if (url is String && url != key) url,
      ];
      final previous = existing == null
          ? await _previousUrl(movedFrom, before)
          : null;
      if (previous != null) {
        await _move(source, previous);
        changed = true;
      } else {
        upserts.add(source);
      }
      // 這台記的和另一台記的取聯集：各自併過不同的書源時，兩邊的歷史都留著，
      // 送回去之後兩台一樣。
      final history = {...?_moves.read()[key], ...movedFrom}.toList()
        ..remove(key);
      if (history.isNotEmpty) await _moves.set(key, history);
      // 另一台把重複書源併進這一個（ADR 0062）：搬家只搬一個以前的網址，
      // 其他這台還有、或還有書記著的，等這一個寫進去之後照合併併過來，書
      // 才不會留在刪掉的書源上。
      final others = <String>[];
      for (final url in movedFrom) {
        if (url == previous) continue;
        if (await _knows(url, before)) others.add(url);
      }
      if (others.isNotEmpty) merges[key] = others;
      // 這次寫進去的樣子，不重讀：寫完才又被編輯的，下次同步比得出來。
      applied[key] = recordOf(source, movedFrom: history);
    }
    if (upserts.isNotEmpty) await _dao.upsertAll(upserts);
    for (final MapEntry(key: into, value: from) in merges.entries) {
      if ((await _merge(from, into)).isEmpty) continue;
      changed = true;
      // 併過來的分組與搬家紀錄（合併記的是兩台的聯集）都在這一筆裡。
      final merged = await _dao.getByUrl(into);
      if (merged != null) {
        applied[into] = recordOf(merged, movedFrom: _moves.read()[into]);
      }
    }
    if (deleted.isNotEmpty) await _dao.deleteByUrls(deleted);
    for (final url in deleted) {
      applied[url] = const SyncRecord(time: 0, data: {}, deleted: true);
    }
    if (upserts.isNotEmpty || changed) SourceSync.applied.value++;
    return applied;
  }

  /// 這台還記著 [url]：有那個書源，或有書記著它。
  Future<bool> _knows(String url, Map<String, BookSource> sources) async =>
      sources.containsKey(url) ||
      (await _bookDao.bookUrlsFromOrigin(url)).isNotEmpty;

  /// 書源以前的網址裡，這台還記著的那個。
  Future<String?> _previousUrl(
    List<String> movedFrom,
    Map<String, BookSource> sources,
  ) async {
    for (final url in movedFrom.reversed) {
      if (await _knows(url, sources)) return url;
    }
    return null;
  }

  Future<Map<String, BookSource>> _byUrl() async => {
    for (final source in await _dao.getAll()) source.bookSourceUrl: source,
  };
}

/// 書源改過網址的紀錄：現在的網址 → 以前用過的網址（舊的在前）。編輯書源
/// 改網址時記下（`BookSourceService.saveEditedSource`），同步時跟著送給別台。
class SourceMoves {
  SourceMoves(this._prefs);

  static const String _key = 'sync.source_moves';

  final SharedPreferences _prefs;

  Map<String, List<String>> read() {
    final raw = _prefs.getString(_key);
    if (raw == null) return {};
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return {};
      return {
        for (final MapEntry(:key, :value) in json.entries)
          if (value is List) '$key': [for (final url in value) '$url'],
      };
    } on FormatException {
      return {};
    }
  }

  /// [from] 改成 [to]：[from] 以前的網址也一起記到 [to] 底下；[to] 原本記的
  /// 照留（幾個書源併成一個時，每個都記在 [to] 底下）。
  Future<void> record({required String from, required String to}) {
    final moves = read();
    final history = [...?moves[to], ...?moves.remove(from), from]..remove(to);
    return _write(moves..[to] = history.toSet().toList());
  }

  /// 照另一台記的換成同一份，兩台送上去的內容才一樣。
  Future<void> set(String url, List<String> movedFrom) =>
      _write(read()..[url] = movedFrom);

  Future<void> _write(Map<String, List<String>> moves) =>
      _prefs.setString(_key, jsonEncode(moves));
}
