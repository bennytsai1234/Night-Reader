import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';

/// 提示框裡寫著 [label] 的按鈕按不按得下去，看讀屏拿到的狀態。
bool alertActionEnabled(WidgetTester tester, String label) =>
    tester.getSemantics(find.text(label).last).flagsCollection.isEnabled ==
    Tristate.isTrue;
