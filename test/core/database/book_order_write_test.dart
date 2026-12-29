import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';

void main() {
  late AppDatabase db;
  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.bookDao.upsertAll([
      for (var i = 0; i < 100; i++)
        Book(bookUrl: 'b$i', name: '書$i', order: i, isInBookshelf: i != 99),
    ]);
  });
  tearDown(() => db.close());

  Future<int> writtenBy(Future<void> Function() action) async {
    Future<int> total() async =>
        (await db.customSelect('SELECT total_changes() AS n').getSingle())
            .read<int>('n');
    final before = await total();
    await action();
    return await total() - before;
  }

  Future<Map<String, int>> orders() async => {
    for (final book in await db.bookDao.getAll()) book.bookUrl: book.order,
  };

  test('只寫順序真的變了的書', () async {
    final swapped = {for (var i = 0; i < 99; i++) 'b$i': i, 'b5': 6, 'b6': 5};
    expect(await writtenBy(() => db.bookDao.updateOrders(swapped)), 2);
    expect(await orders(), {...swapped, 'b99': 99});
    expect(await writtenBy(() => db.bookDao.updateOrders(swapped)), 0);
    expect(await writtenBy(() => db.bookDao.updateOrders({})), 0);
  });

  test('舊排序清單有已移出的書也不再改它', () async {
    expect(await writtenBy(() => db.bookDao.updateOrders({'b99': 1})), 0);
    expect((await orders())['b99'], 99);
  });

  test('另開的連線沒有暫存版本表，仍能讀書架與單本', () async {
    await db.close();
    db = AppDatabase.separateConnection(':memory:');
    await db.bookDao.upsert(
      Book(bookUrl: 'x', name: '新書', isInBookshelf: true),
    );
    expect((await db.bookDao.getInBookshelf()).single.bookUrl, 'x');
    expect((await db.bookDao.getByUrl('x'))!.name, '新書');
  });

  test('整份反過來排也對；清單外的書與其他欄位不動', () async {
    final reversed = {for (var i = 0; i < 99; i++) 'b$i': 98 - i};
    // 排好之後才寫進去：畫面手上的清單還沒有這本，也還不知道 b3 的新章節。
    await db.bookDao.upsert(
      Book(bookUrl: 'new', name: '剛加入', isInBookshelf: true),
    );
    await db.bookDao.upsert(
      Book(
        bookUrl: 'b3',
        name: '書3',
        order: 3,
        isInBookshelf: true,
        totalChapterNum: 133,
      ),
    );
    await db.bookDao.updateOrders({...reversed, '已經移除': 7});
    expect(await orders(), {...reversed, 'b99': 99, 'new': 0});
    expect((await db.bookDao.getByUrl('b3'))!.totalChapterNum, 133);
    expect(await db.bookDao.getByUrl('已經移除'), isNull);
  });
}
