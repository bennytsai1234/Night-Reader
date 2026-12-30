import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 寫校驗結果時照 [fails] 出錯：已經寫的跟著那一筆交易收回。
class _FailingDao extends BookSourceDao {
  _FailingDao(super.db);
  bool Function(List<BookSource> sources)? fails;

  /// 讀書源先出錯幾次。
  int readFailures = 0;

  @override
  Future<void> upsertAll(List<BookSource> sources) async {
    await super.upsertAll(sources);
    if (fails?.call(sources) ?? false) throw StateError('資料庫寫不進去');
  }

  @override
  Future<BookSource?> getByUrl(String url) async {
    if (readFailures > 0) {
      readFailures--;
      throw StateError('資料庫讀不到');
    }
    return super.getByUrl(url);
  }
}

/// 校驗結果存不進資料庫時：之後存得進去就整批都在，正常的書源不會因此被標成
/// 有問題；一直存不進去的不算校驗完。
void main() {
  late AppDatabase db;
  late _FailingDao dao;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = _FailingDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<List<String>> store(int count) async {
    final urls = [for (var i = 0; i < count; i++) 'https://s$i.example'];
    await dao.upsertAll([
      for (final url in urls)
        BookSource(bookSourceUrl: url, bookSourceName: url.split('//').last),
    ]);
    return urls;
  }

  /// 每個書源都通過；[timeoutsFirst] 時第一次都逾時，第二次才通過。
  CheckSourceService healthy({bool timeoutsFirst = false}) {
    final seen = <String>{};
    final service = CheckSourceService(
      sourceDao: dao,
      spawn: (source, config, timeout) async {
        final first = seen.add(source.bookSourceUrl);
        return SourceCheckIsolateHandle(
          result: Future.value(
            first && timeoutsFirst
                ? null
                : SourceCheckIsolateResult(
                    stage: 'done',
                    message: '校驗成功',
                    isHealthy: true,
                    updatedSourceJson: source.toJson(),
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

  Future<void> expectAllStored(List<String> urls) async {
    for (final url in urls) {
      final saved = (await dao.getByUrl(url))!;
      expect(saved.lastCheckTime, greaterThan(0), reason: '$url 沒存到');
      expect(saved.groupTags, isEmpty, reason: '$url 被誤標');
    }
  }

  for (final (count, again) in [
    (1, false),
    (16, false),
    (20, false),
    (4, true),
  ]) {
    test('one failed save of $count results${again ? ' checked again' : ''} '
        'loses none and marks none as broken', () async {
      final urls = await store(count);
      var failed = false;
      dao.fails = (_) {
        if (failed) return false;
        return failed = true;
      };
      final finished = <String>[];
      final report = await healthy(timeoutsFirst: again).check(
        urls,
        onFinished: (url, entry) {
          expect(entry!.isHealthy, isTrue);
          finished.add(url);
        },
      );

      expect(failed, isTrue);
      expect(report.healthyCount, count);
      expect(report.total, count);
      expect(report.stopped, isFalse);
      expect(finished.toSet(), urls.toSet());
      expect(finished, hasLength(count));
      await expectAllStored(urls);
    });
  }

  test(
    'one source that can never be saved does not take the others with it',
    () async {
      final urls = await store(20);
      dao.fails = (sources) =>
          sources.any((source) => source.bookSourceUrl == urls[3]);
      final finished = <String>[];
      final service = healthy();
      final report = await service.check(
        urls,
        onFinished: (url, _) => finished.add(url),
      );
      dao.fails = null;

      final others = [...urls]..removeAt(3);
      await expectAllStored(others);
      expect((await dao.getByUrl(urls[3]))!.lastCheckTime, 0);
      expect(finished.toSet(), others.toSet());
      expect(report.unsaved, {urls[3]});
      expect(report.total, 19);
      expect(service.progressOf(urls[3]), isNull);
    },
  );

  for (final again in [false, true]) {
    test('results that never get saved are not counted as checked'
        '${again ? ' (checked again)' : ''}', () async {
      final urls = await store(18);
      dao.fails = (_) => true;
      final finished = <String>[];
      final service = healthy(timeoutsFirst: again);
      final report = await service.check(
        urls,
        onFinished: (url, _) => finished.add(url),
      );

      expect(finished, isEmpty);
      expect(report.entries, isEmpty);
      expect(report.unsaved, urls.toSet());
      expect(report.summary, startsWith('18 個沒存成功，校驗了 0/18 個'));
      expect(service.workPhase, isNull);
      expect(service.finishedRunCount, 1);
      for (final url in urls) {
        final saved = (await dao.getByUrl(url))!;
        expect(saved.lastCheckTime, 0);
        expect(saved.groupTags, isEmpty);
      }
    });
  }

  test('one failed read checks the source instead of marking it', () async {
    final urls = await store(1);
    dao.readFailures = 1;
    final report = await healthy().check(urls);
    expect(report.healthyCount, 1);
    await expectAllStored(urls);
  });
}
