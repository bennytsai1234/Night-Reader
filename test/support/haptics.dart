import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 記下送往裝置的每一次震動，包含無參數的系統長按回饋。
List<Object?> recordHaptics(WidgetTester tester) {
  final vibrations = <Object?>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') vibrations.add(call.arguments);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return vibrations;
}
