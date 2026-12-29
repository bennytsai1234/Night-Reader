import 'package:drift/drift.dart'
    show ApplyInterceptor, BatchedStatements, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/replace_rule.dart';

/// 數送進資料庫的次數，和一次送進去的寫入筆數。
class _Counting extends QueryInterceptor {
  int calls = 0;
  int batchedWrites = 0;

  void reset() => calls = batchedWrites = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    calls++;
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    calls++;
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    calls++;
    return super.runDelete(executor, statement, args);
  }

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements batched) {
    calls++;
    batchedWrites += batched.arguments.length;
    return super.runBatched(executor, batched);
  }
}

void main() {
  late _Counting counting;
  late AppDatabase db;
  late ReplaceRuleDao dao;

  setUp(() async {
    counting = _Counting();
    db = AppDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counting),
    );
    dao = ReplaceRuleDao(db);
    await dao.upsertAll([
      for (var i = 0; i < 500; i++)
        ReplaceRule(id: 1000 + i, name: '規則$i', pattern: '廣告$i', order: i),
    ]);
    counting.reset();
  });
  tearDown(() => db.close());

  Future<List<int>> ids() async => [
    for (final rule in await dao.getAll()) rule.id,
  ];

  test('500 條規則拖動一條，只送兩次，位置沒變的不寫', () async {
    final arranged = await ids();
    arranged.insert(1, arranged.removeAt(2));
    counting.reset();

    await dao.updateOrders(arranged);

    expect(counting.calls, lessThanOrEqualTo(2));
    expect(counting.batchedWrites, 2);
    expect(await ids(), arranged);

    counting.reset();
    await dao.updateOrders(arranged);
    expect(counting.batchedWrites, 0);

    arranged.insert(0, arranged.removeLast());
    counting.reset();
    await dao.updateOrders(arranged);
    expect(counting.calls, lessThanOrEqualTo(2));
    expect(await ids(), arranged);
  });

  test('多選 500 條停用、刪除，不逐條查編號', () async {
    final all = await ids();
    counting.reset();
    await dao.updateEnabledByIds(all, false);
    expect(counting.calls, lessThanOrEqualTo(2));
    expect((await dao.getAll()).where((rule) => rule.isEnabled), isEmpty);

    counting.reset();
    await dao.deleteManyByIds(all);
    expect(counting.calls, lessThanOrEqualTo(2));
    expect(await dao.getAll(), isEmpty);
  });

  test('畫面拿著同步換掉的舊編號，排序、停用、刪除都落在同一條', () async {
    final before = await ids();
    await dao.changeIds({1001: 9001});

    await dao.updateOrders([1001, 1000, ...before.skip(2)]);
    expect((await ids()).take(3), [9001, 1000, 1002]);

    await dao.updateEnabledByIds([1001, 1002], false);
    final disabled = (await dao.getAll()).where((rule) => !rule.isEnabled);
    expect(disabled.map((rule) => rule.id), [9001, 1002]);

    await dao.deleteManyByIds([1001, 1002]);
    expect((await ids()).take(2), [1000, 1003]);
  });

  test('舊編號後來又給了別條規則時，認現在用這個編號的那條', () async {
    await dao.changeIds({1001: 9001, 1002: 1001});

    await dao.deleteManyByIds([1001]);

    final left = await ids();
    expect(left, contains(9001));
    expect(left, isNot(contains(1001)));
  });
}
