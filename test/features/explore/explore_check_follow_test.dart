// 書源校驗中發現頁沒人看時，發現清單先不跟著重讀；校驗不論怎麼停下，或發現頁
// 看得到了，都讀到最新的書源，之後的變動照樣收得到。
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_diagnostics.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/source_manager/source_check_job.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';

class _NoNotification implements BackgroundWorkPlatform {
  @override
  Future<bool> show(BackgroundWorkStatus status) async => true;
  @override
  Future<void> hide() async {}
  @override
  set onAction(void Function(String action)? handler) {}
}

BookSource _source(int i, String name) => BookSource(
  bookSourceUrl: 'https://s$i.example',
  bookSourceName: name,
  bookSourceGroup: '精選',
  customOrder: i,
  exploreUrl: '分類::/list/{{page}}',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late Directory root;
  late CheckSourceService check;
  late ExploreProvider explore;

  /// 網站回來了：放行正在跑的校驗。
  late Completer<SourceCheckIsolateResult?> site;

  CheckSourceService newService() {
    site = Completer();
    return CheckSourceService(
      sourceDao: db.bookSourceDao,
      diagnostics: SourceCheckDiagnostics(directory: () async => root),
      spawn: (source, config, timeout) async => SourceCheckIsolateHandle(
        result: site.future,
        abort: () {
          if (!site.isCompleted) site.complete();
        },
      ),
    );
  }

  ExploreProvider newExplore() =>
      ExploreProvider(kindsLoader: (_, {source}) async => []);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    root = await Directory.systemTemp.createTemp('explore-check-');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    await db.bookSourceDao.upsert(_source(1, '原名'));
    check = newService();
    getIt.registerSingleton<CheckSourceService>(check);
    explore = newExplore();
    await explore.firstSources;
  });

  tearDown(() async {
    explore.dispose();
    await check.diagnostics.read();
    check.dispose();
    await db.close();
    await GetIt.instance.reset();
    await root.delete(recursive: true);
  });

  List<String> shown() => [
    for (final source in explore.sources) source.bookSourceName,
  ];

  Future<void> expectShown(List<String> names) => waitUntil(
    () => shown().join('、') == names.join('、'),
    '發現清單是 $names（現在 ${shown()}）',
  );

  /// 書源在別處連續改名，發現清單隔一下還是 [stale]。
  Future<void> renameUnseen(String name, {required String stale}) async {
    for (final step in ['一', '二', '三']) {
      await db.bookSourceDao.upsert(_source(1, '$name$step'));
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    await db.bookSourceDao.upsert(_source(1, name));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(shown(), [stale]);
  }

  /// 校驗狀態隔一下才通知一次，等發現清單也知道開始校驗了。
  Future<void> noticed() =>
      waitUntil(() => !explore.canManageGroups, '發現清單知道在校驗');

  void finishSite() => site.complete(
    SourceCheckIsolateResult(
      stage: 'search',
      message: '正常',
      isHealthy: true,
      updatedSourceJson: _source(1, '原名').toJson(),
      logs: const [],
    ),
  );

  for (final ending in ['做完', '取消', '最後一批寫不進去']) {
    test('$ending之後讀到最新的名稱，後續變動照樣收到', () async {
      final run = check.check(['https://s1.example']);
      await noticed();
      await renameUnseen('新名', stale: '原名');
      switch (ending) {
        case '取消':
          check.cancel();
          await run;
        case '做完':
          finishSite();
          await run;
        default:
          await db.customStatement('''
            CREATE TRIGGER disk_full BEFORE INSERT ON book_sources
            BEGIN SELECT RAISE(ABORT, 'full'); END
          ''');
          finishSite();
          expect((await run).unsaved, {'https://s1.example'});
          await db.customStatement('DROP TRIGGER disk_full');
      }
      await expectShown(['新名']);
      expect(explore.canManageGroups, isTrue);
      await db.bookSourceDao.upsert(_source(2, '後來加的'));
      await expectShown(['新名', '後來加的']);
    });
  }

  test('看得到時照常跟著，離開再停；校驗中重建清單第一次一定讀完', () async {
    final run = check.check(['https://s1.example']);
    await noticed();
    await renameUnseen('新名', stale: '原名');
    explore.inView = true;
    await expectShown(['新名']);
    await db.bookSourceDao.upsert(_source(2, '看著時加的'));
    await expectShown(['新名', '看著時加的']);

    explore.inView = false;
    await db.bookSourceDao.deleteByUrl('https://s2.example');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(shown(), ['新名', '看著時加的']);

    explore.dispose();
    explore = newExplore();
    await explore.firstSources;
    expect(shown(), ['新名']);
    await renameUnseen('更新的名', stale: '新名');
    finishSite();
    await run;
    await expectShown(['更新的名']);
  });

  test('長按選單開著時同步進來，置頂照同步後的順序排', () async {
    await db.bookSourceDao.upsert(_source(2, '另一個'));
    await expectShown(['原名', '另一個']);
    final run = check.check(['https://s1.example']);
    await noticed();
    final held = explore.sources.last;
    await SourceSync().apply({
      for (final (source, order) in [
        (_source(1, '原名'), -4),
        (_source(2, '另一個'), 0),
      ])
        source.bookSourceUrl: SourceSync.recordOf(source..customOrder = order),
    });
    expect(explore.sources.first.customOrder, 1, reason: '清單還沒跟上');

    await explore.topSource(held);
    explore.inView = true;
    await expectShown(['另一個', '原名']);
    finishSite();
    await run;
    await expectShown(['另一個', '原名']);
  });

  test('系統暫停、存進檔案，重開後接著做，兩次都讀到最新的', () async {
    PausedWorkFile file() =>
        PausedWorkFile('explore_check', directory: () async => root);
    for (final resumed in [false, true]) {
      final paused = PausedSourceCheck(file: file);
      if (resumed) {
        explore.dispose();
        await check.diagnostics.read();
        check.dispose();
        await getIt.unregister<CheckSourceService>();
        check = newService();
        getIt.registerSingleton<CheckSourceService>(check);
        explore = newExplore();
        await explore.firstSources;
        await paused.restore();
      }
      final (plan, current) =
          paused.take() ??
          (SourceCheckPlan(const ['https://s1.example']), file());
      final job = SourceCheckJob(
        plan: plan,
        changes: check,
        done: () => check.currentCount,
        total: () => check.totalCount,
        cancel: check.cancel,
        check:
            (
              urls, {
              required doneBefore,
              required earlier,
              required onFinished,
              required awaitingRecheck,
              required onAwaitingRecheck,
              required unsaved,
              required onUnsaved,
            }) => check.check(
              urls,
              doneBefore: doneBefore,
              earlier: earlier,
              onFinished: onFinished,
              awaitingRecheck: awaitingRecheck,
              onAwaitingRecheck: onAwaitingRecheck,
              unsaved: unsaved,
              onUnsaved: onUnsaved,
            ),
        paused: paused,
        file: current,
        work: BackgroundWork(platform: _NoNotification()),
        navigator: () => null,
      );
      final running = job.run();
      await noticed();
      await renameUnseen(
        resumed ? '接著做時改的' : '暫停前改的',
        stale: resumed ? '暫停前改的' : '原名',
      );
      resumed ? finishSite() : job.pauseFromSystem();
      await running;
      await current.flush();
      expect(paused.isPaused, !resumed);
      await expectShown([resumed ? '接著做時改的' : '暫停前改的']);
      paused.dispose();
    }
  });
}
