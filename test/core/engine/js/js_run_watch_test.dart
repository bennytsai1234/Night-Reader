import 'dart:isolate';

import 'package:flutter_js/flutter_js.dart' show JsRunWatch;
import 'package:flutter_test/flutter_test.dart';

/// 一直在「正在跑」與「沒在跑」之間切換，同 worker 跑一段段規則 JS，直到被
/// 停掉。每種停留的時間長短不一：一直用同一個節奏寫，讀的那邊可能每次都剛好
/// 碰到同一種。
void _toggle(int address) {
  final watch = JsRunWatch.fromAddress(address);
  var spun = 0;
  while (true) {
    for (var hold = 0; hold < 64; hold++) {
      watch.running(stopBy: 7, owner: 1);
      for (var i = 0; i < hold; i++) {
        spun += watch.owner;
      }
      watch.idle();
      for (var i = 0; i < hold; i++) {
        spun += watch.owner;
      }
    }
    if (spun < 0) return;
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
