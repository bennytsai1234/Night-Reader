import 'dart:isolate';

import 'package:flutter_js/flutter_js.dart' show JsRunWatch;
import 'package:flutter_test/flutter_test.dart';

/// 一直在「正在跑」與「沒在跑」之間切換，同 worker 跑一段段規則 JS。
void _toggle(int address) {
  final watch = JsRunWatch.fromAddress(address);
  final clock = Stopwatch()..start();
  while (clock.elapsedMilliseconds < 1000) {
    for (var i = 0; i < 1000; i++) {
      watch
        ..running(stopBy: 7, owner: 1)
        ..idle();
    }
  }
}

void main() {
  test('stopBy read while the other isolate is writing is never 0', () async {
    final watch = JsRunWatch();
    addTearDown(watch.free);
    expect(watch.stopBy, isNull);

    var writing = true;
    final writer = Isolate.run(() => _toggle(watch.address));
    final seen = <int?>{};
    while (writing) {
      for (var i = 0; i < 100000; i++) {
        seen.add(watch.stopBy);
      }
      await Future.any([
        writer.then((_) => writing = false),
        Future<void>.delayed(Duration.zero),
      ]);
    }

    expect(seen, {null, 7});
  });
}
