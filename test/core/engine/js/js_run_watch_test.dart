import 'dart:isolate';

import 'package:flutter_js/flutter_js.dart' show JsRunWatch;
import 'package:flutter_test/flutter_test.dart';

/// 一直在「正在跑」與「沒在跑」之間切換，同 worker 跑一段段規則 JS，直到被
/// 停掉。
void _toggle(int address) {
  final watch = JsRunWatch.fromAddress(address);
  while (true) {
    watch
      ..running(stopBy: 7, owner: 1)
      ..idle();
  }
}

void main() {
  test('stopBy read while the other isolate is writing is never 0', () async {
    final watch = JsRunWatch();
    addTearDown(watch.free);
    expect(watch.stopBy, isNull);

    final exited = ReceivePort();
    final writer = await Isolate.spawn(
      _toggle,
      watch.address,
      onExit: exited.sendPort,
    );
    // 至少讀一秒；電腦忙、兩種都還沒讀到時多等。
    final seen = <int?>{};
    final clock = Stopwatch()..start();
    while (clock.elapsedMilliseconds < 1000 ||
        seen.length < 2 && clock.elapsed < const Duration(seconds: 20)) {
      for (var i = 0; i < 100000; i++) {
        seen.add(watch.stopBy);
      }
    }
    writer.kill(priority: Isolate.immediate);
    await exited.first;
    exited.close();

    expect(seen, {null, 7});
  });
}
