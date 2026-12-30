import 'dart:math' as math;

import 'package:drift/drift.dart';

/// 一次存很多筆（匯入、還原、同步）。
extension SlicedUpsert on DatabaseConnectionUser {
  /// 一段幾筆。
  static const int sliceSize = 32;

  /// 有同一筆就蓋掉，全部成功才算數。每一筆的指令在畫面的執行緒上組，幾百筆
  /// 一口氣組完會佔掉好幾幀，所以分段組，段與段之間讓畫面先更新。
  Future<void> upsertInSlices<T extends Table, D, S>(
    TableInfo<T, D> table,
    List<S> items,
    Insertable<D> Function(S item) toRow,
  ) {
    Future<void> write(int start) => batch(
      (b) => b.insertAllOnConflictUpdate(table, [
        for (final item in items.sublist(
          start,
          math.min(start + sliceSize, items.length),
        ))
          toRow(item),
      ]),
    );
    if (items.length <= sliceSize) return write(0);
    return transaction(() async {
      for (var start = 0; start < items.length; start += sliceSize) {
        await write(start);
      }
    });
  }
}
