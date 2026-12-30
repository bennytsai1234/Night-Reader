import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 在面板裡選好了：面板先開始收，下一格才套用 [apply]。
///
/// 換分組、換搜尋範圍會把底下整份清單換掉，和收起面板擠在同一格，按下去會
/// 慢一拍才動。底下的清單這一格還被面板蓋著，晚一格換看不出來。
///
/// [context] 是面板自己的；[apply] 收到面板上緣在畫面的哪個高度，從那裡以下
/// 的內容還要好幾格才會露出來。
void closeSheetThen(
  BuildContext context,
  void Function(double sheetTop) apply,
) {
  final sheet = context.findRenderObject()! as RenderBox;
  final top = sheet.localToGlobal(Offset.zero).dy;
  Navigator.pop(context);
  SchedulerBinding.instance.endOfFrame.then((_) => apply(top));
}
