import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';

/// 等網站等到時限、被叫醒時怎麼歸類（[RuleJsBudget.waitTimedOut]）：網路
/// isolate 的計時器和這裡的時鐘不是同一個，叫醒時這裡的時鐘可能還差一點。
void main() {
  tearDown(() => RuleJsBudget.clock = DateTime.now);

  test('等網站被這一段的時間叫醒，時鐘還差一點也算網站太慢', () async {
    var now = DateTime(2026, 12, 3);
    RuleJsBudget.clock = () => now;

    await expectLater(
      RuleJsBudget.limitStage(const Duration(seconds: 1), () async {
        final budget = RuleJsBudget.enter();
        try {
          expect(budget.beginWait(), const Duration(seconds: 1));
          // 網路 isolate 的計時器比這裡的時鐘早一毫秒醒來。
          now = now.add(const Duration(milliseconds: 999));
          budget.endWait();
          budget.waitTimedOut();
        } finally {
          budget.exit();
        }
      }),
      throwsA(isA<RuleJsStageTimeoutException>()),
    );
  });
}
