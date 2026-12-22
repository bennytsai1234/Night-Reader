import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 寫校驗結果要等 [gate]。
class _SlowWriteDao extends BookSourceDao {
  _SlowWriteDao(super.db, this.gate);
  final Completer<void> gate;
  bool writing = false;

  @override
  Future<void> upsertAll(List<BookSource> sources) async {
    writing = true;
    await gate.future;
    return super.upsertAll(sources);
  }
}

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

  test('a source counts as checked only once its marks are stored, so a '
      'check the system kills never skips a source that has none', () async {
    final urls = await store(20);
    final service = serviceWith((url) => url == urls.last);
    final finished = <String>[];
    final unmarked = <String>[];
    final reads = <Future<void>>[];

    final run = service.check(
      urls,
      onFinished: (url, _) {
        finished.add(url);
        // 這一刻存的進度寫著它校驗完了：夜讀在這時被收掉，標記要已經在。
        reads.add(
          dao.getByUrl(url).then((source) {
            if (!source!.hasGroupTag(searchBrokenSourceGroupTag)) {
              unmarked.add(url);
            }
          }),
        );
      },
    );
    await until(() => service.currentCount == 19);
    await Future.wait(reads);
    expect(unmarked, isEmpty);

    service.cancel();
    await run;
    await Future.wait(reads);
    expect(unmarked, isEmpty);
    expect(
      finished.toSet(),
      urls.take(19).toSet(),
      reason: '停妥時，做完的都算進去，被打斷的那個不算',
    );
    expect(finished, hasLength(19), reason: '一個只報一次');
  });

  test('all checked but still storing the results is still running, not '
      'done; stopped but not settled is ending', () async {
    final urls = await store(1);
    final gate = Completer<void>();
    dao = _SlowWriteDao(db, gate);
    final service = serviceWith((_) => false);
    expect(service.workPhase, isNull);

    final run = service.check(urls);
    await until(() => (dao as _SlowWriteDao).writing);
    expect(service.isChecking, isFalse);
    expect(service.workPhase, WorkPhase.running);
    gate.complete();
    await run;
    expect(service.workPhase, isNull);

    final stuck = serviceWith((_) => true);
    final stopped = stuck.check(urls);
    await until(() => stuck.progressOf(urls.single) != null);
    stuck.cancel();
    expect(stuck.workPhase, WorkPhase.ending);
    await stopped;
    expect(stuck.workPhase, isNull);
  });

  test('ending while the results are being written shows ending and keeps the '
      'finished report', () async {
    final urls = await store(1);
    final gate = Completer<void>();
    dao = _SlowWriteDao(db, gate);
    final service = serviceWith((_) => false);
    final run = service.check(urls);
    await until(() => (dao as _SlowWriteDao).writing);

    var notified = 0;
    service.addListener(() => notified++);
    service.cancel();
    expect(service.workPhase, WorkPhase.ending);
    expect(notified, 1);

    gate.complete();
    final report = await run;
    expect(service.workPhase, isNull);
    expect(report.total, 1);
    expect(report.plannedCount, isNull, reason: '全部校驗完了，不算中途停止');
  });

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
