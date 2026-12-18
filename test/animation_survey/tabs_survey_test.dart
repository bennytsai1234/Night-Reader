// 全 App 探索「換分頁」區（範例，其他區照這個寫）。
@Tags(['animation_survey'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';

import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'tabs';

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: tabs', (tester) async {
    Future<void> tapTab(String label) => tester.tap(
      find.descendant(
        of: find.byType(FloatingTabBar),
        matching: find.text(label),
      ),
    );

    await runSurvey(
      tester,
      steps: () async {
        // 發現已預建，我的首次進入才建立。六個方向都要核對出發與抵達。
        var i = 0;
        for (final (from, to) in [
          ('書架', '發現'),
          ('發現', '我的'),
          ('我的', '書架'),
          ('書架', '我的'),
          ('我的', '發現'),
          ('發現', '書架'),
        ]) {
          expect(tabSettled(tester, from), isTrue, reason: '應從$from 出發');
          i++;
          await surveyStep(
            tester,
            area: _area,
            key: 'tabs${i.toString().padLeft(2, '0')}',
            label: '點分頁：$from→$to',
            action: () => tapTab(to),
          );
          expect(tabSettled(tester, to), isTrue, reason: '$from→$to 未完成');
        }
      },
    );
  });
}
