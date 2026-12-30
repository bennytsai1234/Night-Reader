import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_failure.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/features/downloads/download_manager_page.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../../support/app_harness.dart';
import '../../support/drag_reorder.dart';
import '../../support/screenshot.dart';
import '../../support/download_manager.dart';
import '../../support/settle_io.dart';

class _PauseSettings extends InMemorySharedPreferencesStore {
  _PauseSettings() : super.empty();

  bool writable = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      writable && await super.setValue(valueType, key, value);
}

/// 下載服務是單例，整個檔只載入一次（第二次不會再通知載入完成）。
DownloadService? _service;

Future<DownloadService> loadService(WidgetTester tester) async {
  if (_service case final service?) return service;
  late DownloadService service;
  await tester.runAsync(() async {
    await setUpApp();
    service = await openDownloadService();
  });
  return _service = service;
}

void main() {
  testWidgets('下載進度只重建對應任務與摘要', (tester) async {
    setUpScreenshot(tester);
    final service = await loadService(tester);
    final downloading = DownloadTask(
      bookUrl: 'https://books.example/1',
      bookName: '下載中的書',
      totalCount: 100,
      successCount: 1,
      status: DownloadTask.statusDownloading,
    );
    service.tasks.addAll([
      downloading,
      DownloadTask(
        bookUrl: 'https://books.example/2',
        bookName: '等待中的書',
        totalCount: 100,
        status: DownloadTask.statusWaiting,
      ),
    ]);
    service.update();
    await pumpDownloadManager(tester, service);
    await tester.pumpAndSettle();
    final rebuilt = <Widget>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element.widget);
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    downloading.successCount = 2;
    downloading.lastUpdateTime = DateTime(
      2026,
      10,
      21,
      21,
    ).millisecondsSinceEpoch;
    service.update();
    await tester.pumpAndSettle();

    expect(find.text('2 / 100 章'), findsOneWidget);
    expect(
      rebuilt.whereType<Text>().where((text) => text.data == '等待中的書'),
      isEmpty,
      reason: '另一個任務沒有改變，不應跟著進度重建',
    );
    expect(rebuilt.whereType<GlassNavHeader>(), isEmpty);
    expect(rebuilt.whereType<DownloadManagerPage>(), isEmpty);
    debugOnRebuildDirtyWidget = previous;
    downloading
      ..errorCount = 1
      ..setFailure(
        reason: DownloadFailure.unreachable.reason,
        message: DownloadFailure.unreachable.message,
      );
    service.update();
    await tester.pumpAndSettle();
    expect(find.text('2 / 100 章  1 章失敗 · 連不上網站'), findsOneWidget);
    expect(find.text('正在下載…'), findsOneWidget);
    expect(find.byTooltip('重試'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    service.tasks.clear();
  });

  testWidgets('任務換順序時每一列都不重建，選單照新的位置', (tester) async {
    setUpScreenshot(tester);
    final service = await loadService(tester);
    service.isDownloading = true;
    service.tasks.addAll([
      for (var i = 1; i <= 6; i++)
        DownloadTask(
          bookUrl: 'https://books.example/$i',
          bookName: '換位的書$i',
          totalCount: 100,
          status: DownloadTask.statusWaiting,
        ),
    ]);
    addTearDown(() {
      service.tasks.clear();
      service.isDownloading = false;
    });
    service.update();
    await pumpDownloadManager(tester, service);
    await tester.pumpAndSettle();
    final rebuilt = <String?>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget case final Text text) rebuilt.add(text.data);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    service.tasks.insert(0, service.tasks.removeAt(1));
    service.update();
    await tester.pumpAndSettle();
    debugOnRebuildDirtyWidget = previous;
    expect(
      tester.getTopLeft(find.text('換位的書2')).dy,
      lessThan(tester.getTopLeft(find.text('換位的書1')).dy),
    );
    expect(rebuilt.where((text) => text?.startsWith('換位的書') ?? false), isEmpty);

    // 換到最上面的不能再上移：點了選單還在。
    await (await pickUp(tester, tester.getCenter(find.text('換位的書2')))).up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('上移'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('上移'), findsOneWidget);
    expect(service.tasks.first.bookName, '換位的書2');
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    // 被擠到第二個的可以。
    await (await pickUp(tester, tester.getCenter(find.text('換位的書1')))).up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('上移'));
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(service.tasks.first.bookName, '換位的書1');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  group('長按直接拖著排', () {
    /// 佇列裡有任務一、任務二……，打開佇列頁。
    Future<DownloadService> open(WidgetTester tester, int count) async {
      setUpScreenshot(tester);
      final service = await loadService(tester);
      service.isDownloading = true;
      service.tasks.addAll([
        for (var i = 1; i <= count; i++)
          DownloadTask(
            bookUrl: 'https://books.example/$i',
            bookName: '任務$i',
            totalCount: 100,
            status: DownloadTask.statusPaused,
            sortOrder: i - 1,
          ),
      ]);
      await tester.runAsync(() async {
        final db = getIt<AppDatabase>();
        await db.customStatement('DELETE FROM download_tasks');
        for (final task in service.tasks) {
          await getIt<DownloadDao>().upsert(task);
        }
      });
      service.update();
      await pumpDownloadManager(tester, service);
      await tester.pumpAndSettle();
      addTearDown(() {
        service
          ..tasks.clear()
          ..isDownloading = false;
      });
      return service;
    }

    Offset rowOf(WidgetTester tester, String name) =>
        tester.getCenter(find.text(name));
    List<String> names(DownloadService service) => [
      for (final task in service.tasks) task.bookName,
    ];

    testWidgets('拖到後面、拖到前面，順序存進資料庫', (tester) async {
      final service = await open(tester, 4);
      await dragToReorder(
        tester,
        rowOf(tester, '任務1'),
        rowOf(tester, '任務3') + const Offset(0, 8),
      );
      expect(names(service), ['任務2', '任務3', '任務1', '任務4']);
      await tester.pumpAndSettle();
      await dragToReorder(
        tester,
        rowOf(tester, '任務4'),
        rowOf(tester, '任務2') - const Offset(0, 8),
      );
      await tester.pumpAndSettle();
      expect(names(service), ['任務4', '任務2', '任務3', '任務1']);
      expect(rowOf(tester, '任務4').dy, lessThan(rowOf(tester, '任務2').dy));
      final stored = (await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return getIt<DownloadDao>().getAll();
      }))!..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      expect([for (final task in stored) task.bookName], names(service));
    });

    for (final drag in [true, false]) {
      testWidgets('${drag ? '拖動' : '上移'}沒存進去，畫面回到原位並說明原因', (tester) async {
        final service = await open(tester, 3);
        final db = getIt<AppDatabase>();
        await tester.runAsync(
          () => db.customStatement('PRAGMA query_only = ON'),
        );
        addTearDown(() => db.customStatement('PRAGMA query_only = OFF'));
        final before = rowOf(tester, '任務3');
        if (drag) {
          await dragToReorder(
            tester,
            before,
            rowOf(tester, '任務1') - const Offset(0, 8),
          );
        } else {
          await (await pickUp(tester, before)).up();
          await tester.pumpAndSettle();
          await tester.tap(find.text('上移'));
        }
        await settleIo(tester);
        await tester.pumpAndSettle();
        expect(find.textContaining('調整下載順序失敗'), findsOneWidget);
        expect(names(service), ['任務1', '任務2', '任務3']);
        expect(rowOf(tester, '任務3').dy, moreOrLessEquals(before.dy));
        final stored = await tester.runAsync(getIt<DownloadDao>().getAll);
        expect([for (final task in stored!) task.bookName], names(service));

        await tester.runAsync(
          () => db.customStatement('PRAGMA query_only = OFF'),
        );
        await tester.tap(find.text('重試'));
        await settleIo(tester);
        await tester.pumpAndSettle();
        expect(
          names(service),
          drag ? ['任務3', '任務1', '任務2'] : ['任務1', '任務3', '任務2'],
        );
      });
    }

    testWidgets('拖到一半有任務下載完被清掉，照鄰居放', (tester) async {
      final service = await open(tester, 5);
      final from = rowOf(tester, '任務1');
      final gesture = await pickUp(tester, from);
      await moveFinger(tester, gesture, from, rowOf(tester, '任務4'));
      service.tasks.removeWhere((task) => task.bookName == '任務2');
      service.update();
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(names(service), ['任務3', '任務4', '任務1', '任務5']);
    });

    testWidgets('沒移動就放開，開那個任務的選單；左滑刪除照舊', (tester) async {
      final service = await open(tester, 3);
      final gesture = await pickUp(tester, rowOf(tester, '任務2'));
      expect(find.text('上移'), findsNothing, reason: '還按著');
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.tap(find.text('下移'));
      await tester.pumpAndSettle();
      expect(names(service), ['任務1', '任務3', '任務2']);
      final before = rowOf(tester, '任務3');
      await tester.drag(find.text('任務3'), const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(rowOf(tester, '任務3').dx, lessThan(before.dx - 40));
    });

    testWidgets('任務很多時拖到下緣會自動捲', (tester) async {
      final service = await open(tester, 30);
      final from = rowOf(tester, '任務1');
      final gesture = await pickUp(tester, from);
      await moveFinger(tester, gesture, from, const Offset(180, 830));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(names(service).indexOf('任務1'), greaterThan(12));
    });
  });

  testWidgets('沒有任務時，空狀態停在頁首下緣到底部的同一個比例', (tester) async {
    setUpScreenshot(tester);
    tester.view.padding = FakeViewPadding(
      top: 59 * tester.view.devicePixelRatio,
      bottom: 34 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.reset);
    final service = await loadService(tester);
    service.tasks.clear();
    service.update();
    await pumpDownloadManager(tester, service);
    await tester.pumpAndSettle();
    final state = find.byType(AppStateView);
    final context = tester.element(state);
    final inset = MediaQuery.paddingOf(context);
    final area = inset.deflateRect(Offset.zero & MediaQuery.sizeOf(context));
    expect(inset.top, greaterThan(59 + AppGlass.buttonSize));
    expect(
      tester
          .getRect(
            find.descendant(of: state, matching: find.byType(Column)).first,
          )
          .center
          .dy,
      closeTo(area.top + area.height * AppStateView.centerAt, 0.5),
    );
  });

  testWidgets('清除已完成只移除完成紀錄，說明下載內容保留', (tester) async {
    setUpScreenshot(tester);
    final service = await loadService(tester);
    for (var i = 1; i <= 3; i++) {
      service.tasks.add(
        DownloadTask(
          bookUrl: 'https://books.example/$i',
          bookName: '任務$i',
          totalCount: 10,
          successCount: i < 3 ? 10 : 2,
          status: i < 3
              ? DownloadTask.statusCompleted
              : DownloadTask.statusPaused,
        ),
      );
    }
    addTearDown(service.tasks.clear);
    await tester.runAsync(() async {
      for (final task in service.tasks) {
        await getIt<DownloadDao>().upsert(task);
      }
    });
    service.update();
    await pumpDownloadManager(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除已完成'));
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect([for (final task in service.tasks) task.bookName], ['任務3']);
    expect(find.text('已清除 2 筆完成紀錄，下載內容保留'), findsOneWidget);
  });

  testWidgets('暫停全部沒記下來仍立即停住，重試只補存設定', (tester) async {
    setUpScreenshot(tester);
    final service = await loadService(tester);
    final original = SharedPreferencesStorePlatform.instance;
    final settings = _PauseSettings();
    SharedPreferencesStorePlatform.instance = settings;
    service.tasks.add(
      DownloadTask(bookUrl: 'https://books.example/pause', bookName: '測試書'),
    );
    addTearDown(() async {
      SharedPreferencesStorePlatform.instance = original;
      service.tasks.clear();
      if (service.isPaused) await service.togglePause();
    });
    await pumpDownloadManager(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暫停全部'));
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(service.isPaused, isTrue);
    expect(find.textContaining('儲存暫停設定失敗'), findsOneWidget);
    settings.writable = true;
    await tester.tap(find.text('重試'));
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(service.isPaused, isTrue);
    expect(
      (await settings.getAll())['flutter.${PreferKey.downloadsPausedAll}'],
      isTrue,
    );
  });

  for (final action in ['暫停', '刪除任務', '清除已完成']) {
    testWidgets('$action寫入失敗不報成功，原任務留在畫面，能再試一次', (tester) async {
      setUpScreenshot(tester);
      final service = await loadService(tester);
      service.isDownloading = true;
      final db = getIt<AppDatabase>();
      final task = DownloadTask(
        bookUrl: 'https://books.example/write',
        bookName: '測試書',
        totalCount: 10,
        successCount: action == '清除已完成' ? 10 : 2,
        status: action == '清除已完成'
            ? DownloadTask.statusCompleted
            : DownloadTask.statusWaiting,
      );
      service.tasks.add(task);
      addTearDown(() async {
        service.tasks.clear();
        service.isDownloading = false;
        await db.customStatement('PRAGMA query_only = OFF');
        await db.downloadDao.deleteByUrl(task.bookUrl);
      });
      await tester.runAsync(() async {
        await db.downloadDao.upsert(task);
        await db.customStatement('PRAGMA query_only = ON');
      });
      await pumpDownloadManager(tester, service);
      await tester.pumpAndSettle();
      if (action == '暫停') {
        await tester.tap(find.byTooltip('暫停'));
      } else {
        await tester.tap(
          action == '清除已完成' ? find.byTooltip('更多') : find.text('測試書'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(action));
      }
      await settleIo(tester);
      await tester.pumpAndSettle();
      expect(find.text('測試書'), findsOneWidget);
      expect(find.textContaining('失敗：資料庫存取失敗'), findsOneWidget);
      expect(find.text('復原'), findsNothing);
      expect(find.textContaining('已清除'), findsNothing);
      await tester.runAsync(
        () => db.customStatement('PRAGMA query_only = OFF'),
      );
      await tester.tap(find.text('重試'));
      await settleIo(tester);
      await tester.pumpAndSettle();
      final rows = (await tester.runAsync(db.downloadDao.getAll))!
          .where((t) => t.bookUrl == task.bookUrl);
      if (action == '暫停') {
        expect(rows.single.isPaused, isTrue);
        expect(find.byTooltip('繼續'), findsOneWidget);
      } else {
        expect(rows, isEmpty);
        expect(find.text('沒有背景下載任務'), findsOneWidget);
        expect(
          find.text(action == '刪除任務' ? '復原' : '已清除 1 筆完成紀錄，下載內容保留'),
          findsOneWidget,
        );
      }
    });
  }

  testWidgets('離開清單後暫停才回報失敗，保留任務且不在已關閉的頁面顯示提示', (tester) async {
    setUpScreenshot(tester);
    final service = await loadService(tester);
    final db = getIt<AppDatabase>();
    final task = DownloadTask(
      bookUrl: 'https://books.example/late',
      bookName: '測試書',
    );
    late Completer<void> release;
    late Future<void> transaction;
    service.isDownloading = true;
    service.tasks.add(task);
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      service.isDownloading = false;
      service.tasks.clear();
      await db.customStatement('PRAGMA query_only = OFF');
      await db.downloadDao.deleteByUrl(task.bookUrl);
    });
    await tester.runAsync(() async {
      await db.downloadDao.upsert(task);
      final locked = Completer<void>();
      release = Completer<void>();
      transaction = db.transaction(() async {
        // 測試庫以 BEGIN IMMEDIATE 取得寫入權，開始交易後才切成唯讀。
        await db.customStatement('PRAGMA query_only = ON');
        locked.complete();
        await release.future;
      });
      await Future.any([locked.future, transaction]);
    });
    await pumpDownloadManager(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('暫停'));
    expect(task.isPaused, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    release.complete();
    await tester.runAsync(() => transaction);
    await settleIo(tester);
    expect(tester.takeException(), isNull);
    expect(task.isWaiting, isTrue);
  });

  testWidgets('進度與短原因同列，批次重試略過已移除的書，刪除任務可復原', (tester) async {
    setUpScreenshot(tester);
    final service = await loadService(tester);
    // 重試會叫排程開跑；這個測試只看排回佇列，不真的下載。
    service.isDownloading = true;
    DownloadTask failed(String url, String name) =>
        DownloadTask(
          bookUrl: url,
          bookName: name,
          totalCount: 120,
          successCount: 12,
          errorCount: 15,
          status: DownloadTask.statusFailed,
        )..setFailure(
          reason: DownloadFailure.unreachable.reason,
          message: DownloadFailure.unreachable.message,
          chapterIndex: 26,
        );
    final removed =
        DownloadTask(
          bookUrl: 'https://books.example/removed',
          bookName: '已移除的書',
          status: DownloadTask.statusFailed,
        )..setFailure(
          reason: DownloadFailure.bookRemoved.recordedReason,
          message: DownloadFailure.bookRemoved.message,
        );
    service.tasks.addAll([
      failed('https://books.example/a', '甲書'),
      removed,
      failed('https://books.example/b', '乙書'),
    ]);
    service.update();
    final theme = buildAppTheme(AppStyle.kraft, Brightness.light);
    await pumpDownloadManager(tester, service, theme: theme);
    await tester.pumpAndSettle();

    final line = tester
        .widget<DragOverflowText>(
          find.ancestor(
            of: find.text('12 / 120 章  下載失敗 · 連不上網站').first,
            matching: find.byType(DragOverflowText),
          ),
        )
        .child;
    expect(line.maxLines, 1);
    final span = line.textSpan! as TextSpan;
    expect(
      span.style!.color,
      AppChrome.of(tester.element(find.byType(DownloadManagerPage)))
          .sectionText,
    );
    expect(span.children!.last.style!.color, AppPalette.rust);
    expect(find.text('下載失敗 · 書已移除'), findsOneWidget);
    expect(find.byTooltip('刪除任務'), findsOneWidget);
    expect(find.byTooltip('重試'), findsNWidgets(2));
    await tester.tap(find.text('甲書'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看失敗原因'));
    await tester.pumpAndSettle();
    // 只寫一句原因，不列書名、章節與章數。
    expect(find.text('下載失敗原因'), findsOneWidget);
    expect(find.text(DownloadFailure.unreachable.message), findsOneWidget);
    expect(find.text('第 27 章'), findsNothing);
    expect(find.text('甲書'), findsOneWidget, reason: '只有列上那一個');
    await tester.tap(find.text('關閉'));
    await tester.pumpAndSettle();

    // 讀屏聚焦到列上的重試鈕也點得了。
    final semantics = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.bySemanticsLabel('重試').first),
      isSemantics(isButton: true, isEnabled: true, hasTapAction: true),
    );
    semantics.dispose();

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重試失敗的'));
    await tester.pumpAndSettle();

    expect(service.tasks.where((t) => t.isWaiting).length, 2);
    expect(
      service.tasks
          .where((t) => t.isWaiting)
          .every((t) => t.failureSummary() == null),
      isTrue,
    );
    expect(removed.isFailed, isTrue);
    await tester.tap(find.byTooltip('刪除任務'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(service.tasks.map((t) => t.bookName), ['甲書', '乙書']);
    expect(find.text('已刪除任務'), findsOneWidget);
    await tester.tap(find.text('復原'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(
      service.tasks[1].lastErrorReason,
      DownloadFailure.bookRemoved.recordedReason,
    );
    expect(find.byTooltip('刪除任務'), findsOneWidget);
    service.isDownloading = false;
    await tester.pumpWidget(const SizedBox.shrink());
    service.tasks.clear();
  });
  testWidgets('往左滑過六成刪掉任務，提示可「復原」，任務回到原本的位置', (tester) async {
    setUpScreenshot(tester);
    final service = await loadService(tester);
    service.isDownloading = true;
    DownloadTask task(String name, int status) => DownloadTask(
      bookUrl: 'https://books.example/$name',
      bookName: name,
      totalCount: 10,
      successCount: status == DownloadTask.statusCompleted ? 10 : 3,
      status: status,
    );
    service.tasks
      ..clear()
      ..addAll([
        task('甲書', DownloadTask.statusPaused),
        task('乙書', DownloadTask.statusCompleted),
        task('丙書', DownloadTask.statusPaused),
      ]);
    service.update();
    await pumpDownloadManager(tester, service);
    await tester.pumpAndSettle();

    // 已完成的任務以前刪了什麼都不說；現在也有提示與「復原」。
    await tester.drag(find.text('乙書'), const Offset(-700, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('乙書'), findsNothing);
    expect(service.tasks.map((t) => t.bookName), ['甲書', '丙書']);
    expect(find.text('已刪除任務'), findsOneWidget);

    await tester.tap(find.text('復原'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(service.tasks.map((t) => t.bookName), ['甲書', '乙書', '丙書']);
    expect(service.tasks[1].isCompleted, isTrue);
    expect(service.tasks[1].successCount, 10);
    expect(find.text('乙書'), findsOneWidget);

    service.isDownloading = false;
    await tester.pumpWidget(const SizedBox.shrink());
    service.tasks.clear();
  });
}
