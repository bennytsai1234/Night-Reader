import 'package:flutter_test/flutter_test.dart';

/// 讓檔案、資料庫與 isolate 的工作在真實時間完成，再把結果畫出來：每一輪
/// 等 [wait] 再推一幀，共 [rounds] 輪。
Future<void> settleIo(
  WidgetTester tester, {
  int rounds = 5,
  Duration wait = const Duration(milliseconds: 20),
}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(wait));
    await tester.pump();
  }
}

/// 每 5 毫秒看一次，等到 [done] 成立；[limit] 內沒等到 [what] 就算失敗。
Future<void> waitUntil(
  bool Function() done, {
  Duration limit = const Duration(seconds: 5),
  String what = '預期的狀態',
}) async {
  final deadline = DateTime.now().add(limit);
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('等不到$what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
