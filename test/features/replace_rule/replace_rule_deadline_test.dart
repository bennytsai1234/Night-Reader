import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/replace_rule/replace_rule_deadline.dart';

void main() {
  test('一章 500 條規則一條接一條，共用一個計時器', () {
    var timers = 0;
    var timeouts = 0;
    runZoned(
      () {
        final deadline = ReplaceRuleDeadline(() => timeouts++);
        for (var i = 0; i < 500; i++) {
          deadline.start(3000);
        }
        deadline.stop();
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          timers++;
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );
    expect(timers, 1);
    expect(timeouts, 0);
  });

  testWidgets('只有一條時照它的逾時停下', (tester) async {
    var timeouts = 0;
    ReplaceRuleDeadline(() => timeouts++).start(200);
    await tester.pump(const Duration(milliseconds: 199));
    expect(timeouts, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(timeouts, 1);
    await tester.pump(const Duration(seconds: 10));
    expect(timeouts, 1);
  });

  test('前面跑得快的不算進後面那條的時間', () async {
    final timedOut = Completer<void>();
    final deadline = ReplaceRuleDeadline(timedOut.complete);
    deadline.start(300);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final clock = Stopwatch()..start();
    deadline.start(300);
    await timedOut.future;
    expect(clock.elapsedMilliseconds, inInclusiveRange(290, 1500));
  });

  testWidgets('後面那條的逾時比較短，照短的停下', (tester) async {
    var timeouts = 0;
    final deadline = ReplaceRuleDeadline(() => timeouts++);
    deadline.start(3000);
    deadline.start(100);
    await tester.pump(const Duration(milliseconds: 100));
    expect(timeouts, 1);
  });

  testWidgets('套完之後不再逾時，下一章重新計時', (tester) async {
    var timeouts = 0;
    final deadline = ReplaceRuleDeadline(() => timeouts++);
    deadline.start(100);
    deadline.stop();
    await tester.pump(const Duration(seconds: 1));
    expect(timeouts, 0);
    deadline.start(100);
    await tester.pump(const Duration(milliseconds: 100));
    expect(timeouts, 1);
  });
}
