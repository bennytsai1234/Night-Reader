import 'dart:async';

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

/// 每 5 毫秒看一次，等到 [done] 成立；5 秒內沒等到 [what] 就算失敗。
Future<void> waitUntil(bool Function() done, [String what = '預期的狀態']) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('等不到$what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// 元件測試裡等到 [done] 成立：讀寫檔案與別的 isolate 要真實時間才做得完，每輪
/// 讓出 5 毫秒再畫一幀（推進 [frame]）。真實時間 10 秒內沒等到 [what] 就算失敗。
/// 假時間預設走得很慢，等的途中提示不會自己收掉；動畫要播完時，等到後再推進。
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  required String what,
  Duration frame = const Duration(milliseconds: 1),
}) async {
  final waited = Stopwatch()..start();
  while (!done()) {
    if (waited.elapsed > const Duration(seconds: 10)) fail('等不到$what');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(frame);
  }
}

/// 測試接手的倒數：[run] 裡建的不看真的時間、不會自己到期，只記下排了多久、
/// 停了沒有，要到期由測試按 [HeldTimer.fire]。查「多久做一次」「重新倒數」用
/// 它，不量真的秒數，結果不隨機器快慢變。
class HeldTimers {
  /// 給了 [only] 就只接手剛好這麼長的，其他的照常。
  HeldTimers({this.only});

  final Duration? only;
  final all = <HeldTimer>[];

  Iterable<HeldTimer> get active => all.where((timer) => timer.isActive);

  T run<T>(T Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        if (only != null && duration != only) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer = HeldTimer._(duration, callback);
        all.add(timer);
        return timer;
      },
    ),
  );
}

class HeldTimer implements Timer {
  HeldTimer._(this.duration, this._callback);

  final Duration duration;
  final void Function() _callback;

  @override
  bool isActive = true;

  @override
  int get tick => isActive ? 0 : 1;

  @override
  void cancel() => isActive = false;

  void fire() {
    isActive = false;
    _callback();
  }
}
