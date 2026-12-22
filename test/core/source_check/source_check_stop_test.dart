import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 校驗到一半停下或被系統收掉（ADR 0058）：哪些算校驗完，數字與存檔都照
/// 真的寫進資料庫的算。
void main() {
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<List<String>> store(int count) async {
    final sources = [
      for (var i = 0; i < count; i++)
        BookSource(bookSourceUrl: 'https://s$i.example', bookSourceName: '源$i'),
    ];
    await dao.upsertAll(sources);
    return [for (final source in sources) source.bookSourceUrl];
  }

  /// [stuck] 認出來的書源等到被停下才回來，其他的馬上校驗出搜尋失效。
  CheckSourceService serviceWith(bool Function(String url) stuck) {
    final service = CheckSourceService(
      sourceDao: dao,
      spawn: (source, config, timeout) async {
        if (stuck(source.bookSourceUrl)) {
          final result = Completer<SourceCheckIsolateResult?>();
          return SourceCheckIsolateHandle(
            result: result.future,
            abort: () {
              if (!result.isCompleted) result.complete(null);
            },
          );
        }
        final checked = BookSource.fromJson(source.toJson())
          ..addHealthGroups(
            const SourceRuntimeHealth(
              category: SourceHealthCategory.searchBroken,
              label: searchBrokenSourceGroupTag,
              description: '搜尋規則已失效',
              allowsSearch: false,
              allowsReading: true,
              cleanupCandidate: false,
              quarantined: false,
            ),
          );
        return SourceCheckIsolateHandle(
          result: Future.value(
            SourceCheckIsolateResult(
              stage: 'search',
              message: '搜尋連結規則為空',
              isHealthy: false,
              updatedSourceJson: checked.toJson(),
              logs: const [],
            ),
          ),
          abort: () {},
        );
      },
    );
    addTearDown(service.dispose);
    return service;
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 400 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(done(), isTrue, reason: '等不到');
  }

  test('sources interrupted by the stop are not counted as checked', () async {
    final urls = await store(3);
    final service = serviceWith((url) => url != urls.first);

    final run = service.check(urls);
    await until(() => service.currentCount == 1);
    service.cancel();
    await run;

    expect(service.lastReport.total, 1);
    expect(service.currentCount, 1);
    expect(
      service.logs.map((log) => log.message),
      contains('校驗停下了，校驗了 1 / 3 個，結果照留'),
    );
  });
}
