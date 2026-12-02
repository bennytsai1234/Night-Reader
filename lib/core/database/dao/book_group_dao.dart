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
          // 同一個順序的（舊備份、Legado 匯入）照編號排，每次打開都一樣。
          (t) => OrderingTerm(expression: t.groupId),
        ]))
        .get();
  }

  Stream<List<BookGroup>> watchAll() => select(bookGroups).watch();

  Future<void> upsert(BookGroup group) =>
      into(bookGroups)
          .insertOnConflictUpdate(BookGroupToInsertable(group).toInsertable());

  /// 下一個沒人用的分組位元（Legado 一個分組佔一個位元，一本書可以同時在
  /// 好幾組）。使用者分組用完回 null。
  Future<int?> nextGroupId() async {
    final rows = await getAll();
    var used = 0;
    for (final group in rows) {
      if (group.groupId > 0) used |= group.groupId;
    }
    var id = 1;
    while ((id & used) != 0) {
      id <<= 1;
      // 最高位留給正數；位元用完就不再新增。
      if (id <= 0) return null;
    }
    return id;
  }

  /// 刪分組：分組歸屬從書上拿掉，書本身留著（同 Legado）。
  Future<void> deleteGroup(int id) {
    return transaction(() async {
      await (delete(bookGroups)..where((t) => t.groupId.equals(id))).go();
      await attachedDatabase.bookDao.removeGroupFromBooks(id);
    });
  }

  Future<void> updateOrder(List<BookGroup> groups) async {
    for (var i = 0; i < groups.length; i++) {
      await (update(bookGroups)
            ..where((t) => t.groupId.equals(groups[i].groupId)))
          .write(BookGroupsCompanion(order: Value(i)));
    }
  }
}
