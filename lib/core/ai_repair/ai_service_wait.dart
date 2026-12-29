import 'package:intl/intl.dart';

/// 找書、找廣告的進度裡，服務要求等到什麼時候（毫秒）。只存這個自己算的
/// 時間，不存服務的原話，那裡可能有帳戶資訊。
const String aiRetryAtKey = 'retryAt';

/// 讀回 [aiRetryAtKey]；舊存檔沒有、或寫壞了，都是 null。
DateTime? aiRetryAtFrom(Map<String, Object?> progress) =>
    switch (progress[aiRetryAtKey]) {
      final int ms when ms > 0 && ms <= _maxEpochMs =>
        DateTime.fromMillisecondsSinceEpoch(ms),
      _ => null,
    };

const int _maxEpochMs = 8640000000000000;

/// AI 服務中斷而暫停時，那一列寫什麼：服務要求等很久、還沒到時，寫出幾點
/// 可以再試。
String aiInterruptedText(DateTime? retryAt, {DateTime? now}) {
  final from = now ?? DateTime.now();
  if (retryAt == null || !retryAt.isAfter(from)) {
    return 'AI 服務中斷，請稍後繼續或檢查服務設定';
  }
  // 只寫到分鐘：進到下一分鐘，照寫的時間按繼續才不會早了幾秒。
  final time = retryAt.add(const Duration(seconds: 59));
  final sameDay =
      DateFormat.yMd().format(time) == DateFormat.yMd().format(from);
  return 'AI 服務要求 ${DateFormat(sameDay ? 'HH:mm' : 'M/d HH:mm').format(time)} 後再試，到時再繼續，或先換別的服務';
}
