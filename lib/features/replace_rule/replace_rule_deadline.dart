import 'dart:async';

import 'package:night_reader/core/models/replace_rule.dart';

/// 替換規則在另一個 isolate 套用時，主 isolate 替正在跑的那一條計時：那個
/// isolate 每開始一條就說一聲（[start]），跑超過那條的逾時
/// （[ReplaceRule.timeoutOf]）就呼叫 [onTimeout]，由呼叫端結束那個 isolate。
/// 正則跑到一半只能這樣停下。
///
/// 規則可能有幾百條，每一章都從頭套一遍：一輪共用一個計時器，到點時已經
/// 換到後面的規則，就等完那條剩下的時間。
///
/// 試跑（`ReplaceRulePreview`）與閱讀器套用正文（內容轉換 worker）共用。
class ReplaceRuleDeadline {
  ReplaceRuleDeadline(this.onTimeout);

  final void Function() onTimeout;
  final Stopwatch _clock = Stopwatch()..start();
  Timer? _timer;

  /// 計時器什麼時候到點、是不是為了現在這條設的，都照 [_clock]。
  Duration _wakeAt = Duration.zero;
  bool _wakesForCurrent = false;

  /// 現在這條最晚跑到什麼時候。
  Duration _dueAt = Duration.zero;

  /// 開始套用一條規則：照它的逾時 [milliseconds] 重新計時。
  void start(int milliseconds) {
    final limit = Duration(milliseconds: milliseconds);
    _dueAt = _clock.elapsed + limit;
    if (_timer != null && _wakeAt <= _dueAt) {
      _wakesForCurrent = false;
    } else {
      _wakeAfter(limit);
    }
  }

  void _wakeAfter(Duration limit) {
    _timer?.cancel();
    _wakeAt = _clock.elapsed + limit;
    _wakesForCurrent = true;
    _timer = Timer(limit, () {
      _timer = null;
      final left = _dueAt - _clock.elapsed;
      if (_wakesForCurrent || left <= Duration.zero) {
        onTimeout();
      } else {
        _wakeAfter(left);
      }
    });
  }

  /// 規則都套完了，或那個 isolate 已經結束。
  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}

/// 閱讀器停用跑太久的規則時給讀者的提示，例如「替換規則「去廣告」執行太久，
/// 已停用」。
String replaceRuleDisabledNotice(ReplaceRule rule) {
  final name = rule.name.trim();
  return '替換規則${name.isEmpty ? '' : '「$name」'}執行太久，已停用';
}
