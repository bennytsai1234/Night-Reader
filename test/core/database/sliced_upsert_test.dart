import 'package:drift/drift.dart'
    show ApplyInterceptor, BatchedStatements, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';

/// 記下每一段寫幾筆；寫到第 [failAt] 段時出錯。
class _Slices extends QueryInterceptor {
  final sizes = <int>[];
  int? failAt;

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements batched) {
    if (sizes.length == failAt) throw StateError('寫不進去');
    sizes.add(batched.arguments.length);
    return super.runBatched(executor, batched);
  }
}

/// 匯入幾百筆時分段寫：一段的指令不會多到佔掉好幾幀（ADR 0037），而且照舊
/// 全部成功才算數。
void main() {
  late _Slices slices;
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() {
    slices = _Slices();
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(slices));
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

  test('三百個書源分段寫，一個不少、先後不變', () async {
    await dao.upsertAll(sources(300));

    expect(slices.sizes, everyElement(lessThanOrEqualTo(32)));
    expect(
      [for (final source in await dao.getAllPart()) source.bookSourceUrl],
      [for (final source in sources(300)) source.bookSourceUrl],
    );
  });

  test('寫到一半出錯，前面寫過的也不留', () async {
    await dao.upsertAll(sources(40, name: '原本'));
    slices
      ..sizes.clear()
      ..failAt = 3;

    await expectLater(
      dao.upsertAll(sources(300, name: '新的')),
      throwsA(anything),
    );

    final kept = await dao.getAllPart();
    expect(kept, hasLength(40));
    expect(kept.map((s) => s.bookSourceName), everyElement(startsWith('原本')));
  });
}
