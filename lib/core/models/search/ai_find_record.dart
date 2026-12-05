import 'dart:convert';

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

  static AiFindOutcome parse(Object? name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return unfinished;
  }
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
    this.picks = const [],
    this.passed = const [],
    this.rounds = 0,
    this.tokens = 0,
  });

  final String id;
  final String description;
  final String depth;
  final int createdAt;
  final AiFindOutcome outcome;

  /// 沒找完時的原因；找完是空字串。
  final String failure;

  /// AI 交出時寫的說明。
  final String summary;
  final List<AiFindPick> picks;

  /// 差一點的書：和描述有共同點、只差一個條件沒推薦；理由寫差在哪、像在哪。
  final List<AiFindPick> passed;
  final int rounds;
  final int tokens;

  /// 資料表的 `picks` 欄：推薦與排除的書卡加理由都放在同一個陣列。
  ///
  /// 排除的書寫成 `{'passed': 書卡, 'reason': 理由}`，刻意不含 `book` 鍵：
  /// 舊版的 [picksFrom] 只認有 `book` 的元素，會跳過它們，不會把排除的書
  /// 誤讀成推薦。沒有排除的書時字串和以前完全一樣。
  String get picksJson => jsonEncode([
    for (final pick in picks)
      {'book': pick.book.toJson(), 'reason': pick.reason},
    for (final pick in passed)
      {'passed': pick.book.toJson(), 'reason': pick.reason},
  ]);

  /// 資料表 `picks` 欄裡的推薦（有 `book` 鍵的元素）。
  static List<AiFindPick> picksFrom(Object? json) => _picksIn(json, 'book');

  /// 資料表 `picks` 欄裡的排除（有 `passed` 鍵的元素）。
  static List<AiFindPick> passedFrom(Object? json) => _picksIn(json, 'passed');

  static List<AiFindPick> _picksIn(Object? json, String bookKey) {
    final list = switch (json) {
      final String text when text.isNotEmpty => _decodeList(text),
      final List<dynamic> list => list,
      _ => const <dynamic>[],
    };
    final picks = <AiFindPick>[];
    for (final item in list) {
      if (item is! Map) continue;
      final book = item[bookKey];
      final reason = item['reason'];
      if (book is! Map || reason is! String) continue;
      picks.add((
        book: SearchBook.fromJson(Map<String, dynamic>.from(book)),
        reason: reason,
      ));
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
  factory AiFindRecord.row({
    required String id,
    required String description,
    required String depth,
    required int createdAt,
    required AiFindOutcome outcome,
    required String failure,
    required String summary,
    required String picksJson,
    required int rounds,
    required int tokens,
  }) => AiFindRecord(
    id: id,
    description: description,
    depth: depth,
    createdAt: createdAt,
    outcome: outcome,
    failure: failure,
    summary: summary,
    picks: picksFrom(picksJson),
    passed: passedFrom(picksJson),
    rounds: rounds,
    tokens: tokens,
  );

  factory AiFindRecord.fromJson(Map<String, dynamic> json) => AiFindRecord(
    id: readJsonString(json['id']) ?? '',
    description: readJsonString(json['description']) ?? '',
    depth: readJsonString(json['depth']) ?? '',
    createdAt: readJsonInt(json['createdAt'], fallback: 0),
    outcome: AiFindOutcome.parse(json['outcome']),
    failure: readJsonString(json['failure']) ?? '',
    summary: readJsonString(json['summary']) ?? '',
    picks: picksFrom(json['picks']),
    // 備份與同步的 passed 和 picks 一樣每本寫 book 與理由；舊版沒有這個鍵。
    passed: picksFrom(json['passed']),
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
        {'book': pick.book.toJson(), 'reason': pick.reason},
    ],
    // 只在有排除的書時輸出：舊版的指紋與紀錄維持原樣。
    if (passed.isNotEmpty)
      'passed': [
        for (final pick in passed)
          {'book': pick.book.toJson(), 'reason': pick.reason},
      ],
    'rounds': rounds,
    'tokens': tokens,
  };
}
