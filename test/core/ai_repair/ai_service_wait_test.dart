import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_service_wait.dart';

void main() {
  final now = DateTime(2026, 12, 29, 23, 10, 5);

  test('還沒到時寫出幾點可以再試，隔天的帶日期，到了或沒有要求就照一般的說明', () {
    String at(DateTime? time) => aiInterruptedText(time, now: now);

    expect(at(DateTime(2026, 12, 29, 23, 40)), contains('要求 23:40 後再試'));
    expect(
      at(DateTime(2026, 12, 29, 23, 40, 20)),
      contains('23:41'),
      reason: '照寫的時間按，不會早了幾秒',
    );
    expect(at(DateTime(2026, 12, 30, 0, 10)), contains('12/30 00:10'));
    for (final none in [null, now, DateTime(2026, 12, 29, 22)]) {
      expect(at(none), 'AI 服務中斷，請稍後繼續或檢查服務設定');
    }
  });

  test('舊存檔沒有這一欄或寫壞了，當成沒有要求', () {
    for (final value in [null, '60', 0, -5, 1 << 62]) {
      expect(aiRetryAtFrom({aiRetryAtKey: value}), isNull);
    }
    expect(aiRetryAtFrom({aiRetryAtKey: now.millisecondsSinceEpoch}), now);
  });
}
