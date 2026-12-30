import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor;

/// 記下讀書源的每一次查詢：帶著規則的一次讀了幾個、總共讀了幾次。
class SourceReadSpy extends QueryInterceptor {
  /// 每次帶著規則的讀取讀回幾個書源。
  final List<int> fullReads = [];

  /// 第幾次帶著規則的讀取（從 1 起算）送出前要做的事：中途改資料庫、按取消。
  Future<void> Function(int nth)? beforeFullRead;
  int _sent = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (!statement.contains('book_sources')) {
      return super.runSelect(executor, statement, args);
    }
    final hook = beforeFullRead;
    if (hook != null && statement.contains('SELECT *')) await hook(++_sent);
    final rows = await super.runSelect(executor, statement, args);
    if (rows.isNotEmpty && rows.first.containsKey('ruleSearch')) {
      fullReads.add(rows.length);
    }
    return rows;
  }
}
