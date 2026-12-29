import 'package:drift/drift.dart';

import '../../models/book/book_chapter.dart';
import '../../models/reading/highlight.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';
import 'bookmark_dao.dart';
import 'saved_place.dart';

part 'highlight_dao.g.dart';

/// 標註的資料表。和書籤同一套（ADR 0042、0044）：跟著書名加作者、編號
/// 用 [BookmarkDao.newId] 的配法、換源時跟著搬。
@DriftAccessor(tables: [Highlights])
class HighlightDao extends DatabaseAccessor<AppDatabase>
    with _$HighlightDaoMixin {
  HighlightDao(super.db);

  Future<List<Highlight>> getAll() => select(highlights).get();

  /// 所有標註，新畫的在前（「我的 → 書籤與標註」）。
  Stream<List<Highlight>> watchAll() =>
      (select(highlights)..orderBy([(t) => OrderingTerm.desc(t.id)])).watch();

  /// 一本書（書名加作者）的標註，照在書裡的先後排。
  Stream<List<Highlight>> watchByBook(String bookName, String bookAuthor) =>
      (select(highlights)
            ..where(
              (t) =>
                  t.bookName.equals(bookName) & t.bookAuthor.equals(bookAuthor),
            )
            ..orderBy([
              (t) => OrderingTerm.asc(t.chapterIndex),
              (t) => OrderingTerm.asc(t.charOffset),
            ]))
          .watch();

  /// 最近畫的一個標註；新標註沿用它的顏色與樣子。
  Future<Highlight?> latest() =>
      (select(highlights)
            ..orderBy([(t) => OrderingTerm.desc(t.id)])
            ..limit(1))
          .getSingleOrNull();

  /// 新增一個標註，傳回存進去的那筆（編號照 [BookmarkDao.newId] 配）。
  Future<Highlight> add(Highlight highlight) => transaction(() async {
    final saved = highlight.copyWith(
      id: await BookmarkDao.nextId(db, highlights, highlights.id),
    );
    await into(highlights).insert(saved.toInsertable());
    return saved;
  });

  Future<void> upsertAll(List<Highlight> items) => batch(
    (b) => b.insertAllOnConflictUpdate(
      highlights,
      items.map((item) => item.toInsertable()).toList(),
    ),
  );

  /// 只改仍存在的原標註。重試編輯不能重建已刪除的列，也不覆寫換源後
  /// 重新定位的章節與原文。
  Future<bool> updateMark(Highlight mark) async {
    final count =
        await (update(highlights)..where(
              (t) =>
                  t.id.equals(mark.id) &
                  t.bookName.equals(mark.bookName) &
                  t.bookAuthor.equals(mark.bookAuthor) &
                  t.quote.equals(mark.quote),
            ))
            .write(
              HighlightsCompanion(
                note: Value(mark.note),
                color: Value(mark.color),
                style: Value(mark.style),
              ),
            );
    return count == 1;
  }

  Future<void> deleteByIds(Iterable<int> ids) =>
      (delete(highlights)..where((t) => t.id.isIn(ids))).go();

  /// 讀者修改書籍資訊：標註只換書的身分，保留文字、顏色、備忘與位置。
  Future<void> renameBook({
    required String fromName,
    required String fromAuthor,
    required String toName,
    required String toAuthor,
  }) async {
    if (fromName == toName && fromAuthor == toAuthor) return;
    await (update(highlights)..where(
          (t) => t.bookName.equals(fromName) & t.bookAuthor.equals(fromAuthor),
        ))
        .write(
          HighlightsCompanion(
            bookName: Value(toName),
            bookAuthor: Value(toAuthor),
          ),
        );
  }

  /// 這本書的目錄要翻過來：還沒記方向的標註記成翻之前的方向（同
  /// [BookmarkDao.recordTocDirection]）。
  Future<void> recordTocDirection({
    required String bookName,
    required String bookAuthor,
    required bool reversed,
  }) =>
      (update(highlights)..where(
            (t) =>
                t.bookName.equals(bookName) &
                t.bookAuthor.equals(bookAuthor) &
                t.tocReversed.isNull(),
          ))
          .write(HighlightsCompanion(tocReversed: Value(reversed)));

  /// 一本書換了書源：標註跟著搬到新書源那本，每個對到新目錄裡的同一章
  /// （同 [BookmarkDao.moveToSource]）。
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
        await (select(highlights)..where(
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
