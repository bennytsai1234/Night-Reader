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

void main() {
  late AppDatabase db;
  late Directory appDir;
  late PathProviderPlatform previous;
  late ReadStatsSync sync;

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
    sync = ReadStatsSync(
      settings: SyncSettings(prefs),
      bases: SyncBaseStorage(),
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

  Future<void> pumpPage(WidgetTester tester) async {
    final memory = ReadingStatsMemory();
    addTearDown(memory.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(body: ReadingStatsView(memory: memory)),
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

  testWidgets('開著的閱讀統計收到別台的時間後，不用重進就加上去', (tester) async {
    await readTenMinutes(tester, '夜雨聽書');
    await pumpPage(tester);
    expect(find.text('10 分鐘'), findsWidgets);

    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(1200)}));
    await settleIo(tester);
    expect(find.text('30 分鐘'), findsWidgets);

    // 別台再讀了、又多一本書。
    await tester.runAsync(
      () => sync.apply({
        'phone-b': otherPhone(1800),
        'phone-c': otherPhone(60, book: '山海經'),
      }),
    );
    await settleIo(tester);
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
    await tester.tap(find.text('$year 年'));
    await tester.pumpAndSettle();
    expect(find.text('長夜將盡'), findsNothing);
    expect(find.text('1 本'), findsOneWidget);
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
    await settleIo(tester);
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
    // 照 settleIo 的步驟一格一格看，每一格都不該是轉圈。
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
    }
    expect(find.text('30 分鐘'), findsWidgets);
  });

  testWidgets('內容沒變就不通知', (tester) async {
    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(60)}));
    final applied = ReadStatsSync.applied.value;

    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(60)}));

    expect(ReadStatsSync.applied.value, applied);
  });

  testWidgets('頁面關掉後收到同步不出錯', (tester) async {
    await pumpPage(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));

    await tester.runAsync(() => sync.apply({'phone-b': otherPhone(60)}));
    await settleIo(tester);

    expect(tester.takeException(), isNull);
  });
}
