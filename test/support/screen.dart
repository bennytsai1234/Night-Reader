import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 這項測試的畫面是 [physicalSize] 個實體像素、每點 [ratio] 像素。
void useScreen(WidgetTester tester, Size physicalSize, double ratio) {
  tester.view.physicalSize = physicalSize;
  tester.view.devicePixelRatio = ratio;
  addTearDown(tester.view.reset);
}
