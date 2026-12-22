import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/source_login_session.dart';

import '../../support/source_isolate_harness.dart';

/// 登入頁開著時，登入程式停不下來會讓看門狗換掉那條書源 isolate。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final isolates = SourceIsolateHarness();
  late DriftIsolate database;

  final interval = SourceWorker.watchdogInterval;
  final grace = SourceWorker.watchdogGrace;

  setUpAll(() async {
    await isolates.start();
    database = await DriftIsolate.spawn(NativeDatabase.memory);
    // 規則跑一秒就當成停不下來，不用真的等到上限。
    SourceWorker.watchdogInterval = const Duration(milliseconds: 100);
    SourceWorker.watchdogGrace =
        const Duration(seconds: 1) - RuleJsBudget.defaultComputeLimit;
  });

  tearDownAll(() async {
    SourceWorker.watchdogInterval = interval;
    SourceWorker.watchdogGrace = grace;
    await isolates.stop();
    await database.shutdownAll();
  });

  BookSource source() => BookSource(
    bookSourceUrl: 'https://login.site.test',
    bookSourceName: '測試書源',
    loginUrl: '@js: function ok() { source.putLoginHeader("{}"); }',
    loginUi: '[{name: "帳號", type: "text"}]',
  );

  Future<void> getStuck(SourceLoginSession session) => expectLater(
    session.pressButton('while (true) {}', const {}),
    throwsA(isA<RuleJsResourceLimitException>()),
  );

  test('一顆按鈕停不下來之後，同一頁的其他按鈕照樣能按', () async {
    final session = await SourceLoginSession.open(
      source(),
      database: Future.value(database),
    );
    addTearDown(session.close);
    await getStuck(session);

    await session.pressButton('ok()', const {});
    await session.pressButton('ok()', const {});
  });

  test('關頁之後不再重開', () async {
    final session = await SourceLoginSession.open(
      source(),
      database: Future.value(database),
    );
    await getStuck(session);
    final pressing = session.pressButton('ok()', const {});
    session.close();

    await expectLater(pressing, throwsA(isA<StateError>()));
    await expectLater(
      session.pressButton('ok()', const {}),
      throwsA(isA<StateError>()),
    );
  });
}
