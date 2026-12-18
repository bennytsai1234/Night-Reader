// 全 App 動畫儀表板探索的「我的」區（下半）：閱讀偏好、朗讀與語音、閱讀
// 紀錄（含統計）、備份與同步、關於夜讀（含背景下載佇列）。上半（外觀與主題）在
// `mine_survey_test.dart`。不碰會連網、會開系統分享或選檔、會刪資料的項目。
@Tags(['animation_survey'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/features/bookmarks/reading_stats_view.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';

import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';
import 'settings_survey.dart';

/// 數值步進列的「加」鍵（按的是那一列，不是畫面上別列的）。
Finder _plus(String label) => find.descendant(
  of: find.ancestor(
    of: find.text(label),
    matching: find.byType(NumberStepperRow),
  ),
  matching: find.byIcon(Icons.add_rounded),
);

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: mine (reading, tts, stats, about)', (tester) async {
    await runSurvey(
      tester,
      steps: () async {
        final survey = SettingsSurvey(tester, 'mine2', 'minez');
        final step = survey.step;
        // 先定位該卡片再找末列的恢復預設，不能靠全畫面的列序號。
        Future<void> reset(String label, Finder anchor) async {
          await survey.show(anchor);
          await survey.tap(
            label,
            find.descendant(
              of: find
                  .ancestor(of: anchor, matching: find.byType(GroupedSection))
                  .first,
              matching: find.widgetWithText(GroupedRow, '恢復預設'),
            ),
          );
        }

        await survey.open();
        await survey.row('進入閱讀偏好', '閱讀偏好');
        await step(
          '向上捲動閱讀偏好',
          () => tester.fling(survey.list, const Offset(0, -700), 3000),
        );
        await step(
          '向下捲回閱讀偏好頂部',
          () => tester.fling(survey.list, const Offset(0, 900), 3000),
        );
        await survey.tap('字號：加', _plus('字號'));
        await survey.tap('標題字號：加', _plus('標題字號'));
        await survey.tap('行高：加', _plus('行高'));
        await survey.tap('字距：加', _plus('字距'));
        await survey.tap('段距：加', _plus('段距'));
        await survey.tap('章節間距：加', _plus('章節間距'));
        await survey.tap('首行縮排：加', _plus('首行縮排'));
        await reset('排版：恢復預設', survey.text('字號'));
        await survey.tap('每行字數：加', _plus('每行字數'));
        await survey.row('左右對齊：切換', '左右對齊');
        await survey.tap('上邊距：加', _plus('上邊距'));
        await survey.tap('下邊距：加', _plus('下邊距'));
        await survey.tap('頁尾位置：加', _plus('頁尾位置'));
        await reset('版面：恢復預設', survey.text('每行字數'));
        await survey.row('隱藏系統狀態列：切換', '隱藏系統狀態列');
        // 頁首左側：九種資訊項目各選一次，最後選回不顯示。
        for (final item in const [
          '時間',
          '書名',
          '章節名稱',
          '章節序號',
          '本章進度',
          '全書進度',
          '電量',
          '電量（含圖示）',
          '不顯示',
        ]) {
          await survey.row('頁首左側：開選單', '頁首左側');
          await survey.top('頁首左側：選$item', item);
        }
        await survey.tap('自動翻頁速度：加', _plus('速度'));
        for (final mode in const ['簡轉繁', '繁轉簡', '不轉換']) {
          await survey.row('繁簡轉換：選$mode', mode);
        }
        // 點擊區域：九格中的五格各換一種功能（中央格換成朗讀），再把左上角換回喚起選單。
        for (final (cell, action) in const [
          (0, '下一頁'),
          (1, '上一頁'),
          (2, '下一章'),
          (3, '上一章'),
          (4, '朗讀'),
          (0, '喚起選單'),
        ]) {
          final grid = find.byType(GridView).last;
          await survey.show(grid);
          await step(
            '點擊區域第${cell + 1}格：開選單',
            () => tester.tap(
              find
                  .descendant(of: grid, matching: find.byType(PressInk))
                  .at(cell),
            ),
          );
          await survey.top('點擊區域第${cell + 1}格：選$action', action);
        }
        await reset('點擊區域：恢復預設', find.byType(GridView).last);
        await survey.row('音量鍵翻頁：切換', '音量鍵翻頁');
        await step('返回我的（離開閱讀偏好）', () => goBack(tester));

        // ---------- 朗讀與語音 ----------
        await survey.row('進入朗讀與語音', '朗讀與語音');
        await survey.tap('語速：加', _plus('語速'));
        await survey.tap('音調：加', _plus('音調'));
        await survey.row('語音引擎：開選單', '語音引擎');
        await survey.top('語音引擎：選系統預設', '系統預設');
        await step('返回我的（離開朗讀與語音）', () => goBack(tester));

        // ---------- 閱讀統計 ----------
        // 測試資料庫裡還沒有閱讀紀錄，統計頁只會是空的；放一筆固定代號的紀錄（書是
        // 書架上的「夜雨聽書」），統計頁才有列可點、可進書籍詳情。
        await tester.runAsync(
          () => getIt<ReadRecordDao>().upsert(
            ReadRecord(
              id: 1,
              bookName: '夜雨聽書',
              readTime: 1234,
              lastRead: DateTime.now().millisecondsSinceEpoch,
            ),
          ),
        );
        await survey.row('進入閱讀紀錄', '閱讀紀錄');
        // 進入閱讀紀錄預設已在統計。先切到書籤，再量真正切回統計的過程。
        final stats = find.byType(ReadingStatsView);
        expect(stats, findsOneWidget);
        await tester.tap(find.text('書籤').last);
        await rest(tester);
        expect(stats, findsNothing);
        expect(surveyQuiet(), isTrue);
        await survey.top('切到統計', '統計');
        expect(stats, findsOneWidget);
        await survey.tap(
          '點第一筆閱讀紀錄',
          find
              .descendant(of: survey.list, matching: find.byType(GroupedRow))
              .first,
        );
        await step('返回閱讀紀錄', () => goBack(tester));
        await step('返回我的（離開閱讀紀錄）', () => goBack(tester));

        // ---------- 備份與同步（建立備份、還原會開系統分享與選檔，不碰） ----------
        await survey.row('進入備份與同步', '備份與同步');
        await step('返回我的（離開備份與同步）', () => goBack(tester));

        // ---------- 關於夜讀 ----------
        await survey.row('進入關於夜讀', '關於夜讀');
        await survey.row('開源許可證', '開源許可證');
        await step('返回關於夜讀（許可證）', () => goBack(tester));
        await survey.row('免責聲明：開', '免責聲明');
        await survey.top('免責聲明：我已閱讀並知曉', '我已閱讀並知曉');
        await survey.row('隱私說明', '隱私說明');
        await step('返回關於夜讀（隱私）', () => goBack(tester));
        await survey.row('權限', '權限');
        await step('返回關於夜讀（權限）', () => goBack(tester));
        await survey.row('更新紀錄', '更新紀錄');
        await step('返回關於夜讀（更新紀錄）', () => goBack(tester));
        await survey.row('崩潰日誌', '崩潰日誌');
        // 清除日誌的確認框沒有日誌時開不出來（那顆鈕停用），這裡不列。
        await step('返回關於夜讀（崩潰日誌）', () => goBack(tester));
        await survey.row('App 日誌', 'App 日誌');
        await step('返回關於夜讀（App 日誌）', () => goBack(tester));
        await survey.row('進入背景下載佇列', '背景下載佇列');
        await step('返回關於夜讀（下載佇列）', () => goBack(tester));
        // 自動更新：三種模式各選一次，最後選回自動檢查。
        for (final mode in const ['不自動', 'Wi-Fi 下自動下載', '自動檢查']) {
          await survey.row('自動更新：開選單', '自動更新');
          await survey.top('自動更新：選$mode', mode);
        }
        await survey.row('接收測試版更新：切換', '接收測試版更新');
        await survey.row('啟動時檢查書架更新：切換', '啟動時檢查書架更新');
        await survey.row('清除網頁資料：開確認', '清除網頁資料');
        await survey.top('清除網頁資料：取消', '取消');
        await step('返回我的（離開關於夜讀）', () => goBack(tester));
      },
    );
  });
}
