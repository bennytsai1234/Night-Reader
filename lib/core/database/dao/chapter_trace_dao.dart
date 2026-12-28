import 'package:drift/drift.dart';

import '../../models/reading/chapter_trace.dart';
import '../../models/reading/return_place.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';

part 'chapter_trace_dao.g.dart';

/// 看過、聽過的地方與跳走前的位置（讀過的地圖，ADR 0105）。
@DriftAccessor(tables: [ChapterTraces, ReturnPlaces])
class ChapterTraceDao extends DatabaseAccessor<AppDatabase>
    with _$ChapterTraceDaoMixin {
  ChapterTraceDao(super.db);

  Future<List<ChapterTrace>> getAll() => select(chapterTraces).get();

  /// 一本書的紀錄，不含每一段的指紋（[ChapterTrace.paragraphs] 是空的）：
  /// 打開地圖要讀整本，指紋佔大半。
  Future<List<ChapterTrace>> getByBook(
    String bookName,
    String bookAuthor,
  ) async {
    final rows = await customSelect(
      "SELECT *, '' AS paragraphs FROM ("
      'SELECT bookName, bookAuthor, chapterUrl, textId, chapterTitle, '
      'chapterIndex, textLength, seen, heard, before, updatedAt '
      'FROM chapter_traces WHERE bookName = ? AND bookAuthor = ?)',
      variables: [Variable(bookName), Variable(bookAuthor)],
      readsFrom: {chapterTraces},
    ).get();
    return [for (final row in rows) chapterTraces.map(row.data)];
  }

  /// [trace] 那一筆每一段的指紋。
  Future<String> paragraphsOf(ChapterTrace trace) async {
    final query = selectOnly(chapterTraces)
      ..addColumns([chapterTraces.paragraphs])
      ..where(_isRow(chapterTraces, trace));
    return (await query.getSingleOrNull())?.read(chapterTraces.paragraphs) ??
        '';
  }

  static Expression<bool> _isRow($ChapterTracesTable t, ChapterTrace trace) =>
      t.bookName.equals(trace.bookName) &
      t.bookAuthor.equals(trace.bookAuthor) &
      t.chapterUrl.equals(trace.chapterUrl) &
      t.textId.equals(trace.textId);

  /// 寫入 [changed]（整筆換掉），拿掉 [gone]。
  Future<void> save(
    Iterable<ChapterTrace> changed, {
    Iterable<ChapterTrace> gone = const [],
  }) => batch((b) {
    for (final trace in gone) {
      b.deleteWhere(chapterTraces, (t) => _isRow(t, trace));
    }
    b.insertAllOnConflictUpdate(chapterTraces, [
      for (final trace in changed) trace.toInsertable(),
    ]);
  });

  /// 還原備份：同一章同一份正文已經有紀錄時兩邊讀過的都留著。
  Future<void> mergeAll(Iterable<ChapterTrace> traces) => transaction(() async {
    final merged = <ChapterTrace>[];
    for (final trace in traces) {
      final existing = await (select(
        chapterTraces,
      )..where((t) => _isRow(t, trace))).getSingleOrNull();
      merged.add(existing == null ? trace : existing.merge(trace));
    }
    await save(merged);
  });

  /// 重刷一本書：這一遍看過的併進「以前看過」，這一遍從頭開始。
  Future<void> startOver(String bookName, String bookAuthor) =>
      transaction(() async {
        final rows =
            await (select(chapterTraces)..where(
                  (t) =>
                      t.bookName.equals(bookName) &
                      t.bookAuthor.equals(bookAuthor) &
                      t.seen.equals('').not(),
                ))
                .get();
        await save(rows.map((trace) => trace.startOver()));
      });

  /// 讀者修改書籍資訊：紀錄與原處改掛到新身分。新身分已經有紀錄時合起來，
  /// 原處留新身分的。
  Future<void> renameBook({
    required String fromName,
    required String fromAuthor,
    required String toName,
    required String toAuthor,
  }) async {
    if (fromName == toName && fromAuthor == toAuthor) return;
    await transaction(() async {
      final rows =
          await (select(chapterTraces)..where(
                (t) =>
                    t.bookName.equals(fromName) &
                    t.bookAuthor.equals(fromAuthor),
              ))
              .get();
      if (rows.isNotEmpty) {
        await mergeAll([
          for (final trace in rows)
            trace.copyWith(bookName: toName, bookAuthor: toAuthor),
        ]);
        await save(const [], gone: rows);
      }
      final place = await returnPlaceOf(fromName, fromAuthor);
      if (place == null) return;
      await clearReturnPlace(fromName, fromAuthor);
      if (await returnPlaceOf(toName, toAuthor) != null) return;
      await setReturnPlace(
        ReturnPlace(
          bookName: toName,
          bookAuthor: toAuthor,
          chapterUrl: place.chapterUrl,
          chapterTitle: place.chapterTitle,
          chapterIndex: place.chapterIndex,
          charOffset: place.charOffset,
          anchor: place.anchor,
        ),
      );
    });
  }

  Future<ReturnPlace?> returnPlaceOf(String bookName, String bookAuthor) =>
      (select(returnPlaces)..where(
            (t) =>
                t.bookName.equals(bookName) & t.bookAuthor.equals(bookAuthor),
          ))
          .getSingleOrNull();

  Future<void> setReturnPlace(ReturnPlace place) =>
      into(returnPlaces).insertOnConflictUpdate(place.toInsertable());

  Future<void> clearReturnPlace(String bookName, String bookAuthor) =>
      (delete(returnPlaces)..where(
            (t) =>
                t.bookName.equals(bookName) & t.bookAuthor.equals(bookAuthor),
          ))
          .go();
}
