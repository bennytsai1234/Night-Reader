// 全 App 探索「開 App 進場（書架 26 本）」區：書架比 `launch_survey_test.dart`
// 多 20 本，其餘一樣。
@Tags(['animation_survey'])
library;

import 'package:flutter_test/flutter_test.dart';

import '../support/app_harness.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'launch2';

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: launch with 20 more books', (tester) async {
    await runSurvey(
      tester,
      launch: () async {
        // 書架上再多 20 本（upsert，重跑與暖身不會重複加）。
        await tester.runAsync(() => seedMoreBooks(20));
        await surveyLaunchStep(
          tester,
          _area,
          'launch02',
          '開 App（書架 26 本）：進場到內容出現',
        );
      },
      steps: () async {},
    );
  });
}
