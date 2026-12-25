import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 測試用的剪貼簿：複製的字寫到 [text]，貼上拿到的也是它；[copied] 依序
/// 記下 App 每次複製的字。
class TestClipboard {
  String? text;
  final List<String?> copied = [];
}

/// 把系統的剪貼簿換成 [TestClipboard]，這項測試結束就換回來。
TestClipboard useClipboard(WidgetTester tester) {
  final clipboard = TestClipboard();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    switch (call.method) {
      case 'Clipboard.setData':
        clipboard.text = (call.arguments as Map)['text'] as String?;
        clipboard.copied.add(clipboard.text);
      case 'Clipboard.getData':
        return clipboard.text == null ? null : {'text': clipboard.text};
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return clipboard;
}
