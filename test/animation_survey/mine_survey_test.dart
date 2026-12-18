// 全 App 動畫儀表板探索的「我的」區（上半）：「我的」分頁，以及「外觀與主題」
// 的配色與動畫（風格、強調色、深淺、玻璃效果、換頁動畫）。換頁動畫每一種都選過，
// 再返回、進入一次，讓那一種的換頁看得到。下半在 `mine2_survey_test.dart`。
@Tags(['animation_survey'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:provider/provider.dart';

import '../support/app_harness.dart';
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
      // 起始深淺跟著本輪的系統亮度，兩輪選「深色」都能真的改變模式。
      prefs: {'themeMode': ThemeMode.system.name},
      steps: () async {
        final survey = SettingsSurvey(tester, 'mine', 'mine');
        final step = survey.step;
        final appearance = find.byType(AppearanceSettingsPage);
        await survey.open();
        expect(tabSettled(tester, '我的'), isTrue);
        await survey.row('進入外觀與主題', '外觀與主題');

        expect(pageSettled(appearance), isTrue);
        BuildContext context() => tester.element(survey.list);
        final settings = context().read<SettingsProvider>();
        final theme = context().read<ThemeSettingsProvider>();
        final other = dark ? theme.lightStyle : theme.darkStyle;
        expect(settings.themeMode, ThemeMode.system);
        expect(Theme.of(context()).brightness, brightness);
        // 風格：在目前深淺那一排（上面淺色、下面深色）六種各選一次，最後選回
        // 巡檢配色（淺色紙墨、深色素色）。改目前深淺用的風格才會從點擊處暈開。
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
          expect(dark ? theme.lightStyle : theme.darkStyle, other);
          expect((dark ? theme.darkStyle : theme.lightStyle).label, style);
        }
        for (final on in const ['關', '開']) {
          await survey.row('深色用純黑：$on', '深色用純黑');
          expect(theme.pureBlack, on == '開');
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
          expect(theme.accent.label, accent);
        }

        // 深淺：深色、淺色、跟隨系統（最後回到跟隨系統）。
        for (final (mode, label, expected) in [
          (ThemeMode.dark, '深色', Brightness.dark),
          (ThemeMode.light, '淺色', Brightness.light),
          (ThemeMode.system, '跟隨系統', brightness),
        ]) {
          final row = find.descendant(
            of: find.byType(GroupedCheckRow),
            matching: survey.text(label),
          );
          await survey.tap('深淺：選$label', row);
          expect(settings.themeMode, mode);
          expect(Theme.of(context()).brightness, expected);
        }

        // 玻璃效果：實色、通透、玻璃，最後回到霧面。
        for (final strength in const ['實色', '通透', '霧面']) {
          if (strength == '霧面') {
            // 新選項沿用獨立步號，保留既有換頁動畫的比對鍵。
            final glass = survey.text('玻璃');
            await survey.show(glass);
            await surveyStep(
              tester,
              area: 'mine',
              key: 'mine41b',
              label: '玻璃效果：選玻璃',
              action: () => tester.tap(glass),
            );
            expect(theme.glassStrength.label, '玻璃');
          }
          await survey.row('玻璃效果：選$strength', strength);
          expect(theme.glassStrength.label, strength);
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
          expect(theme.pageTransition.label, transition);
          await step('返回我的（$transition）', () => goBack(tester));
          expect(appearance, findsNothing);
          await survey.row('進入外觀與主題（$transition）', '外觀與主題');
          expect(pageSettled(appearance), isTrue);
          expect(AppPageTransition.of(context()).label, transition);
        }
        await step('返回我的', () => goBack(tester));
        expect(appearance, findsNothing);
      },
    );
  });
}
