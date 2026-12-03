import 'package:drift/drift.dart';

import '../../models/book/book_group.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';

part 'book_group_dao.g.dart';

@DriftAccessor(tables: [BookGroups])
class BookGroupDao extends DatabaseAccessor<AppDatabase>
    with _$BookGroupDaoMixin {
  BookGroupDao(super.db);

  Future<List<BookGroup>> getAll() {
    return (select(bookGroups)..orderBy([
          (t) => OrderingTerm(expression: t.order),
          // 同一個順序的（舊備份、Legado 匯入）照識別碼、再照編號排，每次
          // 打開都一樣；識別碼在兩台之間也一樣，之後同步時順序對得上。
          (t) => OrderingTerm(expression: t.syncId),
          (t) => OrderingTerm(expression: t.groupId),
        ]))
        .get();
  }

  Stream<List<BookGroup>> watchAll() => select(bookGroups).watch();

  Future<BookGroup?> getById(int groupId) => (select(
    bookGroups,
  )..where((t) => t.groupId.equals(groupId))).getSingleOrNull();

  /// 還原分組時用：這個識別碼是不是已經被另一個分組佔著（同一個 [groupId]
  /// 自己的不算）。
  Future<bool> syncIdUsedByOther(String syncId, int groupId) async {
    final row =
        await (select(bookGroups)
              ..where(
                (t) =>
                    t.syncId.equals(syncId) & t.groupId.equals(groupId).not(),
              )
              ..limit(1))
            .getSingleOrNull();
    return row != null;
  }

  Future<void> upsert(BookGroup group) =>
      into(bookGroups)
          .insertOnConflictUpdate(BookGroupToInsertable(group).toInsertable());

  /// 只改名稱：整筆 upsert 會把記憶體裡的舊資料蓋回資料庫，重新命名不該
  /// 動到識別碼這類別的欄位。
  Future<void> rename(int groupId, String name) {
    return (update(bookGroups)..where((t) => t.groupId.equals(groupId))).write(
      BookGroupsCompanion(groupName: Value(name)),
    );
  }

  /// 只改順序：同步時照另一台記的原樣寫，不重編其他分組。
  Future<void> setOrder(int groupId, int order) {
    return (update(bookGroups)..where((t) => t.groupId.equals(groupId))).write(
      BookGroupsCompanion(order: Value(order)),
    );
  }

  /// 只改識別碼：第一次同步時本機的分組改用雲端那組的識別碼。
  Future<void> setSyncId(int groupId, String syncId) {
    return (update(bookGroups)..where((t) => t.groupId.equals(groupId))).write(
      BookGroupsCompanion(syncId: Value(syncId)),
    );
  }

  /// 下一個沒人用的分組位元（Legado 一個分組佔一個位元，一本書可以同時在
  /// 好幾組）。使用者分組用完回 null。
  Future<int?> nextGroupId() async {
    final rows = await getAll();
    var used = 0;
    for (final group in rows) {
      if (BookGroup.isUserGroupId(group.groupId)) used |= group.groupId;
    }
    // 64 個位元都能用，最高位那一組的編號是負數（同 Legado）。
    for (var bit = 0; bit < 64; bit++) {
      final id = 1 << bit;
      if ((id & used) == 0) return id;
    }
    return null;
  }

  /// 刪分組：分組歸屬從書上拿掉，書本身留著（同 Legado）。
  Future<void> deleteGroup(int id) {
    return transaction(() async {
      await (delete(bookGroups)..where((t) => t.groupId.equals(id))).go();
      await attachedDatabase.bookDao.removeGroupFromBooks(id);
    });
  }

  Future<void> updateOrder(List<BookGroup> groups) {
    return transaction(() async {
      for (var i = 0; i < groups.length; i++) {
        await (update(bookGroups)
              ..where((t) => t.groupId.equals(groups[i].groupId)))
            .write(BookGroupsCompanion(order: Value(i)));
      }
    });
  }
}
