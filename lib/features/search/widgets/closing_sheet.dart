import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 在面板裡選好了：面板先開始收，下一格才套用 [apply]。
///
/// 換分組、換搜尋範圍會把底下整份清單換掉，和收起面板擠在同一格，按下去會
/// 慢一拍才動。底下的清單這一格還被面板蓋著，晚一格換看不出來。
///
/// [context] 是面板自己的；[apply] 收到正在收的面板，它上緣以下的內容還要好
/// 幾格才會露出來。
void closeSheetThen(
  BuildContext context,
  void Function(ClosingSheet sheet) apply,
) {
  late final RenderBox box;
  context.visitAncestorElements((element) {
    if (element.widget is! BottomSheet) return true;
    box = element.findRenderObject()! as RenderBox;
    return false;
  });
  final sheet = ClosingSheet._(
    ModalRoute.of(context)!.animation!,
    height: box.size.height,
    screen: MediaQuery.sizeOf(context).height,
  );
  Navigator.pop(context);
  SchedulerBinding.instance.endOfFrame.then((_) => apply(sheet));
}

/// 正在往下收的面板。
class ClosingSheet {
  ClosingSheet._(
    this.animation, {
    required this._height,
    required this._screen,
  });

  /// 推動它的動畫；在它的通知裡讀 [top]，就是這一格要畫的位置。
  final Animation<double> animation;
  final double _height;
  final double _screen;

  /// 上緣在畫面的哪個高度；圓角外露出來的那一塊也算露出來了。
  double get top =>
      _screen -
      _height * AppMotion.sheetCurve.transform(animation.value) +
      AppRadius.xl;
}
