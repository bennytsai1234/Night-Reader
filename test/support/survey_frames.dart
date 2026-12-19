import 'package:flutter_test/flutter_test.dart';

const surveyTick = Duration(microseconds: 8333);
const surveyMaxFrames = 300;
const surveyTailFrames = 30;

/// 每格畫完判斷一次。長手勢先走完最低格數，最後一格達標也算完成。
class SurveyStop {
  SurveyStop(
    this.done, {
    this.minFrames = 20,
    this.maxFrames = surveyMaxFrames,
  });

  final bool Function() done;
  final int minFrames;
  final int maxFrames;
  int frames = 0;
  bool timedOut = false;

  bool call() {
    if (++frames < minFrames) return false;
    if (done()) return true;
    return timedOut = frames >= maxFrames;
  }

  /// 暖身、未選取的步驟與按鈕量測只推進畫面，不另外計算整頁工作量。
  Future<void> pump(
    WidgetTester tester,
    Future<void> Function(int)? onFrame,
  ) async {
    int? last;
    for (var i = 0; ; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await onFrame?.call(i);
      await tester.pump(surveyTick);
      if (last == null && call()) last = i + surveyTailFrames;
      if (i == last) return;
    }
  }
}
