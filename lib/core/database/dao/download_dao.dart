import 'package:drift/drift.dart';

import '../../models/download_task.dart';
import '../../models/source/book_source_logic.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';

part 'download_dao.g.dart';

@DriftAccessor(tables: [DownloadTasks])
class DownloadDao extends DatabaseAccessor<AppDatabase>
    with _$DownloadDaoMixin {
  DownloadDao(super.db);

  /// 依佇列順序；同順序（舊版留下的 0）時照加入時間。
  Future<List<DownloadTask>> getAll() async {
    // 一次讀完主列和追加的選取。即使裝置只能讀取，也能取回完整佇列。
    final rows = await customSelect(
      '''
      SELECT d.*, r.position, r.start_url, r.end_url, r.total
      FROM download_tasks d LEFT JOIN download_ranges r ON r.book_url = d.bookUrl
      ORDER BY d.sortOrder, d.addTime, d.rowid, r.position
    ''',
      readsFrom: {downloadTasks},
    ).get();
    final byBook = <String, DownloadTask>{};
    for (final row in rows) {
      final task = byBook.putIfAbsent(
        row.read<String>('bookUrl'),
        () => downloadTasks.map(row.data),
      );
      if (row.readNullable<int>('position') == null) continue;
      task.pendingRanges.add((
        fromUrl: row.readNullable<String>('start_url'),
        toUrl: row.readNullable<String>('end_url'),
        totalCount: row.read<int>('total'),
      ));
    }
    return byBook.values.toList();
  }

  /// 佇列裡每本書的類別；書已經不在的不列。
  Future<Map<String, BookSourceKind>> kindsOfTasks() async {
    final books = attachedDatabase.books;
    final query = selectOnly(downloadTasks).join([
      innerJoin(
        books,
        books.bookUrl.equalsExp(downloadTasks.bookUrl),
        useColumns: false,
      ),
    ])..addColumns([books.bookUrl, books.type]);
    return {
      for (final row in await query.get())
        row.read(books.bookUrl)!: BookSourceKind.ofBookType(
          row.read(books.type) ?? 0,
        ),
    };
  }

  /// 把整個佇列的順序寫回：清單中的位置就是 sortOrder，只寫位置變了的。
  Future<void> saveOrder(List<String> bookUrls) => transaction(() async {
    final query = selectOnly(downloadTasks)
      ..addColumns([downloadTasks.bookUrl, downloadTasks.sortOrder]);
    final before = {
      for (final row in await query.get())
        row.read(downloadTasks.bookUrl)!: row.read(downloadTasks.sortOrder)!,
    };
    await batch((updates) {
      for (final (index, url) in bookUrls.indexed) {
        if ((before[url] ?? index) == index) continue;
        updates.update(
          downloadTasks,
          DownloadTasksCompanion(sortOrder: Value(index)),
          where: (task) => task.bookUrl.equals(url),
        );
      }
    });
  });

  /// 還原、復原刪除或替換任務，都一起換掉主任務與還沒執行的選取。
  Future<void> upsert(DownloadTask task) => transaction(() async {
    await into(downloadTasks)
        .insertOnConflictUpdate(DownloadTaskToInsertable(task).toInsertable());
    await _clearRanges(task.bookUrl);
    if (task.pendingRanges.isEmpty) return;
    await batch((b) {
      for (final (i, range) in task.pendingRanges.indexed) {
        b.customStatement(
          'INSERT INTO download_ranges(book_url,position,start_url,end_url,total) VALUES (?, ?, ?, ?, ?)',
          [task.bookUrl, i, range.fromUrl, range.toUrl, range.totalCount],
        );
      }
    });
  });

  /// 追加只寫一段，不會把仍在下載的計數和暫停狀態寫回舊值。任務已移除
  /// 或被換掉就不能再掛上去。
  Future<bool> appendRange(DownloadTask task, DownloadRange range) async {
    final count = await customUpdate(
      '''
      INSERT INTO download_ranges(book_url,position,start_url,end_url,total)
      SELECT bookUrl, COALESCE((
        SELECT MAX(position) + 1 FROM download_ranges WHERE book_url = d.bookUrl
      ), 0), ?, ?, ? FROM download_tasks d
      WHERE bookUrl = ? AND startChapterUrl IS ? AND endChapterUrl IS ?
    ''',
      variables: [
        Variable<String>(range.fromUrl),
        Variable<String>(range.toUrl),
        Variable.withInt(range.totalCount),
        Variable.withString(task.bookUrl),
        Variable<String>(task.startChapterUrl),
        Variable<String>(task.endChapterUrl),
      ],
    );
    return count == 1;
  }

  /// 只取出第一個待下載範圍。其餘選取和畫面剛調過的順序都留在原處。
  /// 若任務已被刪除或替換，回滾這次交接，不能從舊任務把它重新建立。
  Future<DownloadTask> advance(DownloadTask previous) => transaction(() async {
    final next = previous.nextRange();
    final count = await customUpdate(
      '''
      DELETE FROM download_ranges WHERE book_url = ?
        AND position = (SELECT MIN(position) FROM download_ranges WHERE book_url = ?)
        AND start_url IS ? AND end_url IS ?
    ''',
      variables: [
        Variable.withString(next.bookUrl),
        Variable.withString(next.bookUrl),
        Variable<String>(next.startChapterUrl),
        Variable<String>(next.endChapterUrl),
      ],
    );
    if (count != 1) throw StateError('下載範圍已變更');
    final updated =
        await (update(downloadTasks)..where(
              (t) =>
                  t.bookUrl.equals(previous.bookUrl) &
                  t.startChapterUrl.equalsNullable(previous.startChapterUrl) &
                  t.endChapterUrl.equalsNullable(previous.endChapterUrl),
            ))
            .write(
              DownloadTasksCompanion(
                startChapterUrl: Value(next.startChapterUrl),
                endChapterUrl: Value(next.endChapterUrl),
                totalCount: Value(next.totalCount),
                status: Value(next.status),
                currentChapterIndex: const Value(0),
                successCount: const Value(0),
                errorCount: const Value(0),
                lastUpdateTime: Value(next.lastUpdateTime),
                lastErrorReason: const Value(null),
                lastErrorMessage: const Value(null),
                lastErrorChapterIndex: const Value(null),
              ),
            );
    if (updated != 1) throw StateError('下載任務已變更');
    return next;
  });

  Future<void> _clearRanges(String url) =>
      customStatement('DELETE FROM download_ranges WHERE book_url = ?', [url]);

  Future<void> deleteByUrl(String bookUrl) => transaction(() async {
    await _clearRanges(bookUrl);
    await (delete(downloadTasks)..where((t) => t.bookUrl.equals(bookUrl))).go();
  });

  /// 只回傳這次真的刪掉的完成紀錄。同一本已排下一段時不會一起刪掉。
  Future<Set<String>> deleteCompleted(Iterable<String> bookUrls) async {
    final deleted =
        await (delete(downloadTasks)..where(
              (t) =>
                  t.bookUrl.isIn(bookUrls) &
                  t.status.equals(DownloadTask.statusCompleted) &
                  t.errorCount.equals(0) &
                  const CustomExpression<bool>(
                    'NOT EXISTS (SELECT 1 FROM download_ranges WHERE book_url = download_tasks.bookUrl)',
                  ),
            ))
            .goAndReturn();
    return {for (final task in deleted) task.bookUrl};
  }

  /// 只寫有給的欄位。給 [failureOf] 時也寫回它當下的失敗類型、訊息與章節
  /// （記錄失敗或清掉失敗之後）。
  Future<void> updateProgress(
    String bookUrl, {
    int? status,
    int? currentChapterIndex,
    int? successCount,
    int? errorCount,
    int? totalCount,
    DownloadTask? failureOf,
  }) async {
    await (update(
      downloadTasks,
    )..where((t) => t.bookUrl.equals(bookUrl))).write(
      DownloadTasksCompanion(
        status: status != null ? Value(status) : const Value.absent(),
        currentChapterIndex: currentChapterIndex != null
            ? Value(currentChapterIndex)
            : const Value.absent(),
        successCount: successCount != null
            ? Value(successCount)
            : const Value.absent(),
        errorCount: errorCount != null
            ? Value(errorCount)
            : const Value.absent(),
        totalCount: totalCount != null
            ? Value(totalCount)
            : const Value.absent(),
        lastErrorReason: failureOf != null
            ? Value(failureOf.lastErrorReason)
            : const Value.absent(),
        lastErrorMessage: failureOf != null
            ? Value(failureOf.lastErrorMessage)
            : const Value.absent(),
        lastErrorChapterIndex: failureOf != null
            ? Value(failureOf.lastErrorChapterIndex)
            : const Value.absent(),
        lastUpdateTime: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }
}
