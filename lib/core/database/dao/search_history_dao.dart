import 'package:drift/drift.dart';

import '../tables/app_tables.dart';
import '../app_database.dart';

part 'search_history_dao.g.dart';

@DriftAccessor(tables: [SearchHistoryTable])
class SearchHistoryDao extends DatabaseAccessor<AppDatabase>
    with _$SearchHistoryDaoMixin {
  SearchHistoryDao(super.db);

  /// 清除 beforeTime 之前的舊搜尋紀錄
  Future<void> clearOld(int beforeTime) {
    return (delete(
      searchHistoryTable,
    )..where((t) => t.searchTime.isSmallerThanValue(beforeTime))).go();
  }
}
