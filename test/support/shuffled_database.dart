import 'dart:math';

import 'package:drift/drift.dart';

/// 每次讀寫資料庫做完後隨機停一下才交回結果，讓同時進行的幾件事輪流插隊。
///
/// 只停在做完之後：資料庫照送出的順序排隊，送出前就停會讓後送的先做，造出
/// 實際不會發生的順序（交易等一個更早送出的查詢，就會互等到卡死）。
class ShuffledDatabase extends QueryInterceptor {
  ShuffledDatabase(this.random, {this.pauseAfterCommit = true});

  Random random;

  /// 交易寫好之後也停。測「寫好就馬上通知」的要關掉：手機上資料庫的回覆照
  /// 順序送到，寫好的那一方一定先通知，別人才查得到寫好的結果。
  final bool pauseAfterCommit;

  /// 準備資料、檢查結果時關掉。
  bool on = false;

  Future<void> pause() async {
    if (on && random.nextBool()) {
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(4)));
    }
  }

  Future<T> _then<T>(Future<T> done) async {
    final result = await done;
    await pause();
    return result;
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) =>
      pauseAfterCommit ? _then(inner.send()) : inner.send();

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) => _then(executor.runBatched(statements));

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _then(executor.runInsert(statement, args));

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _then(executor.runDelete(statement, args));

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _then(executor.runUpdate(statement, args));

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _then(executor.runSelect(statement, args));
}
