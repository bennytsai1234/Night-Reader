import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 在面板裡選好了：面板先開始收，下一格才套用 [apply]。
///
/// 換分組、換搜尋範圍會把底下整份清單換掉，和收起面板擠在同一格，按下去會
/// 慢一拍才動。底下的清單這一格還被面板蓋著，晚一格換看不出來。
void closeSheetThen(BuildContext context, VoidCallback apply) {
  Navigator.pop(context);
  SchedulerBinding.instance.endOfFrame.then((_) => apply());
}
