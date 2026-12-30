import 'package:drift/drift.dart';

/// 一次存很多筆（匯入、還原、同步）。
extension SlicedUpsert on DatabaseConnectionUser {
  /// 一段幾筆。
  static const int sliceSize = 32;

  /// 組好 [items] 的寫入指令，有同一筆就蓋掉；傳回的交給 `batch` 一次寫進去。
  ///
  /// 指令在畫面的執行緒上組，幾百筆一口氣組完會佔掉好幾幀，所以分段組，段與段
  /// 之間讓畫面先更新。要在開交易之前組好：交易一開就占住寫入（`BEGIN
  /// IMMEDIATE`），在裡面等畫面的話，筆數一多，另一條連線（網路 isolate）會等到
  /// 逾時。
  Future<void Function(Batch batch)> prepareUpserts<T extends Table, D, S>(
    TableInfo<T, D> table,
    List<S> items,
    Insertable<D> Function(S item) toRow,
  ) async {
    final insert = into(table);
    final rows = <GenerationContext>[];
    for (final (i, item) in items.indexed) {
      if (i > 0 && i % sliceSize == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      final row = toRow(item);
      rows.add(
        insert.createContext(
          row,
          InsertMode.insert,
          onConflict: DoUpdate((_) => row),
        ),
      );
    }
    return (batch) {
      for (final (i, row) in rows.indexed) {
        batch.customStatement(row.sql, row.boundVariables, [
          if (i == 0) TableUpdate.onTable(table, kind: UpdateKind.insert),
        ]);
      }
    };
  }

  /// 有同一筆就蓋掉，全部成功才算數。
  Future<void> upsertInSlices<T extends Table, D, S>(
    TableInfo<T, D> table,
    List<S> items,
    Insertable<D> Function(S item) toRow,
  ) async => batch(await prepareUpserts(table, items, toRow));
}
