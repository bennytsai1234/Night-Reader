// 全 App 探索「開 App 進場」區。進場本身是一步（在第一幀前掛上整個 App，
// 錄到書架的骨架換成內容、進場播完為止），書架 6 本。書架再加 20 本的在
// `launch2_survey_test.dart`：下載服務整個程序只有一份、開著建它時的資料庫，
// 同一個檔案裡第二個測試換了資料庫，它還寫舊的那個，所以一個檔一個測試。
@Tags(['animation_survey'])
library;

import 'package:flutter_test/flutter_test.dart';

import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'launch';

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: launch', (tester) async {
    await runSurvey(
      tester,
      launch: () => surveyLaunchStep(
        tester,
        _area,
        'launch01',
        '開 App：進場到內容出現',
        expectedBooks: 6,
      ),
      steps: () async {},
    );
  });
}
