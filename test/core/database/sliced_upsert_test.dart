import 'dart:async';

import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        BatchedStatements,
        QueryExecutor,
        QueryInterceptor,
        TransactionExecutor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/database/sliced_upsert.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/source/book_source.dart';

/// 記下開了幾次交易、分幾次寫；[broken] 時寫進去之後才出錯。
class _Writes extends QueryInterceptor {
  var transactions = 0;
  var batches = 0;
  var broken = false;

  /// 寫第幾批時出錯。
  int? brokenAt;

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    transactions++;
    return super.beginTransaction(parent);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) async {
    batches++;
    await super.runBatched(executor, statements);
    if (broken || batches == brokenAt) throw StateError('寫不進去');
  }
}

/// 匯入、同步幾百筆時分段組指令，一段不會多到佔掉好幾幀（ADR 0037）；組好才開
/// 交易，一次寫完，全部成功才算數。交易開著時另一條連線不能寫。
void main() {
  late _Writes writes;
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() {
    writes = _Writes();
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(writes));
    dao = BookSourceDao(db);
  });

  tearDown(() => db.close());

  List<BookSource> sources(int count, {String name = '書源'}) => [
    for (var i = 0; i < count; i++)
      BookSource(
        bookSourceUrl: 'https://s$i.example',
        bookSourceName: '$name $i',
        customOrder: i,
      ),
  ];

  for (final MapEntry(key: name, value: save)
      in <String, Future<void> Function(AppDatabase db)>{
        '書源': (db) => BookSourceDao(db).upsertAll(sources(300)),
        '規則': (db) => ReplaceRuleDao(db).upsertAll([
          for (var i = 1; i <= 300; i++)
            ReplaceRule(id: i, name: '規則 $i', pattern: '字$i'),
        ]),
        '還沒編號的規則': (db) => ReplaceRuleDao(db).upsertAll([
          for (var i = 1; i <= 300; i++)
            ReplaceRule(name: '規則 $i', pattern: '字$i'),
        ]),
        '書籤': (db) => BookmarkDao(db).upsertAll([
          for (var i = 1; i <= 300; i++) Bookmark(id: i, bookName: '書 $i'),
        ]),
      }.entries) {
    test('存三百筆$name：組的時候畫面能更新、不占住寫入，組好才一次寫', () async {
      await db.customSelect('SELECT 1').get();
      writes
        ..transactions = 0
        ..batches = 0;
      var done = false;
      final saving = save(db).whenComplete(() => done = true);
      var turns = 0;
      while (writes.transactions == 0 && !done) {
        turns++;
        await Future<void>.delayed(Duration.zero);
      }
      expect(turns, greaterThanOrEqualTo(300 ~/ 32));
      await saving;
      expect(writes.batches, 1);
    });
  }

  test('兩千個書源：分批交給資料庫，同一筆交易，中間畫面能更新', () async {
    await db.customSelect('SELECT 1').get();
    writes
      ..transactions = 0
      ..batches = 0;
    final seen = <int>{};
    var done = false;
    final saving = dao.upsertAll(sources(2000)).whenComplete(() => done = true);
    while (!done) {
      await Future<void>.delayed(Duration.zero);
      seen.add(writes.batches);
    }
    await saving;
    expect(writes.transactions, 1);
    expect(writes.batches, (2000 / SlicedUpsert.handOverSize).ceil());
    expect(seen.length, greaterThan(2), reason: '一批一批交，中間畫面輪得到');
    expect(
      [for (final source in await dao.getAllPart()) source.bookSourceUrl],
      [for (final source in sources(2000)) source.bookSourceUrl],
    );
  });

  test('一批就寫得完的馬上寫，不等下一輪', () async {
    var waits = 0;
    await runZoned(
      () => dao.upsertAll(sources(SlicedUpsert.sliceSize)),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, run) {
          waits++;
          return parent.createTimer(zone, duration, run);
        },
      ),
    );
    expect(waits, 0);
    expect(writes.batches, 1);
  });

  test('分批寫到一半出錯：前面幾批也收回，錯誤只丟一次', () async {
    await dao.upsertAll(sources(40, name: '原本'));
    writes
      ..batches = 0
      ..brokenAt = 2;
    await expectLater(
      dao.upsertAll(sources(2000, name: '新的')),
      throwsA(anything),
    );
    writes.brokenAt = null;
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final kept = await dao.getAllPart();
    expect(kept, hasLength(40));
    expect(kept.map((s) => s.bookSourceName), everyElement(startsWith('原本')));
  });

  test('同一筆出現兩次、落在不同批：後面的算數', () async {
    await dao.upsertAll([
      ...sources(SlicedUpsert.handOverSize + 10, name: '前'),
      ...sources(1, name: '後'),
    ]);
    final all = await dao.getAllPart();
    expect(all, hasLength(SlicedUpsert.handOverSize + 10));
    expect(
      all
          .singleWhere((s) => s.bookSourceUrl == 'https://s0.example')
          .bookSourceName,
      '後 0',
    );
  });

  test('三百個書源一個不少、先後不變', () async {
    await dao.upsertAll(sources(300));
    expect(
      [for (final source in await dao.getAllPart()) source.bookSourceUrl],
      [for (final source in sources(300)) source.bookSourceUrl],
    );
  });

  test('新規則還在組的時候別處存了同號的一條：兩邊都留著', () async {
    final rules = ReplaceRuleDao(db);
    final incoming = [
      for (var i = 0; i < 300; i++) ReplaceRule(name: '新 $i', pattern: '字$i'),
    ];
    final saving = rules.upsertAll(incoming);
    while (incoming.last.id == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    final other = ReplaceRule(
      id: incoming[150].id,
      name: '別處存的',
      pattern: '別處',
    );
    await rules.upsert(other);
    await saving;
    final kept = await rules.getAll();
    expect(kept, hasLength(301));
    expect(kept.singleWhere((r) => r.id == other.id).name, '別處存的');
  });

  test('寫的時候出錯，寫過的也不留', () async {
    await dao.upsertAll(sources(40, name: '原本'));
    writes.broken = true;
    await expectLater(
      dao.upsertAll(sources(300, name: '新的')),
      throwsA(anything),
    );
    writes.broken = false;

    final kept = await dao.getAllPart();
    expect(kept, hasLength(40));
    expect(kept.map((s) => s.bookSourceName), everyElement(startsWith('原本')));
  });
}
