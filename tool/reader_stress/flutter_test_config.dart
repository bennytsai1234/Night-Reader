import 'dart:async';
import 'dart:ui' show TimingsCallback;

import 'package:flutter_test/flutter_test.dart';

import '../../test/flutter_test_config.dart' as project;

// 排版泵的字數成本已固定，但 BudgetGovernor 還會從引擎的真實幀耗時扣除
// 非排版工作。截圖的 runAsync 會讓這批回報在掀紙中途送達。固定時鐘一律
// 沿用沒有實機回報時的 120 Hz 預算，不讓測試機負載改變下一幀的交付量。
class _FixedBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  void addTimingsCallback(TimingsCallback callback) {}

  @override
  void removeTimingsCallback(TimingsCallback callback) {}
}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  if (const int.fromEnvironment('READER_FIXED_LAYOUT_COST') > 0) {
    _FixedBinding();
  }
  await project.testExecutable(testMain);
}
