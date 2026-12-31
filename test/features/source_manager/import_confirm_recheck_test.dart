import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/import_preview_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/opener.dart';
import '../../support/settle_io.dart';

/// 不開 isolate 解析：元件測試的假時鐘等不到它。
class _SyncParse extends SourceImportService {
  _SyncParse(BookSourceDao dao) : super(dao: dao);

  @override
  Future<ParsedSourceImportResult> parseSourcesDetailedAsync(
    String jsonStr,
  ) async => parseSourcesDetailed(jsonStr);
}

/// 說得出匯入有沒有開始找資料庫的 DAO：[asked] 在下一次讀清單或開交易時完成。
class _WatchedDao extends BookSourceDao {
  _WatchedDao(super.db);

  Completer<void>? asked;

  void _ask() {
    if (asked case final asked? when !asked.isCompleted) asked.complete();
  }

  @override
  Future<List<BookSource>> getAllPart() {
    _ask();
    return super.getAllPart();
  }

  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) {
    _ask();
    return super.transaction(action, requireNew: requireNew);
  }
}

/// 匯入預覽開著時這台的書源可能已經更新（同步、校驗、在編輯頁存檔）：按下
/// 匯入時照現在的再比一次，不拿檔案裡較舊的蓋掉。
void main() {
  late AppDatabase db;
  late BookSourceDao dao;
  late List<int> imports;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    imports = [];
    // 匯入完接著併重複書源，那一步用登記好的資料庫。
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    getIt.registerSingleton(await SharedPreferences.getInstance());
    registerDatabase(db);
    getIt.registerLazySingleton(CheckSourceService.new);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  BookSource source(String url, int time, String name) => BookSource(
    bookSourceUrl: url,
    bookSourceName: name,
    searchUrl: '/s?q={{key}}',
    lastUpdateTime: time,
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> store(WidgetTester tester, BookSource value) =>
      tester.runAsync(() => dao.upsert(value));

  Future<String> nameOf(WidgetTester tester, String url) async =>
      (await tester.runAsync(() => dao.getByUrl(url)))!.bookSourceName;

  Future<void> openPreview(WidgetTester tester, List<BookSource> file) async {
    final json = jsonEncode([for (final s in file) s.toJson()]);
    await pumpOpener(
      tester,
      (context) => importSourcesWithPreview(
        context,
        json,
        service: _SyncParse(dao),
        importer: (sources, {seen}) async {
          final count = await _SyncParse(dao)
              .importSources(sources, seen: seen);
          imports.add(count.imported);
          return count;
        },
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await settle(tester);
  }

  const a = 'https://a.example';
  const b = 'https://b.example';

  testWidgets('預覽開著時這台變得更新的不蓋掉，其他照匯入，並說明有幾個', (tester) async {
    await store(tester, source(a, 1000, '這台舊的'));
    await openPreview(tester, [source(a, 2000, '檔案'), source(b, 2000, '新增')]);
    await store(tester, source(a, 3000, '這台剛改過'));
    final notified = SourceSync.applied.value;

    await tester.tap(find.text('匯入 2 個'));
    await settle(tester);

    expect(await nameOf(tester, a), '這台剛改過');
    expect(await nameOf(tester, b), '新增');
    expect(find.text('已匯入 1 個書源，保留這台更新過的 1 個'), findsOneWidget);
    // 書源管理自己的匯入（給了 importer）寫完會重讀，不再通知一次。
    expect(SourceSync.applied.value, notified);
  });

  testWidgets('預覽時還沒有、確認前這台已有較新的，也不蓋掉', (tester) async {
    await openPreview(tester, [source(b, 2000, '檔案')]);
    await store(tester, source(b, 3000, '這台剛加的'));

    await tester.tap(find.text('匯入 1 個'));
    await settle(tester);

    expect(await nameOf(tester, b), '這台剛加的');
    expect(imports, [0]);
    expect(find.text('保留這台更新過的 1 個'), findsOneWidget);
  });

  testWidgets('明確勾了換成較舊的，照樣匯入', (tester) async {
    await store(tester, source(a, 3000, '這台'));
    await openPreview(tester, [source(a, 2000, '檔案較舊')]);
    await tester.tap(find.text('換成檔案裡較舊的 1 個'));
    await settle(tester);
    await store(tester, source(a, 4000, '這台又改過'));

    await tester.tap(find.text('匯入 1 個'));
    await settle(tester);

    expect(await nameOf(tester, a), '檔案較舊');
    expect(find.text('已匯入 1 個書源'), findsOneWidget);
  });

  testWidgets('這台沒有變化時，匯入的與提示都和原本一樣', (tester) async {
    await store(tester, source(a, 1000, '這台'));
    await openPreview(tester, [source(a, 2000, '檔案'), source(b, 2000, '新增')]);

    await tester.tap(find.text('匯入 2 個'));
    await settle(tester);

    expect(imports, [2]);
    expect(await nameOf(tester, a), '檔案');
    expect(await nameOf(tester, b), '新增');
    expect(find.text('已匯入 2 個書源'), findsOneWidget);
  });

  testWidgets('匯入完先畫換上的清單，下一格才跳出提示', (tester) async {
    final listed = ValueNotifier(false);
    addTearDown(listed.dispose);
    await pumpOpener(
      tester,
      (context) => importSourcesWithPreview(
        context,
        jsonEncode([source(a, 2000, '檔案').toJson()]),
        service: _SyncParse(dao),
        importer: (sources, {seen}) async {
          // 書源管理寫完、重讀好才回來，那時才換上清單。
          final count = await _SyncParse(dao)
              .importSources(sources, seen: seen);
          listed.value = true;
          return count;
        },
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await settle(tester);
    await tester.tap(find.text('匯入 1 個'));

    final notice = find.text('已匯入 1 個書源');
    var listedFrames = 0;
    while (notice.evaluate().isEmpty) {
      expect(listedFrames, lessThan(100), reason: '等不到提示');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (listed.value) listedFrames++;
      await tester.pump(const Duration(milliseconds: 8));
    }
    // 第一格換上清單，提示最早第二格。
    expect(listedFrames, greaterThan(1));
  });

  group('按下匯入前後別處改的', () {
    late _WatchedDao dao;
    setUp(() => dao = _WatchedDao(db));

    String url(int i) => 'https://s$i.example';
    Future<Map<String, bool>> stored(WidgetTester tester) async => {
      for (final s in (await tester.runAsync(dao.getAll))!)
        s.bookSourceUrl: s.enabled,
    };

    /// 這台已有前 5 個舊版，檔案裡 [count] 個都是較新的，開到預覽。
    Future<void> openMany(WidgetTester tester, {int count = 100}) async {
      await tester.runAsync(
        () => dao.upsertAll([
          for (var i = 0; i < 5; i++) source(url(i), 1000, '這台$i'),
        ]),
      );
      await pumpOpener(
        tester,
        (context) => importSourcesWithPreview(
          context,
          jsonEncode([
            for (var i = 0; i < count; i++)
              source(url(i), 2000, '檔案$i').toJson(),
          ]),
          service: _SyncParse(dao),
        ),
        label: '開',
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
      );
      await tester.tap(find.text('開'));
      final confirm = find.text('匯入 $count 個');
      await pumpUntil(
        tester,
        () => confirm.hitTestable().evaluate().isNotEmpty,
        what: '匯入預覽',
        frame: const Duration(milliseconds: 50),
      );
    }

    Future<void> untilNotice(WidgetTester tester, String text) => pumpUntil(
      tester,
      () => find.text(text).evaluate().isNotEmpty,
      what: '提示「$text」',
    );

    testWidgets('資料庫忙著時按下匯入，排在後面的停用與刪除不會被蓋回去', (tester) async {
      await openMany(tester);
      final release = Completer<void>();
      // 中途沒過時也放開，不然關不掉資料庫。
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      late Future<void> holding;
      await tester.runAsync(() async {
        final held = Completer<void>();
        holding = db.transaction(() async {
          held.complete();
          await release.future;
        });
        await held.future;
      });
      final asked = dao.asked = Completer<void>();
      await tester.tap(find.text('匯入 100 個'));
      await pumpUntil(tester, () => asked.isCompleted, what: '匯入開始找資料庫');

      // 匯入排在前面，要一邊畫一邊等：停在這裡等的話它不會往下做。
      var changed = false;
      await tester.runAsync(() async {
        unawaited(
          Future.wait([
            holding,
            dao.updateEnabledByUrl(url(0), false),
            dao.deleteByUrl(url(2)),
          ]).whenComplete(() => changed = true),
        );
        release.complete();
      });
      await pumpUntil(tester, () => changed, what: '停用與刪除寫完');
      await untilNotice(tester, '已匯入 100 個書源');

      final now = await stored(tester);
      expect(now[url(0)], isFalse);
      expect(now, isNot(contains(url(2))));
      expect(now[url(1)], isTrue);
      expect(now, hasLength(99));
      expect(await nameOf(tester, url(0)), '檔案0');
    });

    testWidgets('預覽開著時停用的留著停用，刪掉的不加回來，提示照實際寫入的說', (tester) async {
      await openMany(tester);
      await tester.runAsync(() async {
        await dao.updateEnabledByUrls([url(0)], false);
        await dao.updateEnabledExploreByUrls([url(1)], false);
        await dao.deleteByUrls([url(2), url(3)]);
      });
      await store(tester, source(url(4), 3000, '這台剛改過'));
      await tester.tap(find.text('匯入 100 個'));
      await untilNotice(tester, '已匯入 97 個書源，保留這台更新過的 1 個，略過剛刪除的 2 個');

      final now = await stored(tester);
      expect(now[url(0)], isFalse);
      expect(now[url(1)], isTrue);
      expect(now, isNot(contains(url(2))));
      expect(now, isNot(contains(url(3))));
      expect(now, hasLength(98));
      expect(await nameOf(tester, url(0)), '檔案0');
      expect(await nameOf(tester, url(4)), '這台剛改過');
      final explore = await tester.runAsync(() => dao.getByUrl(url(1)));
      expect(explore!.enabledExplore, isFalse);
    });

    testWidgets('選的都在這台刪掉了：什麼都不寫，也照實說', (tester) async {
      await openMany(tester, count: 2);
      await tester.runAsync(() => dao.deleteByUrls([url(0), url(1)]));
      final notified = SourceSync.applied.value;
      await tester.tap(find.text('匯入 2 個'));
      await untilNotice(tester, '略過剛刪除的 2 個');

      expect((await stored(tester)).keys, [url(2), url(3), url(4)]);
      expect(SourceSync.applied.value, notified);
    });

    testWidgets('預覽前就停用的，照舊由檔案決定要不要啟用', (tester) async {
      await tester.runAsync(
        () => dao.upsert(source(url(0), 1000, '停用著')..enabled = false),
      );
      await pumpOpener(
        tester,
        (context) => importSourcesWithPreview(
          context,
          jsonEncode([source(url(0), 2000, '檔案').toJson()]),
          service: _SyncParse(dao),
        ),
        label: '開',
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
      );
      await tester.tap(find.text('開'));
      await settle(tester);
      await tester.tap(find.text('匯入 1 個'));
      await untilNotice(tester, '已匯入 1 個書源');
      expect(await stored(tester), {url(0): true});
    });
  });
}
