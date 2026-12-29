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

  /// 一本書要合併的不超過這麼多章時只查那幾章，更多才整本讀出來。
  static const int _fewChapters = 200;

  /// 還原備份：同一章同一份正文已經有紀錄時兩邊讀過的都留著。一本書只查
  /// 一次，所以要一次給齊，不要一章一章呼叫。
  Future<void> mergeAll(Iterable<ChapterTrace> traces) => transaction(() async {
    final books = <(String, String), List<ChapterTrace>>{};
    for (final trace in traces) {
      (books[(trace.bookName, trace.bookAuthor)] ??= []).add(trace);
    }
    for (final MapEntry(key: (name, author), value: incoming)
        in books.entries) {
      final merged = {
        for (final row in await _rowsOf(
          name,
          author,
          only: incoming.length > _fewChapters ? null : incoming,
        ))
          (row.chapterUrl, row.textId): row,
      };
      final changed = <(String, String)>{};
      for (final trace in incoming) {
        final key = (trace.chapterUrl, trace.textId);
        merged[key] = merged[key]?.merge(trace) ?? trace;
        changed.add(key);
      }
      await save([for (final key in changed) merged[key]!]);
    }
  });

  /// 一本書的整筆紀錄，含每一段的指紋；給了 [only] 時只要那幾章那幾份正文的。
  Future<List<ChapterTrace>> _rowsOf(
    String bookName,
    String bookAuthor, {
    List<ChapterTrace>? only,
  }) {
    final query = select(chapterTraces)
      ..where(
        (t) => only == null
            ? _isBook(t, bookName, bookAuthor)
            : Expression.or([for (final trace in only) _isRow(t, trace)]),
      );
    return query.get();
  }

  static Expression<bool> _isBook(
    $ChapterTracesTable t,
    String bookName,
    String bookAuthor,
  ) => t.bookName.equals(bookName) & t.bookAuthor.equals(bookAuthor);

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
      final taken =
          await (select(chapterTraces)
                ..where((t) => _isBook(t, toName, toAuthor))
                ..limit(1))
              .getSingleOrNull();
      if (taken == null) {
        // 多半是這樣：直接改名，不把整本讀出來再寫回去。
        await (update(
          chapterTraces,
        )..where((t) => _isBook(t, fromName, fromAuthor))).write(
          ChapterTracesCompanion(
            bookName: Value(toName),
            bookAuthor: Value(toAuthor),
          ),
        );
      } else {
        await mergeAll([
          for (final trace in await _rowsOf(fromName, fromAuthor))
            trace.copyWith(bookName: toName, bookAuthor: toAuthor),
        ]);
        await (delete(
          chapterTraces,
        )..where((t) => _isBook(t, fromName, fromAuthor))).go();
      }
      final place = await returnPlaceOf(fromName, fromAuthor);
      if (place == null) return;
      await clearReturnPlace(fromName, fromAuthor);
      if (await returnPlaceOf(toName, toAuthor) != null) return;
      await setReturnPlace(
        place.copyWith(bookName: toName, bookAuthor: toAuthor),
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
