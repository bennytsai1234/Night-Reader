import 'package:flutter_test/flutter_test.dart';

import 'survey_frames.dart';

void main() {
  test('最低格數可以超過一般上限，達標當格優先於逾時', () {
    var checks = 0;
    final stop = SurveyStop(() => ++checks == 1, minFrames: 360);
    for (var i = 1; i < 360; i++) {
      expect(stop(), isFalse);
    }
    expect(checks, 0);
    expect(stop(), isTrue);
    expect(stop.timedOut, isFalse);
  });

  testWidgets('延長下載取樣到第 660 格才完成，仍推完後面 30 格', (tester) async {
    var count = 0;
    final stop = SurveyStop(() => count == 660, maxFrames: 660);
    await stop.pump(tester, (i) async {
      count = i + 1;
    });
    expect(stop.frames, 660);
    expect(stop.timedOut, isFalse);
    expect(count, 690);
  });

  testWidgets('停止後不再判斷，尾段才達標仍算逾時', (tester) async {
    var count = 0;
    final stop = SurveyStop(() => count > 300);
    await stop.pump(tester, (i) async {
      count = i + 1;
    });
    expect(stop.timedOut, isTrue);
    expect(stop.frames, 300);
    expect(count, 330);
  });
}
