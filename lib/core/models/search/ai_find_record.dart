import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../json_read.dart';
import 'search_book.dart';

/// 一本書與 AI 寫的理由：[book] 是找到它的那張書卡（點了照它的書源進
/// 書籍詳情），[reason] 是推薦理由，或差一點的書差在哪、像在哪。
typedef AiFindPick = ({SearchBook book, String reason});

/// 一次找書怎麼結束的。
enum AiFindOutcome {
  /// AI 交出了推薦（可能是零本）。
  found,

  /// 使用者按了結束（含暫停中按結束）。
  stopped,

  /// 沒找完：輪數用完、卡住、失控，或服務出了錯。
  unfinished;

  static AiFindOutcome parse(Object? name) =>
      values.asNameMap()[name] ?? unfinished;
}

/// 一次 AI 找書留下的報告（ADR 0060）：搜尋頁「過去的找書」的一列，點了
/// 看那次的結果與 AI 的說明。一次一筆，進備份與同步（新的贏、刪除也同步）。
///
/// [id] 是開始找書時配的，兩台不會撞號；[depth] 是深度的名稱
/// （`AiFindDepth.name`），[createdAt] 是開始的時刻（毫秒）。
class AiFindRecord {
  AiFindRecord({
    required this.id,
    required this.description,
    required this.depth,
    required this.createdAt,
    required this.outcome,
    this.failure = '',
    this.summary = '',
    List<AiFindPick> picks = const [],
    List<AiFindPick> passed = const [],
    this.rounds = 0,
    this.tokens = 0,
  }) : _books = (picks: picks, passed: passed),
       _unread = null;

  final String id;
  final String description;
  final String depth;
  final int createdAt;
  final AiFindOutcome outcome;

  /// 沒找完時的原因；找完是空字串。
  final String failure;

  /// AI 交出時寫的說明。
  final String summary;
  List<AiFindPick> get picks => _read().picks;

  /// 差一點的書：和描述有共同點、只差一個條件沒推薦；理由寫差在哪、像在哪。
  List<AiFindPick> get passed => _read().passed;

  ({List<AiFindPick> picks, List<AiFindPick> passed})? _books;

  /// 從資料表讀出、還沒有人看過書單的那份文字（[AiFindRecord.row]）。
  String? _unread;

  /// 書單第一次有人讀才解析：搜尋頁的清單只用描述，幾十筆一起解析會佔住主
  /// 執行緒好幾格。
  ({List<AiFindPick> picks, List<AiFindPick> passed}) _read() {
    if (_books case final books?) return books;
    final list = _decodeList(_unread!);
    _unread = null;
    return _books = (
      picks: _picksIn(list, 'book', skipBroken: true),
      passed: _picksIn(list, 'passed', skipBroken: true),
    );
  }

  @visibleForTesting
  bool get booksRead => _books != null;

  final int rounds;
  final int tokens;

  /// 資料表的 `picks` 欄：推薦與排除的書卡加理由都放在同一個陣列。
  ///
  /// 排除的書寫成 `{'passed': 書卡, 'reason': 理由}`，刻意不含 `book` 鍵：
  /// 舊版只認有 `book` 的元素，會跳過它們，不會把排除的書誤讀成推薦。沒有
  /// 排除的書時字串和以前完全一樣。
  String get picksJson => jsonEncode([
    for (final pick in picks)
      {'book': pick.book.toFindRecord(), 'reason': pick.reason},
    for (final pick in passed)
      {'passed': pick.book.toFindRecord(), 'reason': pick.reason},
  ]);

  /// 陣列裡的書：推薦有 `book` 鍵，資料表 `picks` 欄裡的排除有 `passed` 鍵。
  ///
  /// [skipBroken]：書卡的欄位格式不對時只略過那一本。資料表的書單到打開報告、
  /// 備份或同步時才解析，不能在那時才丟例外。
  static List<AiFindPick> _picksIn(
    Object? json,
    String bookKey, {
    bool skipBroken = false,
  }) {
    final list = switch (json) {
      final String text => _decodeList(text),
      final List<dynamic> list => list,
      _ => const <dynamic>[],
    };
    final picks = <AiFindPick>[];
    for (final item in list) {
      if (item is! Map) continue;
      final book = item[bookKey];
      final reason = item['reason'];
      if (book is! Map || reason is! String) continue;
      try {
        picks.add((
          book: SearchBook.fromFindRecord(Map<String, dynamic>.from(book)),
          reason: reason,
        ));
      } catch (_) {
        if (!skipBroken) rethrow;
      }
    }
    return picks;
  }

  static List<dynamic> _decodeList(String text) {
    try {
      return switch (jsonDecode(text)) {
        final List<dynamic> list => list,
        _ => const [],
      };
    } on FormatException {
      return const [];
    }
  }

  /// 資料表一列（`@UseRowClass`）：推薦與排除都存成 [picksJson] 那份文字。
  AiFindRecord.row({
    required this.id,
    required this.description,
    required this.depth,
    required this.createdAt,
    required this.outcome,
    required this.failure,
    required this.summary,
    required String picksJson,
    required this.rounds,
    required this.tokens,
  }) : _unread = picksJson;

  factory AiFindRecord.fromJson(Map<String, dynamic> json) => AiFindRecord(
    id: readJsonString(json['id']) ?? '',
    description: readJsonString(json['description']) ?? '',
    depth: readJsonString(json['depth']) ?? '',
    createdAt: readJsonInt(json['createdAt'], fallback: 0),
    outcome: AiFindOutcome.parse(json['outcome']),
    failure: readJsonString(json['failure']) ?? '',
    summary: readJsonString(json['summary']) ?? '',
    picks: _picksIn(json['picks'], 'book'),
    // 備份與同步的 passed 和 picks 一樣每本寫 book 與理由；舊版沒有這個鍵。
    passed: _picksIn(json['passed'], 'book'),
    rounds: readJsonInt(json['rounds'], fallback: 0),
    tokens: readJsonInt(json['tokens'], fallback: 0),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'description': description,
    'depth': depth,
    'createdAt': createdAt,
    'outcome': outcome.name,
    'failure': failure,
    'summary': summary,
    'picks': [
      for (final pick in picks)
        {'book': pick.book.toFindRecord(), 'reason': pick.reason},
    ],
    // 只在有排除的書時輸出：舊版的指紋與紀錄維持原樣。
    if (passed.isNotEmpty)
      'passed': [
        for (final pick in passed)
          {'book': pick.book.toFindRecord(), 'reason': pick.reason},
      ],
    'rounds': rounds,
    'tokens': tokens,
  };
}
