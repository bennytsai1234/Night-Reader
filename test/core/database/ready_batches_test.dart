import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';

/// 記下跑過的查詢與參數，還有每次最多查回幾列。
class _Queries extends QueryInterceptor {
  final seen = <(String, List<Object?>)>[];
  int mostRows = 0;

  /// 查完一批的長度、還沒取正文時做一次。查詢在交易裡的話，寫資料庫的要等
  /// 那筆交易做完，不在這裡等它。
  Future<void> Function()? afterLengths;
  Future<void>? work;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    seen.add((statement, args));
    final rows = await executor.runSelect(statement, args);
    mostRows = max(mostRows, rows.length);
    final then = afterLengths;
    if (then != null && statement.contains('octet_length(content) AS bytes')) {
      afterLengths = null;
      final running = work = Zone.root.run(then);
      if (executor is! TransactionExecutor) await running;
    }
    return rows;
  }
}

/// 備份、分享書架與雷點掃描分批讀正文（`readyBatches`），兩批之間書庫可能
/// 還在變。
void main() {
  late AppDatabase db;
  late ReaderChapterContentDao dao;
  late _Queries queries;

  setUp(() {
    queries = _Queries();
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(queries));
    dao = db.readerChapterContentDao;
  });
  tearDown(() => db.close());

  String key(int i) => '$i'.padLeft(5, '0');

  Future<void> put(int i, {String value = '字', String origin = 's'}) =>
      dao.saveContent(
        contentKey: key(i),
        origin: origin,
        bookUrl: 'a',
        chapterUrl: 'c$i',
        chapterIndex: i,
        content: value,
        updatedAt: 1,
      );

  Future<void> remove(int i) => db.customStatement(
    'DELETE FROM reader_chapter_contents WHERE contentKey = ?',
    [key(i)],
  );

  Future<void> fill(int count) => db.customStatement(
    '''
    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
    INSERT INTO reader_chapter_contents
      (contentKey, origin, bookUrl, chapterUrl, chapterIndex, content, status,
       updatedAt)
    SELECT printf('%05d', i), 's', 'a', 'c' || i, i, '第' || i || '章', 1, 1
    FROM n
    ''',
    [count],
  );

  /// 讀完每一批；讀到第一批之後做 [between]。
  Future<List<int>> read({
    bool single = true,
    int batchBytes = 1 << 20,
    Future<void> Function()? between,
  }) async {
    final chapters = <int>[];
    var pending = between;
    await for (final batch in dao.readyBatches({
      'a': 's',
      if (!single) 'b': 's',
    }, batchBytes: batchBytes)) {
      chapters.addAll(batch.map((entry) => entry.chapterIndex));
      await pending?.call();
      pending = null;
    }
    return chapters;
  }

  for (final single in [true, false]) {
    final mode = single ? '單本' : '整個書架';

    test('$mode：途中把還沒讀到、已讀過的同一章刪掉再存回，每章剛好一次', () async {
      // 一頁 256 章，跨過好幾頁。
      const count = 2300;
      await fill(count);
      final chapters = await read(
        single: single,
        between: () async {
          for (final i in [3, 200, 700, 2200]) {
            await remove(i);
            await put(i);
          }
        },
      );
      expect(chapters, hasLength(count));
      expect(chapters.toSet(), {for (var i = 1; i <= count; i++) i});
    });

    test('$mode：途中後面的章重新下載變長、又多了新章：新章也帶，一批不超量', () async {
      const count = 512;
      const limit = 4 << 20;
      await fill(count);
      final chapters = <int>[];
      var first = true;
      await for (final batch in dao.readyBatches({
        'a': 's',
        if (!single) 'b': 's',
      }, batchBytes: limit)) {
        chapters.addAll(batch.map((entry) => entry.chapterIndex));
        final bytes = batch.fold(0, (sum, e) => sum + e.content!.length);
        expect(bytes, lessThanOrEqualTo(limit));
        if (!first) continue;
        first = false;
        final read = chapters.toSet();
        await db.transaction(() async {
          for (var i = 1; i <= count; i++) {
            if (!read.contains(i)) await put(i, value: 'x' * 65536);
          }
          await put(count + 1);
        });
      }
      expect(chapters, [for (var i = 1; i <= count + 1; i++) i]);
      expect(queries.mostRows, lessThanOrEqualTo(256));
    });

    test('$mode：看完長度、還沒取正文時章節變長，這批仍照新的長度分', () async {
      const limit = 100;
      for (var i = 1; i <= 5; i++) {
        await put(i);
      }
      queries.afterLengths = () => db.transaction(() async {
        for (var i = 1; i <= 5; i++) {
          await put(i, value: 'x' * 60);
        }
      });
      final chapters = <int>[];
      await for (final batch in dao.readyBatches({
        'a': 's',
        if (!single) 'b': 's',
      }, batchBytes: limit)) {
        chapters.addAll(batch.map((entry) => entry.chapterIndex));
        final bytes = batch.fold(0, (sum, e) => sum + e.content!.length);
        expect(bytes, lessThanOrEqualTo(limit));
        await queries.work;
      }
      expect(chapters, [1, 2, 3, 4, 5]);
      expect((await dao.getEntry(contentKey: key(1)))?.content, 'x' * 60);
    });

    test('$mode：途中刪掉的、變成下載失敗的不帶，換上來的別章不頂替', () async {
      for (var i = 1; i <= 5; i++) {
        await put(i);
      }
      final chapters = await read(
        single: single,
        batchBytes: 1,
        between: () async {
          await remove(2);
          await dao.saveFailure(
            contentKey: key(3),
            origin: 's',
            bookUrl: 'a',
            chapterUrl: 'c3',
            chapterIndex: 3,
            message: '失敗',
            updatedAt: 2,
          );
          // 刪掉最後一列再存別的章，SQLite 會重用同一個列號。
          await remove(5);
          await put(9, origin: '舊書源');
        },
      );
      expect(chapters, [1, 4]);
    });

    test('$mode：沒有統計資料時也不會每一批都重掃整張表', () async {
      await fill(10);
      queries.seen.clear();
      await read(single: single);
      final plans = <String>[];
      for (final (sql, args) in [...queries.seen]) {
        if (!sql.contains('reader_chapter_contents')) continue;
        final rows = await db
            .customSelect(
              'EXPLAIN QUERY PLAN $sql',
              variables: [for (final arg in args) Variable(arg)],
            )
            .get();
        plans.add(rows.map((row) => row.read<String>('detail')).join('\n'));
      }
      expect(plans, hasLength(2), reason: '一次查長度、一次取正文');
      expect(
        plans.first,
        contains(
          single
              ? 'idx_reader_content_book_status_index'
              : 'sqlite_autoindex_reader_chapter_contents_1',
        ),
      );
      expect(
        plans.last,
        contains('sqlite_autoindex_reader_chapter_contents_1 (contentKey=?)'),
      );
    });
  }

  test('單本同一頁剩下的章節要再核對來源、書址和大小，不能沿用上批的狀態', () async {
    for (var i = 1; i <= 6; i++) {
      await put(i, value: '原文');
    }
    final batches = <List<int>>[];
    const limit = 8;
    await for (final batch in dao.readyBatches({'a': 's'}, batchBytes: limit)) {
      batches.add(batch.map((entry) => entry.chapterIndex).toList());
      for (final entry in batch) {
        expect(entry.bookUrl, 'a');
        expect(entry.origin, 's');
        expect(entry.isReady, isTrue);
        expect(entry.chapterUrl, 'c${entry.chapterIndex}');
        expect(entry.updatedAt, 1);
      }
      if (batches.length == 1) {
        await put(2, origin: 's2');
        await db.customStatement(
          "UPDATE reader_chapter_contents SET bookUrl = 'b' WHERE contentKey = ?",
          [key(3)],
        );
        await put(4, value: '新正文超過一批');
        await put(5, value: '新');
        await put(6, value: '文');
      }
    }
    expect(batches, [
      [1],
      [4],
      [5, 6],
    ]);
    expect(queries.mostRows, lessThanOrEqualTo(256));
  });

  test('一批最多 256 章，取消後不再讀，之後照樣能寫', () async {
    await fill(600);
    final first = await dao.readyBatches({'a': 's'}, batchBytes: 1 << 20).first;
    expect(first, hasLength(256));
    await put(601);
    expect(await read(), hasLength(601));
  });
}
