import 'package:drift/drift.dart';

import '../../models/reading/read_record.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';

part 'read_record_dao.g.dart';

@DriftAccessor(tables: [ReadRecords, ReadDays])
class ReadRecordDao extends DatabaseAccessor<AppDatabase>
    with _$ReadRecordDaoMixin {
  ReadRecordDao(super.db);

  Future<List<ReadRecord>> getAll() => select(readRecords).get();

  /// 只通知統計有變，留在別的分頁時不用把整份紀錄讀回來。
  Stream<void> watchChanges() => attachedDatabase
      .tableUpdates(TableUpdateQuery.onAllTables([readRecords, readDays]))
      .map((_) {});

  Future<void> upsert(ReadRecord record) {
    return into(readRecords).insertOnConflictUpdate(
      ReadRecordsCompanion(
        id: record.id > 0 ? Value(record.id) : const Value.absent(),
        bookName: Value(record.bookName),
        deviceId: Value(record.deviceId),
        readTime: Value(record.readTime),
        lastRead: Value(record.lastRead),
      ),
    );
  }

  Future<ReadRecord?> getByBookName(String bookName) {
    return (select(
      readRecords,
    )..where((t) => t.bookName.equals(bookName))).getSingleOrNull();
  }

  /// 記下從 [startedAt] 讀到 [stoppedAt]：累計加上這段秒數，跨過午夜的
  /// 部分分記到各自那一天。
  Future<void> recordReadActivity({
    required String bookName,
    required DateTime startedAt,
    required DateTime stoppedAt,
    String deviceId = '',
  }) {
    return transaction(() async {
      await _addToTotal(
        bookName: bookName,
        seconds: stoppedAt.difference(startedAt).inSeconds,
        lastRead: stoppedAt.millisecondsSinceEpoch,
        deviceId: deviceId,
      );
      for (final MapEntry(key: day, value: seconds) in secondsByDay(
        startedAt,
        stoppedAt,
      ).entries) {
        await _addToDay(bookName, day, seconds);
      }
    });
  }

  /// 裝置當地日期 `yyyy-MM-dd`。
  static String dayKey(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    final year = time.year.toString().padLeft(4, '0');
    return '$year-${two(time.month)}-${two(time.day)}';
  }

  /// 把一段閱讀時間依當地午夜切開，算出每天的秒數。每段都從整段的起點
  /// 換算整秒再相減，各天加起來正好等於累計加上的秒數。
  static Map<String, int> secondsByDay(DateTime start, DateTime end) {
    final result = <String, int>{};
    var cursor = start;
    while (cursor.isBefore(end)) {
      final midnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
      final segmentEnd = midnight.isBefore(end) ? midnight : end;
      final seconds =
          segmentEnd.difference(start).inSeconds -
          cursor.difference(start).inSeconds;
      if (seconds > 0) {
        result.update(
          dayKey(cursor),
          (value) => value + seconds,
          ifAbsent: () => seconds,
        );
      }
      cursor = segmentEnd;
    }
    return result;
  }

  /// 今天與本週第一天（週一）的 [dayKey]。
  static ({String today, String weekStart}) recentDays(DateTime now) => (
    today: dayKey(now),
    weekStart: dayKey(
      DateTime(now.year, now.month, now.day - (now.weekday - 1)),
    ),
  );

  /// 今天與本週（週一起算）讀了幾秒，所有書加總。
  Future<({int today, int week})> recentTotals(DateTime now) async {
    final (:today, :weekStart) = recentDays(now);
    Future<int> sumBetween(String from, String to) async {
      final total = readDays.seconds.sum();
      final query = selectOnly(readDays)
        ..addColumns([total])
        ..where(readDays.day.isBetweenValues(from, to));
      return (await query.getSingle()).read(total) ?? 0;
    }

    return (
      today: await sumBetween(today, today),
      week: await sumBetween(weekStart, today),
    );
  }

  Future<List<ReadDay>> getAllDays() => select(readDays).get();

  /// 還原備份的閱讀紀錄：備份裡有的書，累計與每日秒數一起換成備份的值
  /// （備份沒有每日資料時，那本書的每日從空的開始），兩者才對得起來；
  /// 備份裡沒有的書不動。
  Future<void> restoreReadingStats({
    required List<ReadRecord> records,
    required List<ReadDay> days,
  }) {
    return transaction(() async {
      for (final record in records) {
        await restoreByBookName(record);
        await (delete(
          readDays,
        )..where((t) => t.bookName.equals(record.bookName))).go();
      }
      for (final day in days) {
        await into(readDays).insertOnConflictUpdate(day);
      }
    });
  }

  /// 書改名時把 [from] 的累計與每日秒數併到 [to]：統計照書名記（換源後
  /// 同一本書的統計接得上），改名不搬就會變成兩筆。[to] 已經有紀錄時
  /// 兩邊相加，最後閱讀時間取晚的。
  Future<void> renameBook({required String from, required String to}) {
    if (from == to) return Future<void>.value();
    return transaction(() async {
      final old = await getByBookName(from);
      if (old != null) {
        final existing = await getByBookName(to);
        if (existing == null) {
          await (update(readRecords)..where((t) => t.id.equals(old.id))).write(
            ReadRecordsCompanion(bookName: Value(to)),
          );
        } else {
          await (update(
            readRecords,
          )..where((t) => t.id.equals(existing.id))).write(
            ReadRecordsCompanion(
              readTime: Value(existing.readTime + old.readTime),
              lastRead: Value(
                existing.lastRead > old.lastRead
                    ? existing.lastRead
                    : old.lastRead,
              ),
            ),
          );
          await (delete(readRecords)..where((t) => t.id.equals(old.id))).go();
        }
      }
      final oldDays = await (select(
        readDays,
      )..where((t) => t.bookName.equals(from))).get();
      for (final day in oldDays) {
        await _addToDay(to, day.day, day.seconds);
      }
      await (delete(readDays)..where((t) => t.bookName.equals(from))).go();
    });
  }

  /// 這本書 [day] 那天的閱讀時間加上 [seconds]。
  Future<void> _addToDay(String bookName, String day, int seconds) =>
      into(readDays).insert(
        ReadDaysCompanion.insert(
          bookName: bookName,
          day: day,
          seconds: Value(seconds),
        ),
        onConflict: DoUpdate(
          (old) => ReadDaysCompanion.custom(
            seconds: old.seconds + Constant(seconds),
          ),
        ),
      );

  Future<void> _addToTotal({
    required String bookName,
    required int seconds,
    required int lastRead,
    required String deviceId,
  }) async {
    final safeSeconds = seconds < 0 ? 0 : seconds;
    final existing = await getByBookName(bookName);
    if (existing == null) {
      await into(readRecords).insert(
        ReadRecordsCompanion.insert(
          bookName: bookName,
          deviceId: deviceId,
          readTime: Value(safeSeconds),
          lastRead: Value(lastRead),
        ),
      );
      return;
    }
    await (update(readRecords)..where((t) => t.id.equals(existing.id))).write(
      ReadRecordsCompanion(
        readTime: Value(existing.readTime + safeSeconds),
        lastRead: Value(lastRead),
      ),
    );
  }

  Future<void> restoreByBookName(ReadRecord record) async {
    final existing = await getByBookName(record.bookName);
    if (existing == null) {
      await into(readRecords).insert(
        ReadRecordsCompanion.insert(
          bookName: record.bookName,
          deviceId: record.deviceId,
          readTime: Value(record.readTime < 0 ? 0 : record.readTime),
          lastRead: Value(record.lastRead),
        ),
      );
      return;
    }

    await (update(readRecords)..where((t) => t.id.equals(existing.id))).write(
      ReadRecordsCompanion(
        deviceId: Value(record.deviceId),
        readTime: Value(record.readTime < 0 ? 0 : record.readTime),
        lastRead: Value(record.lastRead),
      ),
    );
  }

  Future<void> clearAll() => transaction(() async {
    await delete(readRecords).go();
    await delete(readDays).go();
    await delete(attachedDatabase.readBookPrints).go();
    await delete(attachedDatabase.chapterTraces).go();
    await delete(attachedDatabase.returnPlaces).go();
  });

  Future<List<ReadRecord>> getAllShow() {
    return (select(readRecords)..orderBy([
          (t) => OrderingTerm(expression: t.lastRead, mode: OrderingMode.desc),
        ]))
        .get();
  }
}
