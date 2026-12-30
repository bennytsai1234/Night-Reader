import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart';

/// 一次存很多筆（匯入、還原、同步）。
extension SlicedUpsert on DatabaseConnectionUser {
  /// 一段組幾筆。
  static const int sliceSize = 32;

  /// 組好的一次交幾筆給資料庫。
  static const int handOverSize = 300;

  /// 組好 [items] 的寫入指令，有同一筆就蓋掉；傳回的在交易裡呼叫，寫進去。
  ///
  /// 指令在畫面的執行緒上組，幾百筆一口氣組完會佔掉好幾幀，所以分段組，段與段
  /// 之間讓畫面先更新。要在開交易之前組好：交易一開就占住寫入（`BEGIN
  /// IMMEDIATE`），在裡面組的話，筆數一多，另一條連線（網路 isolate）會等到逾時。
  ///
  /// 交給資料庫也在畫面的執行緒上，幾千筆一次交要停好幾幀，所以分批。資料庫寫
  /// 這一批的時候先把下一批交過去，它不必空等畫面。
  Future<Future<void> Function()> prepareUpserts<T extends Table, D, S>(
    TableInfo<T, D> table,
    List<S> items,
    Insertable<D> Function(S item) toRow,
  ) async {
    final insert = into(table);
    final rows = <({String sql, List<Object?> args})>[];
    for (final (i, item) in items.indexed) {
      if (i > 0 && i % sliceSize == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      final row = toRow(item);
      final made = insert.createContext(
        row,
        InsertMode.insert,
        onConflict: DoUpdate((_) => row),
      );
      // 每一筆的指令通常一樣，共用同一份字：不留幾千份，交出去時也不必逐份比對。
      final sql = rows.isNotEmpty && rows.last.sql == made.sql
          ? rows.last.sql
          : made.sql;
      rows.add((sql: sql, args: made.boundVariables));
    }

    Future<AsyncError?> handOver(int start) => batch((batch) {
      final end = math.min(start + handOverSize, rows.length);
      for (var i = start; i < end; i++) {
        batch.customStatement(rows[i].sql, rows[i].args, [
          if (i == start) TableUpdate.onTable(table, kind: UpdateKind.insert),
        ]);
      }
    }).then((_) => null, onError: AsyncError.new);

    return () async {
      Future<AsyncError?>? before;
      for (var start = 0; start < rows.length; start += handOverSize) {
        // 和上一批之間讓畫面先更新；只有一批時馬上寫，不多等一輪。
        if (start > 0) await Future<void>.delayed(Duration.zero);
        final sent = handOver(start);
        if (await before case final failed?) {
          // 交出去的那一批也等它結束，才讓交易收回。
          await sent;
          Error.throwWithStackTrace(failed.error, failed.stackTrace);
        }
        before = sent;
      }
      if (await before case final failed?) {
        Error.throwWithStackTrace(failed.error, failed.stackTrace);
      }
    };
  }

  /// 有同一筆就蓋掉，全部成功才算數。
  Future<void> upsertInSlices<T extends Table, D, S>(
    TableInfo<T, D> table,
    List<S> items,
    Insertable<D> Function(S item) toRow,
  ) async {
    final write = await prepareUpserts(table, items, toRow);
    await transaction(write);
  }
}
