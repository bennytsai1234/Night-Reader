// 全 App 動畫儀表板探索的「我的」區（上半）：「我的」分頁，以及「外觀與主題」
// 的每個選項（風格、強調色、深淺、玻璃效果、換頁動畫）。換頁動畫每一種都選過，
// 再返回、進入一次，讓那一種的換頁看得到。下半在 `mine2_survey_test.dart`。
@Tags(['animation_survey'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';
import 'settings_survey.dart';

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: mine (appearance)', (tester) async {
    // 選回「跟隨系統」後，玻璃與換頁也要照本輪的深淺巡檢。
    final dark = surveyMode == 'dark';
    final brightness = dark ? Brightness.dark : Brightness.light;
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await runSurvey(
      tester,
      steps: () async {
        final survey = SettingsSurvey(tester, 'mine', 'mine');
        final step = survey.step;
        await survey.open();
        await survey.row('進入外觀與主題', '外觀與主題');

        // 風格：在目前深淺那一排（上面淺色、下面深色）六種各選一次，最後選回
        // 預設（淺色紙墨、深色素色）。改目前深淺用的風格才會從點擊處暈開。
        for (final style in [
          '竹青',
          '茶褐',
          '牛皮',
          '豆綠',
          if (dark) '紙墨' else '素色',
          if (dark) '素色' else '紙墨',
        ]) {
          final cells = survey.text(style);
          await survey.tap(
            '${dark ? '深色' : '淺色'}風格：選$style',
            dark ? cells.last : cells.first,
          );
        }
        for (final on in const ['關', '開']) {
          await survey.row('深色用純黑：$on', '深色用純黑');
        }

        // 強調色：十三種各開一次選單、選一次；最後選回跟隨主題。
        for (final accent in const [
          '朱紅',
          '胭脂',
          '琥珀',
          '茶金',
          '黃',
          '竹綠',
          '青綠',
          '天藍',
          '石青',
          '藕荷',
          '灰',
          '墨',
          '跟隨主題',
        ]) {
          await survey.row('強調色：開選單', '強調色');
          await survey.top('強調色：選$accent', accent);
        }

        // 深淺：深色、淺色、跟隨系統（最後回到跟隨系統）。
        for (final mode in const ['深色', '淺色', '跟隨系統']) {
          await survey.row('深淺：選$mode', mode);
        }

        expect(Theme.of(tester.element(survey.list)).brightness, brightness);

        // 玻璃效果：實色、通透，最後回到霧面。
        for (final strength in const ['實色', '通透', '霧面']) {
          await survey.row('玻璃效果：選$strength', strength);
        }

        // 換頁動畫：七種各選一次，返回我的、再進入外觀與主題，讓這一種的換頁看得到。
        for (final transition in const [
          '上浮',
          '平移',
          '滑入',
          '推進',
          '覆蓋',
          '縮放',
          '展開',
        ]) {
          await survey.row('換頁動畫：開選單', '換頁動畫');
          await survey.top('換頁動畫：選$transition', transition);
          await step('返回我的（$transition）', () => goBack(tester));
          await survey.row('進入外觀與主題（$transition）', '外觀與主題');
        }
        await step('返回我的', () => goBack(tester));
      },
    );
  });
}
