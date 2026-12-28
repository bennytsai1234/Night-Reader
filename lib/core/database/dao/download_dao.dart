import 'package:drift/drift.dart';

import '../../models/download_task.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';

part 'download_dao.g.dart';

@DriftAccessor(tables: [DownloadTasks])
class DownloadDao extends DatabaseAccessor<AppDatabase>
    with _$DownloadDaoMixin {
  DownloadDao(super.db);

  /// 依佇列順序；同順序（舊版留下的 0）時照加入時間。
  Future<List<DownloadTask>> getAll() {
    return (select(downloadTasks)..orderBy([
          (t) => OrderingTerm.asc(t.sortOrder),
          (t) => OrderingTerm.asc(t.lastUpdateTime),
        ]))
        .get();
  }

  /// 把整個佇列的順序寫回：清單中的位置就是 sortOrder。
  Future<void> saveOrder(List<String> bookUrls) {
    return transaction(() async {
      for (var i = 0; i < bookUrls.length; i++) {
        await (update(downloadTasks)
              ..where((t) => t.bookUrl.equals(bookUrls[i])))
            .write(DownloadTasksCompanion(sortOrder: Value(i)));
      }
    });
  }

  Future<void> upsert(DownloadTask task) => into(downloadTasks)
      .insertOnConflictUpdate(DownloadTaskToInsertable(task).toInsertable());

  Future<void> deleteByUrl(String bookUrl) =>
      (delete(downloadTasks)..where((t) => t.bookUrl.equals(bookUrl))).go();

  /// 只回傳這次真的刪掉的完成紀錄。同一本已排下一段時不會一起刪掉。
  Future<Set<String>> deleteCompleted(Iterable<String> bookUrls) async {
    final deleted =
        await (delete(downloadTasks)..where(
              (t) =>
                  t.bookUrl.isIn(bookUrls) &
                  t.status.equals(DownloadTask.statusCompleted) &
                  t.errorCount.equals(0),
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
  }) {
    return (update(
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
