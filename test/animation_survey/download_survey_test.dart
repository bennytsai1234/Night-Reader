// 全 App 下載區的動畫儀表板探索（每個使用者操作一步）。
@Tags(['animation_survey'])
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/features/about/about_page.dart';
import 'package:night_reader/features/downloads/download_manager_page.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'download';
const _taskCount = 20;

/// 任務清單：第 0 本下載中、1–2 等待、3–5 暫停、6–7 失敗、其餘完成。
/// 每次開始都重排（下載服務是單例，上一輪的順序、刪除會留下來）。
DownloadTask _task(int i, int now) {
  final task = DownloadTask(
    bookUrl: 'https://www.example.com/book/$i/',
    bookName: '第 $i 本書：一個有點長的書名',
    totalCount: 300,
    successCount: i == 0 ? 120 : (i * 13) % 300,
    errorCount: i == 6 || i == 7 ? 3 : 0,
    status: switch (i) {
      0 => DownloadTask.statusDownloading,
      < 3 => DownloadTask.statusWaiting,
      < 6 => DownloadTask.statusPaused,
      < 8 => DownloadTask.statusFailed,
      _ => DownloadTask.statusCompleted,
    },
    lastUpdateTime: now - i * 60000,
    sortOrder: i,
  );
  // 失敗的書要有失敗原因，選單才會有「查看失敗原因」。
  if (i == 6 || i == 7) {
    task.setFailure(
      reason: '網路逾時',
      message: '第 ${i + 6} 章抓取失敗：連線逾時',
      chapterIndex: i + 5,
    );
  }
  return task;
}

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: download', (tester) async {
    // 下載服務是單例，建構時要讀 GetIt，得等 runSurvey 的 setUpApp 之後才能建。
    late DownloadService service;
    final now = DateTime(2026, 10, 21, 21).millisecondsSinceEpoch;

    void resetTasks() {
      service.tasks
        ..clear()
        ..addAll([for (var i = 0; i < _taskCount; i++) _task(i, now)]);
      service.update();
    }

    await runSurvey(
      tester,
      seed: () async {
        // 空資料庫先完成還原，避免稍後的回覆蓋過巡檢任務。
        service = DownloadService();
        await service.resumeRestoredDownloads();
        addTearDown(() {
          service.isDownloading = false;
          service.tasks.clear();
        });
        expect(service.tasks, isEmpty);
      },
      steps: () async {
        await rest(tester);
        // 模擬排程已在執行，避免繼續時真的抓取假書，讓等待中的任務變成失敗。
        expect(service.isScheduling, isFalse);
        expect(service.activeTaskUrls, isEmpty);
        service.isDownloading = true;
        resetTasks();
        final original = [...service.tasks];
        Finder control(String tip) => find.descendant(
          of: find.byKey(ValueKey(original.first.bookUrl)),
          matching: find.byTooltip(tip),
        );

        await surveyStep(
          tester,
          area: _area,
          key: 'download01',
          label: '點「我的」分頁',
          action: () => tester.tap(
            find.descendant(
              of: find.byType(FloatingTabBar),
              matching: find.text('我的'),
            ),
          ),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'download02',
          label: '點「關於夜讀」',
          action: () => tester.tap(find.text('關於夜讀')),
        );
        final queue = find.text('背景下載佇列');
        await showSurveyTarget(tester, queue);
        await surveyStep(
          tester,
          area: _area,
          key: 'download03',
          label: '點「背景下載佇列」，進佇列',
          action: () => tester.tap(queue),
        );
        expect(pageSettled(find.byType(DownloadManagerPage)), isTrue);

        // 下載中那本每秒抓完一章（同 DownloadExecutor 一章抓完時做的事），
        // 一共三次；進度只該重建那一列。
        const chapters = 3;
        final interval = surveyFrames(const Duration(seconds: 1));
        final task = service.tasks.first;
        final initial = task.successCount;
        var completed = 0;
        var verified = 0;
        void checkProgress() {
          expect(
            find.textContaining('${initial + completed} / ${task.totalCount} '),
            findsOneWidget,
          );
        }

        await surveyStep(
          tester,
          area: _area,
          key: 'download04',
          label: '下載中的書每秒抓完一章，進度更新三次',
          action: () async {},
          maxFrames: interval * chapters + surveyMaxFrames,
          onFrame: (frame) async {
            final elapsed = frame + 1;
            if (elapsed % interval != 0) return;
            final chapter = elapsed ~/ interval;
            if (chapter > chapters) return;
            completed = chapter;
            task.successCount++;
            task.lastUpdateTime = now + chapter * 1000;
            service.update();
          },
          // 每次更新畫完、該格計時結束後，才查畫面上的章數。
          until: () {
            if (verified != completed) {
              expect(completed, verified + 1);
              checkProgress();
              verified = completed;
            }
            return verified == chapters && surveyQuiet();
          },
        );
        expect(verified, chapters);

        await surveyStep(
          tester,
          area: _area,
          key: 'download05',
          label: '點下載中那本的「暫停」',
          action: () => tester.tap(control('暫停')),
        );
        expect(task.isPaused, isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'download06',
          label: '點那本的「繼續」',
          action: () => tester.tap(control('繼續')),
        );
        expect(task.isWaiting, isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'download07',
          label: '點頂部「⋯」，打開選單',
          action: () => tester.tap(find.byTooltip('更多')),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'download07b',
          label: '選「暫停全部」',
          action: () => tester.tap(find.text('暫停全部').last),
        );
        expect(service.isPaused, isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'download08',
          label: '點頂部「⋯」，打開選單',
          action: () => tester.tap(find.byTooltip('更多')),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'download08b',
          label: '選「繼續全部」',
          action: () => tester.tap(find.text('繼續全部').last),
        );
        expect(service.isPaused, isFalse);
        expect(original[2].isWaiting, isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'download09',
          label: '長按等待中的書，打開任務選單',
          action: () => tester.longPress(find.text('第 2 本書：一個有點長的書名')),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'download10',
          label: '選「上移」，任務排到前面',
          action: () => tester.tap(find.text('上移').last),
        );
        final reordered = [
          original[0],
          original[2],
          original[1],
          ...original.skip(3),
        ];
        expect(service.tasks, reordered);
        await surveyStep(
          tester,
          area: _area,
          key: 'download11',
          label: '長按失敗的書，打開任務選單',
          action: () => tester.longPress(find.text('第 6 本書：一個有點長的書名')),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'download12',
          label: '選「查看失敗原因」',
          action: () => tester.tap(find.text('查看失敗原因').last),
        );
        expect(find.text('下載失敗原因'), findsOneWidget);
        expect(find.text(original[6].lastErrorMessage!), findsOneWidget);
        await surveyStep(
          tester,
          area: _area,
          key: 'download13',
          label: '關閉失敗原因',
          action: () => goBack(tester),
        );
        expect(find.text('下載失敗原因'), findsNothing);
        await surveyStep(
          tester,
          area: _area,
          key: 'download14',
          label: '點頂部「⋯」，打開選單',
          action: () => tester.tap(find.byTooltip('更多')),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'download14b',
          label: '選「清除已完成」',
          action: () => tester.tap(find.text('清除已完成').last),
        );
        expect(service.tasks, reordered.take(8));
        await surveyStep(
          tester,
          area: _area,
          key: 'download15',
          label: '返回「關於夜讀」',
          action: () => goBack(tester),
        );
        expect(pageSettled(find.byType(AboutPage)), isTrue);

        await tester.runAsync(() async {});
        service.isDownloading = false;
        service.tasks.clear();
        service.update();
      },
    );
  });
}
