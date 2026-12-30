import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/sync/read_stats_sync.dart';
import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/features/bookmarks/reading_stats_view.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';

class _OwnPathProvider extends PathProviderPlatform {
  _OwnPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _StatsStorage extends SyncBaseStorage {
  int writes = 0;

  @override
  Future<void> writeJson(String name, Map<String, Object?> json) async {
    await super.writeJson(name, json);
    writes++;
  }
}

void main() {
  late AppDatabase db;
  late Directory appDir;
  late PathProviderPlatform previous;
  late ReadStatsSync sync;
  late _StatsStorage storage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(prefs);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final dao = ReadRecordDao(db);
    GetIt.instance.registerSingleton<ReadRecordDao>(dao);
    appDir = Directory.systemTemp.createTempSync('nr-stats-page-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _OwnPathProvider(appDir.path);
    storage = _StatsStorage();
    sync = ReadStatsSync(
      settings: SyncSettings(prefs),
      bases: storage,
      dao: dao,
      prefs: prefs,
    );
  });

  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await db.close();
    await GetIt.instance.reset();
    appDir.deleteSync(recursive: true);
  });

  /// 統計要讀別台的檔案，讀多久看磁碟：等 [shown] 真的出來，再把畫面推完。
  Future<void> untilShown(WidgetTester tester, Finder shown) async {
    await pumpUntil(tester, () => shown.evaluate().isNotEmpty, what: '$shown');
    await settleIo(tester);
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    DateTime Function() now = DateTime.now,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(body: ReadingStatsView(now: now)),
      ),
    );
    await settleIo(tester);
  }

  SyncRecord otherPhone(int seconds, {String book = '夜雨聽書'}) => SyncRecord(
    time: 1,
    data: {
      'books': {
        book: {'t': seconds, 'l': 5},
      },
      'days': <String, int>{},
    },
  );

  Future<void> readTenMinutes(WidgetTester tester, String bookName) =>
      tester.runAsync(
        () => ReadRecordDao(db)
            .upsert(ReadRecord(bookName: bookName, readTime: 600, lastRead: 3)),
      );

  for (final background in [false, true]) {
    testWidgets('統計${background ? "隔日回到前景" : "留在前景跨日"}時，更新今天、本週與最近七天', (
      tester,
    ) async {
      // 週日晚上。當天和週一各有一筆，週一那本明天要收到「1 週前」。
      var now = DateTime(2026, 12, 27, 23, 59, 58);
      await tester.runAsync(() async {
        final dao = ReadRecordDao(db);
        await dao.recordReadActivity(
          bookName: '週一的書',
          startedAt: DateTime(2026, 12, 21, 12),
          stoppedAt: DateTime(2026, 12, 21, 12, 5),
        );
        await dao.recordReadActivity(
          bookName: '週日的書',
          startedAt: DateTime(2026, 12, 27, 12),
          stoppedAt: DateTime(2026, 12, 27, 12, 10),
        );
      });
      await pumpPage(tester, now: () => now);
      expect(find.text('週一的書'), findsOneWidget);
      expect(find.text('15 分鐘', findRichText: true), findsNWidgets(2));
      expect(find.text('10 分鐘', findRichText: true), findsNWidgets(2));
      if (background) {
        tester.binding
          ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
          ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
          ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
        now = DateTime(2026, 12, 28, 9);
        // 不推進測試時鐘，模擬背景期間計時器完全沒有執行。
        tester.binding
          ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
          ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
          ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      } else {
        now = DateTime(2026, 12, 28);
        await tester.pump(const Duration(seconds: 2));
      }
      await settleIo(tester);
      expect(find.text('0 分鐘', findRichText: true), findsNWidgets(2));
      expect(find.text('15 分鐘', findRichText: true), findsOneWidget);
      expect(find.text('昨天'), findsOneWidget);
      expect(find.text('1 週前'), findsOneWidget);
      expect(find.text('週一的書'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('開著的閱讀統計收到別台的時間後，不用重進就加上去', (tester) async {
    await readTenMinutes(tester, '夜雨聽書');
    await pumpPage(tester);
    expect(find.text('10 分鐘'), findsWidgets);

    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(1200)}));
    await untilShown(tester, find.text('30 分鐘'));
    expect(find.text('30 分鐘'), findsWidgets);

    // 別台再讀了、又多一本書。
    await tester.runAsync(
      () => sync.apply({
        'phone-b': otherPhone(1800),
        'phone-c': otherPhone(60, book: '山海經'),
      }),
    );
    await untilShown(tester, find.text('40 分鐘'));
    expect(find.text('40 分鐘'), findsWidgets);
    expect(find.text('山海經'), findsOneWidget);
  });

  testWidgets('同名的書依最後使用時間排序，有聲書仍有獨立時長和耳機記號', (tester) async {
    final dao = ReadRecordDao(db);
    final now = DateTime.now().millisecondsSinceEpoch;
    await tester.runAsync(() async {
      await dao.upsert(
        ReadRecord(bookName: '長夜將盡', readTime: 600, lastRead: now - 1000),
      );
      await dao.upsert(
        ReadRecord(bookName: 'audio:長夜將盡', readTime: 1200, lastRead: now),
      );
    });
    await pumpPage(tester);

    expect(find.text('長夜將盡'), findsNWidgets(2));
    expect(find.byIcon(Icons.headphones_outlined), findsOneWidget);
    expect(find.text('最近在讀'), findsNothing);
    expect(
      tester.getTopLeft(find.text('20 分鐘')).dy,
      lessThan(tester.getTopLeft(find.text('10 分鐘')).dy),
    );
    expect(find.text('累積閱讀時間'), findsNothing);
    // 總計 30 分鐘：讀 10 加聽 20。
    expect(find.text('30 分鐘', findRichText: true), findsOneWidget);
  });

  testWidgets('只有舊紀錄時自動展開第一組，也能手動收合', (tester) async {
    await readTenMinutes(tester, '長夜將盡');
    await pumpPage(tester);

    expect(find.text('長夜將盡'), findsOneWidget);
    final year = DateTime.fromMillisecondsSinceEpoch(3).year;
    final period = find.text('$year 年');
    final left = tester.getRect(period).left;
    expect(
      tester.getRect(find.text('長夜將盡')).left,
      left,
      reason: '展開的書名和段名同一條左緣',
    );
    await tester.tap(period);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (find.text('長夜將盡').evaluate().isEmpty) break;
      expect(tester.getRect(find.text('長夜將盡')).left, left);
    }
    await tester.pumpAndSettle();
    expect(find.text('長夜將盡'), findsNothing);
    expect(find.text('1 本'), findsOneWidget);
  });

  testWidgets('上一組收到一半時按著下一組，放開照樣展開', (tester) async {
    final now = DateTime(2026, 12, 27, 12);
    await tester.runAsync(() async {
      final dao = ReadRecordDao(db);
      for (final (name, day) in [
        ('去年的書', DateTime(2025, 6, 1, 12)),
        ('前年的書', DateTime(2024, 6, 1, 12)),
      ]) {
        await dao.recordReadActivity(
          bookName: name,
          startedAt: day,
          stoppedAt: day.add(const Duration(minutes: 5)),
        );
      }
    });
    await pumpPage(tester, now: () => now);
    expect(find.text('去年的書'), findsOneWidget);
    expect(find.text('前年的書'), findsNothing);
    final titles = find.text('1 本');
    expect(titles, findsNWidgets(2));
    await tester.tap(titles.first);
    await tester.pump(const Duration(milliseconds: 32));
    final finger = await tester.startGesture(tester.getCenter(titles.last));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('去年的書'), findsNothing);
    await finger.up();
    await tester.pumpAndSettle();
    expect(find.text('前年的書'), findsOneWidget);
  });

  testWidgets('別台重讀會把同一本移回最近，總計與已展開群組都保留', (tester) async {
    final now = DateTime.now();
    final dao = ReadRecordDao(db);
    await tester.runAsync(() async {
      for (final (name, days) in [('今日書', 0), ('舊書', 8), ('舊書二', 9)]) {
        await dao.upsert(
          ReadRecord(
            bookName: name,
            readTime: 600,
            lastRead: DateTime(
              now.year,
              now.month,
              now.day - days,
            ).millisecondsSinceEpoch,
          ),
        );
      }
    });
    await pumpPage(tester);
    expect(find.text('最近在讀'), findsOneWidget);
    expect(find.text('舊書'), findsNothing);
    expect(find.text('2 本'), findsOneWidget);
    await tester.tap(find.text('1 週前'));
    await tester.pumpAndSettle();
    expect(find.text('舊書'), findsOneWidget);
    await tester.runAsync(
      () => sync.apply({
        'phone-b': SyncRecord(
          time: 1,
          data: {
            'books': {
              '舊書': {'t': 1200, 'l': now.millisecondsSinceEpoch},
            },
            'days': <String, int>{},
          },
        ),
      }),
    );
    // 等同步後才有的總計；原本三本加起來也是 30 分鐘，不能等那個。
    await untilShown(tester, find.text('50 分鐘', findRichText: true));
    expect(find.text('舊書'), findsOneWidget);
    expect(find.text('30 分鐘'), findsOneWidget);
    expect(find.text('50 分鐘', findRichText: true), findsOneWidget);
    expect(find.text('1 本'), findsOneWidget);
    expect(find.text('舊書二'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('舊書')).dy,
      lessThan(tester.getTopLeft(find.text('1 週前')).dy),
    );
  });

  testWidgets('同步後重讀時不閃一格轉圈', (tester) async {
    await readTenMinutes(tester, '夜雨聽書');
    await pumpPage(tester);
    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(1200)}));
    // 一格一格看到新的時間出來為止，每一格都不該是轉圈。
    final updated = find.text('30 分鐘');
    await pumpUntil(tester, () {
      expect(find.byType(CircularProgressIndicator), findsNothing);
      return updated.evaluate().isNotEmpty;
    }, what: '加上別台的時間');
    expect(find.text('30 分鐘'), findsWidgets);
  });

  testWidgets('收到相同時長不重寫也不通知，有變更才寫入並通知畫面', (tester) async {
    final writesAtNotice = <int>[];
    void notified() => writesAtNotice.add(storage.writes);
    ReadStatsSync.applied.addListener(notified);
    addTearDown(() => ReadStatsSync.applied.removeListener(notified));
    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(60)}));
    final applied = ReadStatsSync.applied.value;
    expect(storage.writes, 1);

    final repeated = await tester.runAsync(
      () => sync.apply({'phone-b': otherPhone(60)}),
    );
    expect(repeated!.keys, ['phone-b']);
    expect(ReadStatsSync.applied.value, applied);
    expect(storage.writes, 1);

    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(90)}));
    expect(storage.writes, 2);
    expect(ReadStatsSync.applied.value, applied + 1);
    final stats = await tester.runAsync(
      () => ReadStatsSync.others(bases: storage),
    );
    expect(stats!.books['夜雨聽書']!.readTime, 90);

    const removed = {'phone-b': SyncRecord(time: 2, data: {}, deleted: true)};
    await tester.runAsync(() => sync.apply(removed));
    await tester.runAsync(() => sync.apply(removed));
    expect(storage.writes, 3);
    expect(writesAtNotice, [1, 2, 3]);
    final empty = await tester.runAsync(
      () => ReadStatsSync.others(bases: storage),
    );
    expect(empty!.books, isEmpty);
  });

  testWidgets('頁面關掉後收到同步不出錯', (tester) async {
    await pumpPage(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));

    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(60)}));
    await settleIo(tester);

    expect(tester.takeException(), isNull);
  });
}
