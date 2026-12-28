import 'package:drift/drift.dart';

import '../../models/book/reader_chapter_content.dart';
import '../../models/reading/read_book_print.dart';
import '../../models/source/book_source.dart';
import '../app_database.dart';
import '../tables/app_tables.dart';

part 'read_book_print_dao.g.dart';

/// 讀過的小說的開頭指紋（ADR 0103）。和書架上的書分開存，移出書架、清除
/// 下載與清除快取都不動它。
@DriftAccessor(tables: [ReadBookPrints])
class ReadBookPrintDao extends DatabaseAccessor<AppDatabase>
    with _$ReadBookPrintDaoMixin {
  ReadBookPrintDao(super.db);

  Future<List<ReadBookPrint>> getAll() => select(readBookPrints).get();

  /// 先在資料庫篩選，不為已記過、沒讀滿時間或沒有下載的書載入正文與指紋。
  Future<List<String>> unrecordedOnShelf(Duration minimum) async {
    final rows = await customSelect(
      '''
      SELECT b.bookUrl, b.type FROM books b
      WHERE b.isInBookshelf = 1 AND b.durChapterTime > 0
        AND NOT EXISTS (
          SELECT 1 FROM read_book_prints p
          WHERE p.bookName = b.name AND p.bookAuthor = coalesce(b.author, '')
            AND length(p.print) > 0
        )
        AND EXISTS (
          SELECT 1 FROM read_records r
          WHERE r.bookName = b.name AND r.readTime >= ?
        )
        AND EXISTS (
          SELECT 1 FROM reader_chapter_contents c
          WHERE c.origin = coalesce(b.origin, '') AND c.bookUrl = b.bookUrl
            AND c.status = ?
        )
      ORDER BY b.durChapterTime DESC
      ''',
      variables: [
        Variable.withInt(minimum.inSeconds),
        Variable.withInt(ReaderChapterContentStatus.ready.code),
      ],
    ).get();
    return [
      for (final row in rows)
        if (BookSourceKind.ofBookType(row.read<int>('type')) ==
            BookSourceKind.novel)
          row.read<String>('bookUrl'),
    ];
  }

  Future<ReadBookPrint?> get(String bookName, String bookAuthor) =>
      (select(readBookPrints)..where(
            (t) =>
                t.bookName.equals(bookName) & t.bookAuthor.equals(bookAuthor),
          ))
          .getSingleOrNull();

  /// 存 [entry]；這本書已經有一筆時合成一筆（[ReadBookPrint.mergedWith]）。
  Future<void> merge(ReadBookPrint entry) => transaction(() async {
    final stored = await get(entry.bookName, entry.bookAuthor);
    await into(readBookPrints).insertOnConflictUpdate(
      (stored?.mergedWith(entry) ?? entry).toInsertable(),
    );
  });

  /// 讀者按了「知道了」：這本書不再提醒。
  Future<void> acknowledge(String bookName, String bookAuthor) => merge(
    ReadBookPrint(
      bookName: bookName,
      bookAuthor: bookAuthor,
      acknowledged: true,
    ),
  );

  /// 書改了名或作者：指紋跟著換，不把自己當成另一本。
  Future<void> renameBook({
    required String fromName,
    required String fromAuthor,
    required String toName,
    required String toAuthor,
  }) async {
    if (fromName == toName && fromAuthor == toAuthor) return;
    await transaction(() async {
      final stored = await get(fromName, fromAuthor);
      if (stored == null) return;
      await (delete(readBookPrints)..where(
            (t) =>
                t.bookName.equals(fromName) & t.bookAuthor.equals(fromAuthor),
          ))
          .go();
      await merge(stored.renamed(toName, toAuthor));
    });
  }
}
