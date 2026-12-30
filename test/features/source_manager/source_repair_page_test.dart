import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/features/source_manager/ai_repair/source_repair_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_ai.dart';

BookSource _s(String name) =>
    BookSource(bookSourceUrl: 'https://$name.example', bookSourceName: name);

SourceRepairBatch _batch(List<(String, RepairOutcome?)> rows) {
  final batch = SourceRepairBatch(
    sources: [for (final (name, _) in rows) _s(name)],
    service: testAiService,
  );
  for (var i = 0; i < rows.length; i++) {
    batch.items[i]
      ..outcome = rows[i].$2
      ..detail = '說明 ${rows[i].$1}';
  }
  return batch;
}

Future<void> _pump(WidgetTester tester, SourceRepairBatch batch) async {
  // 清單只建畫面上的列：畫面拉高，整頁都建出來。
  tester.view
    ..physicalSize = const Size(400, 2400)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: SourceRepairPage(
        run: BatchRepairRun(
          batch,
          title: '修復異常書源',
          work: BackgroundWork(platform: null),
        ),
        autoStart: false,
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('確認期間新增失效書源，仍只刪除開框時列出的那一個', (tester) async {
    final deleted = <String>[];
    final batch = SourceRepairBatch(
      sources: [_s('甲'), _s('乙')],
      service: testAiService,
      delete: (urls, _) async {
        deleted.addAll(urls);
        return urls;
      },
    )..stage = RepairStage.done;
    batch.items.first.outcome = RepairOutcome.siteGone;
    await _pump(tester, batch);
    await tester.pumpAndSettle();
    await tester.tap(find.text('刪除這 1 個'));
    await tester.pumpAndSettle();
    expect(find.text('刪除 1 個書源？'), findsOneWidget);
    batch.items.last.outcome = RepairOutcome.siteGone;
    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    expect(deleted, [_s('甲').bookSourceUrl]);
    expect(batch.goneLeft.single.source.bookSourceName, '乙');
  });

  for (final (outcome, name) in [
    (RepairOutcome.siteGone, '網站不在了'),
    (RepairOutcome.notFixed, '沒修好'),
  ]) {
    testWidgets('按著刪除鈕時$name的又多一個，放開照樣有反應', (tester) async {
      final unstable = outcome == RepairOutcome.notFixed;
      final batch = _batch([('甲', outcome), ('乙', null), ('丙', null)])
        ..stage = RepairStage.repairing;
      if (unstable) {
        for (final item in batch.items) {
          item.source.bookSourceGroup = unstableSourceGroupTag;
        }
      }
      await _pump(tester, batch);
      await tester.pump(const Duration(seconds: 1));
      final finger = await tester.startGesture(
        tester.getCenter(find.text('刪除這 1 個')),
      );
      await tester.pump(const Duration(milliseconds: 150));
      batch.items[1].outcome = outcome;
      batch.stop();
      await tester.pump();
      expect(find.text('刪除這 2 個'), findsOneWidget);
      await finger.up();
      await tester.pumpAndSettle();
      expect(find.text('刪除 2 個書源？'), findsOneWidget);
    });

    testWidgets('$name的又多一個，組標題和「已刪除幾個」還是原本那一列', (tester) async {
      final batch = _batch([
        ('甲', outcome),
        ('乙', outcome),
        ('丙', null),
        ('丁', null),
      ])..stage = RepairStage.repairing;
      if (outcome == RepairOutcome.notFixed) {
        for (final item in batch.items) {
          item.source.bookSourceGroup = unstableSourceGroupTag;
        }
      }
      batch.items.first.deleted = true;
      await _pump(tester, batch);
      await tester.pump(const Duration(seconds: 1));
      Element rowOf(String text) => tester.element(
        find.ancestor(
          of: find.textContaining(text),
          matching: find.byType(GroupedRow),
        ),
      );
      final heading = rowOf(' · 1');
      final deleted = rowOf('已刪除 1 個');
      batch.items[2].outcome = outcome;
      batch.stop();
      await tester.pump();
      expect(rowOf(' · 2'), same(heading));
      expect(rowOf('已刪除 1 個'), same(deleted));
    });
  }

  testWidgets('刪除失敗保留原項目並可再試', (tester) async {
    var attempts = 0;
    final batch = SourceRepairBatch(
      sources: [_s('甲')],
      service: testAiService,
      delete: (urls, _) async {
        if (++attempts == 1) throw StateError('寫入失敗');
        return urls;
      },
    )..stage = RepairStage.done;
    batch.items.single.outcome = RepairOutcome.siteGone;
    await _pump(tester, batch);
    await tester.pumpAndSettle();
    Future<void> confirm() async {
      await tester.tap(find.text('刪除這 1 個'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('刪除'));
      await tester.pumpAndSettle();
    }

    await confirm();
    expect(find.textContaining('刪除失敗'), findsOneWidget);
    expect(batch.goneLeft, hasLength(1));
    expect(batch.isEditing, isFalse);
    await confirm();
    expect(attempts, 2);
    expect(batch.goneLeft, isEmpty);
  });

  testWidgets('修復結果的取消在左、刪除在右，確認才刪除列出的書源', (tester) async {
    final deleted = <String>[];
    final batch = SourceRepairBatch(
      sources: [_s('甲'), _s('乙')],
      service: testAiService,
      delete: (urls, _) async {
        deleted.addAll(urls);
        return urls;
      },
    )..stage = RepairStage.done;
    batch.items.first.outcome = RepairOutcome.siteGone;
    batch.items.last.outcome = RepairOutcome.healthy;
    await _pump(tester, batch);
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('刪除這 1 個');
    expect(find.text('無法復原'), findsOneWidget);
    expect(
      tester.getCenter(find.text('取消')).dx,
      lessThan(tester.getCenter(find.text('刪除')).dx),
    );
    await tap('取消');
    expect(deleted, isEmpty);
    await tap('刪除這 1 個');
    await tap('刪除');
    expect(deleted, [_s('甲').bookSourceUrl]);
    expect(find.text('網站不在了的 1 個已刪除'), findsOneWidget);
  });

  testWidgets('整批結束時保留已列出的結果，舊的操作淡出中不能再按', (tester) async {
    final batch = _batch([('甲', RepairOutcome.aiFixed), ('乙', null)])
      ..stage = RepairStage.repairing;
    await _pump(tester, batch);
    expect(find.text('修好了 · 1'), findsOneWidget);
    expect(find.text('暫停').hitTestable(), findsOneWidget);
    batch.stop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('修好了 · 1'), findsOneWidget);
    expect(find.text('暫停'), findsOneWidget);
    expect(find.text('暫停').hitTestable(), findsNothing);
    expect(find.text('完成'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('暫停'), findsNothing);
    expect(find.text('完成').hitTestable(), findsOneWidget);
  });

  testWidgets('a finished batch groups the sources by what happened', (
    tester,
  ) async {
    final batch = _batch([
      ('甲', RepairOutcome.aiFixed),
      ('乙', RepairOutcome.shared),
      ('丙', RepairOutcome.siteGone),
      ('丁', RepairOutcome.notFixed),
      ('戊', RepairOutcome.healthy),
    ])..stage = RepairStage.done;

    await _pump(tester, batch);

    expect(find.text('修好了 · 2'), findsOneWidget);
    expect(find.text('網站不在了 · 1'), findsOneWidget);
    expect(find.text('刪除這 1 個'), findsOneWidget);
    expect(find.textContaining('停用'), findsNothing, reason: '網站不在了只給刪除');
    expect(find.text('沒修好 · 1'), findsOneWidget);
    expect(find.text('重新校驗就沒問題了'), findsOneWidget);
    expect(find.text('沒問題 1 個'), findsOneWidget, reason: '不修 0 個不寫');
    expect(find.text('完成'), findsOneWidget);
  });

  testWidgets('修好上百個時，進場換上內容的每一幀只建幾列', (tester) async {
    tester.view
      ..physicalSize = const Size(400, 850)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final batch = _batch([
      for (var i = 0; i < 100; i++) ('書源$i', RepairOutcome.aiFixed),
    ])..stage = RepairStage.done;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const Scaffold(),
      ),
    );
    var rows = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is GroupedRow) rows++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => SourceRepairPage(
          run: BatchRepairRun(
            batch,
            title: '修復異常書源',
            work: BackgroundWork(platform: null),
          ),
          autoStart: false,
        ),
      ),
    );
    final perFrame = <int>[];
    for (var i = 0; i < 180; i++) {
      rows = 0;
      await tester.pump(const Duration(milliseconds: 16));
      perFrame.add(rows);
    }
    debugOnRebuildDirtyWidget = previous;
    expect(find.text('書源0'), findsOneWidget);
    expect(perFrame, everyElement(lessThanOrEqualTo(3)), reason: '$perFrame');
  });

  testWidgets('an unexpected error is visible', (tester) async {
    final batch = _batch([('甲', RepairOutcome.notTried)])
      ..stage = RepairStage.done
      ..failedStage = RepairStage.checking
      ..errorMessage = '校驗服務無法啟動';

    await _pump(tester, batch);
    expect(find.text('修復中斷'), findsOneWidget);
    expect(find.text('校驗服務無法啟動'), findsOneWidget);
    expect(find.text('沒輪到'), findsOneWidget);
  });

  testWidgets('while the AI works the sites being repaired are listed with '
      'their latest step', (tester) async {
    final batch = _batch([('甲', null), ('乙', RepairOutcome.healthy)])
      ..stage = RepairStage.repairing
      ..stageDone = 0
      ..stageTotal = 1;
    final working = batch.items.first;
    working.session =
        AiRepairSession(source: working.source, service: testAiService)
          ..job.steps.add(
            AiRepairStep(
              '第 2 輪',
              detail: 'AI 改了搜尋，試抓中…',
              kind: AiRepairStepKind.round,
            ),
          );

    await _pump(tester, batch);

    expect(find.text('正在修 · 1'), findsOneWidget);
    expect(find.text('AI 改了搜尋，試抓中…'), findsOneWidget);
    expect(find.text('0／1 個網站'), findsOneWidget);
    expect(find.text('暫停'), findsOneWidget);
    expect(find.text('結束'), findsOneWidget);
  });

  testWidgets('sources not worth repairing are listed by name in their own '
      'cards; tapping one shows why', (tester) async {
    final batch = _batch([
      ('甲', RepairOutcome.skipped),
      ('乙', RepairOutcome.aiUnfixable),
      ('丙', RepairOutcome.healthy),
    ])..stage = RepairStage.done;

    await _pump(tester, batch);

    expect(find.text('不用修'), findsOneWidget);
    expect(find.text('AI 之前修不好'), findsOneWidget);
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsOneWidget);
    expect(find.text('說明 甲'), findsNothing, reason: '原因點開才看');

    await tester.tap(find.text('甲'));
    await tester.pumpAndSettle();
    expect(find.text('說明 甲'), findsOneWidget);
  });

  testWidgets('after deleting, the gone sites fold into one line, also when '
      'the page is opened again', (tester) async {
    final batch = _batch([
      ('甲', RepairOutcome.siteGone),
      ('乙', RepairOutcome.siteGone),
    ])..stage = RepairStage.done;
    for (final item in batch.items) {
      item.deleted = true;
    }

    await _pump(tester, batch);

    expect(find.text('網站不在了的 2 個已刪除'), findsOneWidget);
    expect(find.text('甲'), findsNothing);
    expect(find.text('刪除這 2 個'), findsNothing);
  });

  testWidgets('while a batch is paused, repairing other sources starts anew; '
      'the same ones, or repairing the abnormal ones again, go back to it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    // 沒設定 AI 服務：開新的一批會先問要不要設定，看得出走了哪一條路。
    final settings = AiRepairSettings(await SharedPreferences.getInstance());
    Future<void> press(
      BatchRepairRun paused,
      List<BookSource> sources,
      String title,
    ) async {
      final repairs = RepairRuns(newEndsPaused: true);
      expect(repairs.adopt(paused), isTrue);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => openSourceRepair(
                context,
                sources,
                title: title,
                settings: settings,
                runs: repairs,
              ),
              child: const Text('按下去'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('按下去'));
      await tester.pumpAndSettle();
    }

    BatchRepairRun paused(String title) => BatchRepairRun.paused(
      _batch([('甲', RepairOutcome.healthy), ('乙', null)]),
      title: title,
      file: PausedWorkFile('test_repair'),
      work: BackgroundWork(platform: null),
    );

    await press(paused('AI 修復 2 個書源'), [_s('甲'), _s('丙')], 'AI 修復 2 個書源');
    expect(find.byType(SourceRepairPage), findsNothing);
    expect(find.text('還沒設定 AI 服務。'), findsOneWidget);

    await press(paused('AI 修復 2 個書源'), [_s('乙'), _s('甲')], 'AI 修復 2 個書源');
    expect(find.byType(SourceRepairPage), findsOneWidget);

    // 修好的已經不是異常了，還是同一批。
    await press(paused('修復異常書源'), [_s('乙')], '修復異常書源');
    expect(find.byType(SourceRepairPage), findsOneWidget);
  });
}
