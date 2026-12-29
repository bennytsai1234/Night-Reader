import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

// 校驗的背景環境（書源 worker）自己出錯時標「已隔離」，不寫成校驗超時
// （ADR 0081）。走真的 [spawnSourceCheck]，只換掉怎麼開 worker。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DriftIsolate databaseIsolate;
  late AppDatabase db;

  setUp(() async {
    quickJsUnavailableReason();
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    databaseIsolate = await DriftIsolate.spawn(NativeDatabase.memory);
    db = AppDatabase.connected(await databaseIsolate.connect());
    registerDatabase(db);
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  });

  tearDown(() async {
    await db.close();
    await databaseIsolate.shutdownAll();
    await GetIt.instance.reset();
  });

  /// 開好就以 [error] 壞掉的 worker：校驗的工作送出後才壞。
  Future<SourceWorker> Function(CancelToken) breaksWith(Object error) =>
      (stop) async {
        final worker = await SourceWorker.spawn(
          debugName: 'SourceCheck',
          withDictionaries: false,
          database: Future.value(databaseIsolate),
          cancelToken: stop,
        );
        Timer.run(() => worker.kill(error));
        return worker;
      };

  for (final (name, openWorker, label) in [
    (
      'cannot start is quarantined',
      (CancelToken _) async => throw StateError('worker 開不起來 fake-login-value'),
      quarantineSourceGroupTag,
    ),
    (
      'dies halfway is quarantined',
      breaksWith(SourceWorkerExited('worker 已結束')),
      quarantineSourceGroupTag,
    ),
    (
      'is replaced because the source ran too long is timed out',
      breaksWith(RuleJsResourceLimitException(RuleJsLimit.time)),
      timeoutSourceGroupTag,
    ),
  ]) {
    test('a source whose check worker $name', () async {
      const url = 'https://a.example';
      final dao = getIt<BookSourceDao>();
      await dao.upsert(BookSource(bookSourceUrl: url, bookSourceName: '甲'));
      final service = CheckSourceService(
        spawn: (source, config, timeout) =>
            spawnSourceCheck(source, config, timeout, openWorker: openWorker),
      );
      addTearDown(service.dispose);
      final results = <SourceCheckIsolateResult?>[];

      final report = await service.check([
        url,
      ], onResult: (_, result) => results.add(result));

      expect(report.entries.single.health.label, label);
      final stored = await dao.getByUrl(url);
      expect(stored!.runtimeHealth.label, label);
      expect(
        report.entries.single.message,
        isNot(contains('fake-login-value')),
      );
      expect(stored.toJson().toString(), isNot(contains('fake-login-value')));
      expect(
        service.logs.map((log) => log.message),
        everyElement(isNot(contains('fake-login-value'))),
      );
      // 只有校驗超時算這次的完整結果，修復才沿用。
      expect(results, hasLength(label == timeoutSourceGroupTag ? 1 : 0));
    });
  }
}
