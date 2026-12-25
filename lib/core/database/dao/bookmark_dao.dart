import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../models/reading/bookmark.dart';
import '../../models/book/book_chapter.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';
import 'saved_place.dart';

part 'bookmark_dao.g.dart';

@DriftAccessor(tables: [Bookmarks])
class BookmarkDao extends DatabaseAccessor<AppDatabase>
    with _$BookmarkDaoMixin {
  BookmarkDao(super.db);

  Future<List<Bookmark>> getAll() => select(bookmarks).get();

  /// 所有書籤，新加的在前（「我的」的書籤清單）。
  Stream<List<Bookmark>> watchAll() =>
      (select(bookmarks)..orderBy([(t) => OrderingTerm.desc(t.id)])).watch();

  /// 一本書（書名加作者）的書籤，照在書裡的先後排。
  Stream<List<Bookmark>> watchByBook(String bookName, String bookAuthor) =>
      (select(bookmarks)
            ..where(
              (t) =>
                  t.bookName.equals(bookName) & t.bookAuthor.equals(bookAuthor),
            )
            ..orderBy([
              (t) => OrderingTerm.asc(t.chapterIndex),
              (t) => OrderingTerm.asc(t.charOffset),
            ]))
          .watch();

  /// 新增一個書籤，傳回存進去的那筆。編號是建立時間的毫秒乘 1000 再加
  /// 隨機的三位數（[newId]）。
  Future<Bookmark> add(Bookmark bookmark) => transaction(() async {
    final saved = bookmark.copyWith(
      id: await nextId(db, bookmarks, bookmarks.id),
    );
    await into(bookmarks).insert(saved.toInsertable());
    return saved;
  });

  static final math.Random _random = math.Random();

  /// 新書籤的編號：兩台各自新增的不能撞號，同步拿它當身分（ADR 0042）。
  /// 只用毫秒時，兩台同一毫秒新增、或一台時鐘曾經偏快（編號比現在大，
  /// 兩台都接在同一個最大編號後面）就會撞號，雲端那筆蓋掉這台的；加上
  /// 隨機的三位數，要同一毫秒又抽到同一個數才會撞。比這台已有的最大編號
  /// 小時接在後面，同樣隔一段隨機的距離。標註也用這個配法。
  static int newId(int nowMillis, int largest, math.Random random) {
    final candidate = nowMillis * 1000 + random.nextInt(1000);
    return candidate > largest ? candidate : largest + 1 + random.nextInt(1000);
  }

  /// [table] 下一筆的編號（[newId]），接在最大的 [id] 後面配。
  static Future<int> nextId(
    AppDatabase db,
    TableInfo<Table, Object?> table,
    GeneratedColumn<int> id,
  ) async {
    final maxId = id.max();
    final largest =
        await (db.selectOnly(
          table,
        )..addColumns([maxId])).map((row) => row.read(maxId)).getSingle() ??
        0;
    return newId(DateTime.now().millisecondsSinceEpoch, largest, _random);
  }

  Future<void> upsertAll(List<Bookmark> items) => batch(
    (b) => b.insertAllOnConflictUpdate(
      bookmarks,
      items.map((item) => item.toInsertable()).toList(),
    ),
  );

  Future<void> deleteByIds(Iterable<int> ids) =>
      (delete(bookmarks)..where((t) => t.id.isIn(ids))).go();

  /// 讀者修改書籍資訊：書籤只換書的身分，不更動編號、位置或錨點。
  Future<void> renameBook({
    required String fromName,
    required String fromAuthor,
    required String toName,
    required String toAuthor,
  }) async {
    if (fromName == toName && fromAuthor == toAuthor) return;
    await (update(bookmarks)..where(
          (t) => t.bookName.equals(fromName) & t.bookAuthor.equals(fromAuthor),
        ))
        .write(
          BookmarksCompanion(
            bookName: Value(toName),
            bookAuthor: Value(toAuthor),
          ),
        );
  }

  /// 這本書（書名加作者）的目錄要翻過來（反轉目錄）：還沒記方向的書籤
  /// 記成翻之前的方向 [reversed]，序號不動，之後照記下的方向數
  /// （`chapterIndexByTitle`，ADR 0085）。已經記了的不動：同名同作者好幾個
  /// 書源共用的書籤，翻哪一本、翻幾本都只記一次。
  Future<void> recordTocDirection({
    required String bookName,
    required String bookAuthor,
    required bool reversed,
  }) =>
      (update(bookmarks)..where(
            (t) =>
                t.bookName.equals(bookName) &
                t.bookAuthor.equals(bookAuthor) &
                t.tocReversed.isNull(),
          ))
          .write(BookmarksCompanion(tocReversed: Value(reversed)));

  /// 一本書換了書源：書籤跟著搬到新書源那本（書名、作者照新書源的寫法），
  /// 每個書籤對到新目錄裡的同一章（同換源時的閱讀進度：先找同名的章，再照
  /// 章號與比例估），記下新書的目錄方向 [toReversed]（[fromReversed] 是舊書
  /// 的）。章內第幾個字照舊，跳回時由閱讀器照錨點的前後原文在新的正文裡
  /// 找回同一句。
  Future<void> moveToSource({
    required String fromName,
    required String fromAuthor,
    required String toName,
    required String toAuthor,
    required int oldTotalCount,
    required bool fromReversed,
    required bool toReversed,
    required List<BookChapter> chapters,
  }) async {
    final items =
        await (select(bookmarks)..where(
              (t) =>
                  t.bookName.equals(fromName) & t.bookAuthor.equals(fromAuthor),
            ))
            .get();
    final moved = moveSavedPlaces(
      items,
      placeOf: (item) => (
        bookName: item.bookName,
        bookAuthor: item.bookAuthor,
        chapterIndex: item.chapterIndex,
        chapterTitle: item.chapterTitle,
        tocReversed: item.tocReversed,
      ),
      withPlace: (item, place) => item.copyWith(
        bookName: place.bookName,
        bookAuthor: place.bookAuthor,
        chapterIndex: place.chapterIndex,
        chapterTitle: place.chapterTitle,
        tocReversed: place.tocReversed,
      ),
      toName: toName,
      toAuthor: toAuthor,
      oldTotalCount: oldTotalCount,
      fromReversed: fromReversed,
      toReversed: toReversed,
      chapters: chapters,
    );
    if (moved.isNotEmpty) await upsertAll(moved);
  }
}
