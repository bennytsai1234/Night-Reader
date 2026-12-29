import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/shelf_group_sync.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';

import '../../support/app_harness.dart';
import 'controlled_book_dao.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ControlledBookDao dao;
  late BookshelfProvider shelf;

  Book book(int n) => Book(
    bookUrl: 'b$n',
    origin: 'https://source.example',
    name: '卷$n',
    author: '甲',
    order: n - 1,
    durChapterTime: 100 - n,
    totalChapterNum: 10,
    group: n.isEven ? 1 : 0,
    isInBookshelf: true,
  );

  setUp(() async {
    await setUpApp();
    db = getIt<AppDatabase>();
    dao = ControlledBookDao(db);
    await getIt.unregister<BookDao>();
    getIt.registerSingleton<BookDao>(dao);
    await dao.upsertAll([for (var i = 1; i <= 5; i++) book(i)]);
    shelf = BookshelfProvider(
      keepBookDownloaded: (_, {hasNewChapters = false}) async {},
    );
    await shelf.loaded;
  });
  tearDown(() => shelf.dispose());

  String urls(List<Book> books) => books.map((b) => b.bookUrl).join(' ');
  Future<String> saved() async => urls(
    (await db.bookDao.getInBookshelf())
      ..sort((a, b) => a.order.compareTo(b.order)),
  );
  Future<void> expectOrder(String expected) async {
    expect(await saved(), expected);
    expect(urls(shelf.books), expected);
  }

  const move = ReorderMove('b3', next: 'b2', previous: 'b1');

  test('拖動自訂順序，另一次已經排好的順序要保留', () async {
    await shelf.setSortMode(BookshelfSortMode.custom);
    await dao.updateOrders({'b4': 4, 'b5': 3});
    await shelf.moveBook(move);
    await expectOrder('b1 b3 b2 b5 b4');
  });

  test('進度同步已寫入，畫面還沒收到時以新的最近閱讀順序為底', () async {
    final sync = ProgressSync(bookDao: db.bookDao, chapterDao: db.chapterDao);
    final remote = book(5)
      ..progressTime = 500
      ..charOffset = 100;
    final held = dao.hold(full: true);
    final applied = await sync.apply({
      ProgressSync.keyOf(remote): ProgressSync.recordOf(remote),
    });
    expect(applied, isNotEmpty);
    await held.reading;
    final moved = shelf.moveBook(move);
    held.release();
    await moved;
    await shelf.loaded;
    await expectOrder('b5 b1 b3 b2 b4');
    expect((await db.bookDao.getByUrl('b5'))!.charOffset, 100);
  });

  for (final mode in [
    BookshelfSortMode.addedTime,
    BookshelfSortMode.updateTime,
    BookshelfSortMode.bookName,
    BookshelfSortMode.author,
  ]) {
    test('拖動時依最新排序欄位重排（$mode）', () async {
      await shelf.setSortMode(mode);
      await dao.upsert(
        book(5)
          ..syncTime = 1000
          ..lastCheckTime = 1000
          ..name = 'A'
          ..author = 'A',
      );
      await shelf.moveBook(move);
      await expectOrder('b5 b1 b3 b2 b4');
    });
  }

  test('拖動中加入、移出書，下一本不在了仍能接在前一本後面', () async {
    await dao.upsert(book(6)..durChapterTime = 222);
    await dao.updateInBookshelf('b2', false);
    await shelf.moveBook(const ReorderMove('b5', next: 'b2', previous: 'b1'));
    await expectOrder('b6 b1 b5 b3 b4');
    expect((await dao.getByUrl('b2'))!.order, 1);
  });

  for (final change in ['移出', '同址重加', '兩個鄰居都離開']) {
    test('拖動時$change，不套用舊的順序', () async {
      switch (change) {
        case '移出':
          await dao.updateInBookshelf('b3', false);
        case '同址重加':
          await dao.deleteByUrl('b3');
          await dao.upsert(book(3));
        case '兩個鄰居都離開':
          await dao.updateInBookshelf('b1', false);
          await dao.updateInBookshelf('b2', false);
      }
      await shelf.moveBook(move);
      for (final b in await dao.getAll()) {
        expect(
          b.order,
          int.parse(b.bookUrl.substring(1)) - 1,
          reason: b.bookUrl,
        );
      }
      expect(shelf.sortMode, BookshelfSortMode.recentRead);
      expect(urls(shelf.books), urls(await dao.getInBookshelf()));
    });
  }

  test('只看分組時拖動，保留分組外最新的先後', () async {
    await db.bookGroupDao.upsert(
      BookGroup(groupId: 1, groupName: '偶數', syncId: 's1'),
    );
    await shelf.setSortMode(BookshelfSortMode.custom);
    shelf.setGroupFilter(1);
    expect(urls(shelf.shownBooks), 'b2 b4');
    await dao.updateOrders({'b5': 0, 'b1': 4});
    await shelf.moveBook(const ReorderMove('b4', next: 'b2'));
    await expectOrder('b5 b4 b2 b3 b1');
    expect(urls(shelf.shownBooks), 'b4 b2');
  });

  test('連續放下兩次，兩次移動都保留，舊的復原不能蓋過後一次', () async {
    final before = shelf.arrangement;
    final first = shelf.moveBook(move);
    final second = shelf.moveBook(const ReorderMove('b5', next: 'b1'));
    expect(urls(shelf.books), 'b5 b1 b3 b2 b4');
    await Future.wait([first, second]);
    await expectOrder('b5 b1 b3 b2 b4');
    await shelf.restoreArrangement(before);
    await expectOrder('b5 b1 b3 b2 b4');
  });

  test('復原遇到另一筆順序修改，不寫回整份舊清單', () async {
    final before = shelf.arrangement;
    await shelf.moveBook(move);
    await dao.updateOrders({'b4': 4, 'b5': 3});
    await shelf.restoreArrangement(before);
    await expectOrder('b1 b3 b2 b5 b4');
  });

  test('復原回到這次落筆前的自訂順序，不是畫面手上的舊順序', () async {
    final before = shelf.arrangement;
    await dao.updateOrders({'b4': 4, 'b5': 3});
    await shelf.moveBook(move);
    await shelf.restoreArrangement(before);
    expect(await saved(), 'b1 b2 b3 b5 b4');
    expect(shelf.sortMode, BookshelfSortMode.recentRead);
    expect(urls(shelf.books), 'b1 b2 b3 b4 b5');
  });

  test('復原前同址重加，即使序號全相同也不改新書的順序', () async {
    final before = shelf.arrangement;
    await shelf.moveBook(move);
    final current = (await dao.getByUrl('b3'))!;
    await dao.deleteByUrl('b3');
    await dao.upsert(current);
    await shelf.restoreArrangement(before);
    expect(shelf.sortMode, BookshelfSortMode.custom);
    await expectOrder('b1 b3 b2 b4 b5');
  });

  test('分組裡拖動時移出這一組，不帶動已經在組外的書', () async {
    await db.bookGroupDao.upsert(
      BookGroup(groupId: 1, groupName: '偶數', syncId: 's1'),
    );
    await shelf.loadBooks();
    shelf.setGroupFilter(1);
    await dao.setBookGroups(['b4'], 0);
    await shelf.moveBook(const ReorderMove('b4', next: 'b2'));
    expect(shelf.sortMode, BookshelfSortMode.recentRead);
    await expectOrder('b1 b2 b3 b4 b5');
    expect(urls(shelf.shownBooks), 'b2');
  });

  test('放手馬上復原，等這次寫完再還原', () async {
    final before = shelf.arrangement;
    final saved = shelf.moveBook(move);
    final restored = shelf.restoreArrangement(before);
    await Future.wait([saved, restored]);
    expect(shelf.sortMode, BookshelfSortMode.recentRead);
    await expectOrder('b1 b2 b3 b4 b5');
  });

  test('寫到一半失敗，整批順序與排序方式都回到原本的', () async {
    await db.customStatement("""
      CREATE TEMP TRIGGER reject_order BEFORE UPDATE OF "order" ON books
      WHEN NEW.bookUrl = 'b3' BEGIN SELECT RAISE(ABORT, 'write failed'); END
    """);
    await expectLater(shelf.moveBook(move), throwsA(anything));
    expect(shelf.sortMode, BookshelfSortMode.recentRead);
    await expectOrder('b1 b2 b3 b4 b5');
  });

  group('分組調整', () {
    BookGroup group(int id, int rank) =>
        BookGroup(groupId: id, syncId: 's$id', groupName: '組$id', order: rank);
    setUp(() async {
      for (final (position, id) in [1, 2, 4, 8, 16].indexed) {
        await db.bookGroupDao.upsert(group(id, position));
      }
      await shelf.loadBooks();
    });

    Future<void> expectGroups(List<int> expected) async {
      expect((await db.bookGroupDao.getAll()).map((g) => g.groupId), expected);
      expect(shelf.groups.map((g) => g.groupId), expected);
    }

    const move = ReorderMove(4, next: 2, previous: 1);

    test('同步先改了另外兩組，放手後不調回去', () async {
      final sync = ShelfGroupSync(books: db.bookDao, groups: db.bookGroupDao);
      final held = dao.hold(full: true);
      await sync.apply({
        'g:s8': ShelfGroupSync.groupRecordOf(group(8, 4)),
        'g:s16': ShelfGroupSync.groupRecordOf(group(16, 3)),
      });
      await held.reading;
      final moved = shelf.reorderGroup(move);
      held.release();
      await moved;
      await shelf.loaded;
      await expectGroups([1, 4, 2, 16, 8]);
    });

    test('分組已被刪掉，不移動剛好沿用同一編號的新分組', () async {
      await db.bookGroupDao.deleteGroup(4);
      await db.bookGroupDao.upsert(group(4, 2)..syncId = 'replacement');
      await shelf.reorderGroup(move);
      await expectGroups([1, 2, 4, 8, 16]);
      expect(shelf.groups[2].syncId, 'replacement');
    });

    test('鄰居編號被新組沿用，接在另一個仍在的鄰居後面', () async {
      await db.bookGroupDao.deleteGroup(2);
      await db.bookGroupDao.upsert(group(2, 6)..syncId = 'replacement');
      await shelf.reorderGroup(move);
      await expectGroups([1, 4, 8, 16, 2]);
      expect(shelf.groups.last.syncId, 'replacement');
    });

    test('同一批分組只寫移動後序號不同的兩組', () async {
      Future<int> total() async =>
          (await db.customSelect('SELECT total_changes() AS n').getSingle())
              .read<int>('n');
      final before = await total();
      await shelf.reorderGroup(move);
      expect(await total() - before, 2);
      await expectGroups([1, 4, 2, 8, 16]);
    });

    test('分組的上移也保留別處剛存的順序', () async {
      await db.bookGroupDao.setOrder(8, 4);
      await db.bookGroupDao.setOrder(16, 3);
      await shelf.moveGroup(shelf.groups[2], -1);
      await expectGroups([1, 4, 2, 16, 8]);
    });
  });
}
