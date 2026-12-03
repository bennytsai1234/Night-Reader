import 'dart:ffi';
import 'dart:io';

import 'binding/js_context_ref.dart';

/// JavaScriptCore 的兩個私有函式（`JSContextRefPrivate.h`）。測試換成假的：
/// 桌面與 Android 沒有 JavaScriptCore。
final class JscExecutionTimeLimitNatives {
  const JscExecutionTimeLimitNatives({required this.set, this.clear});

  /// `JSContextGroupSetExecutionTimeLimit`：`callback` 傳 null 時，時限到就
  /// 無條件停下正在跑的 JS。
  final void Function(
    Pointer group,
    double limit,
    Pointer callback,
    Pointer context,
  ) set;

  /// `JSContextGroupClearExecutionTimeLimit`；函式庫沒有匯出時是 null，改用
  /// `limit = double.infinity` 清除（JavaScriptCore 自己的 noTimeLimit）。
  final void Function(Pointer group)? clear;
}

/// 這個 isolate 裡所有活著的 JavaScriptCore 執行環境共用的執行時限
/// （ADR 0087）：時限到就停下正在跑的 JS，不必等看門狗換掉整條書源 isolate。
/// 時限設在 context group 上，每個執行環境有自己的 group。
abstract final class JscExecutionTimeLimit {
  /// 時限最短給多少秒。JavaScriptCore 的看門狗是牆上的時鐘、以毫秒排程，
  /// 0 秒不一定會觸發；要立刻停下時（規則碰到上限）用這個。
  static const double minimumSeconds = 0.001;

  /// JavaScriptCore 停下時截止時間最多還剩多久仍算時限到了：它的看門狗以
  /// 毫秒排程，可能比截止時間早一點觸發。剩更多時丟出的 Symbol 是規則自己的。
  static const Duration earlyTolerance = Duration(milliseconds: 250);

  /// 測試換成假的；null 時用系統的 JavaScriptCore，只有 iOS 與 macOS 有。
  static JscExecutionTimeLimitNatives? nativesOverride;

  static final Set<Pointer> _groups = <Pointer>{};

  /// 時限的絕對截止時間（[Stopwatch] 的微秒），和 [apply] 一起更新：規則
  /// 跑到一半才建的執行環境（巢狀規則）一註冊就照剩下的時間設。
  static final Stopwatch _clock = Stopwatch()..start();
  static int? _deadline;

  static JscExecutionTimeLimitNatives? get _natives {
    if (nativesOverride case final natives?) return natives;
    if (!Platform.isIOS && !Platform.isMacOS) return null;
    try {
      final set = jSContextGroupSetExecutionTimeLimit;
      if (set == null) return null;
      return JscExecutionTimeLimitNatives(
        set: set,
        clear: jSContextGroupClearExecutionTimeLimit,
      );
    } on ArgumentError {
      // 函式庫載入不了（沒用到規則 JS 的測試）：退回看門狗。
      return null;
    }
  }

  /// 函式庫有沒有匯出時限的函式；沒有時規則只靠看門狗。
  static bool get supported => _natives != null;

  static void register(Pointer group) {
    _groups.add(group);
    final deadline = _deadline;
    if (deadline != null) {
      _apply(
        group,
        Duration(microseconds: deadline - _clock.elapsedMicroseconds),
      );
    }
  }

  /// 現在還剩多少時間；沒有時限是 null。讀 JavaScriptCore 的例外之前先用
  /// [apply]（null）清掉時限，讀完再照這個時間裝回去。
  static Duration? get remaining {
    final deadline = _deadline;
    return deadline == null
        ? null
        : Duration(microseconds: deadline - _clock.elapsedMicroseconds);
  }

  /// 先從活著的集合移除，再釋放 context group：不對已釋放的那個設時限。
  static void unregister(Pointer group) => _groups.remove(group);

  /// 這個執行環境要進 JavaScriptCore 跑下一段 script 之前呼叫：JavaScriptCore
  /// 的看門狗每次進 VM 都從設定的秒數重新起算，照絕對截止時間剩下的時間
  /// 重設，一條規則分成很多段 eval 時才不會每段各拿一份。
  static void arm(Pointer group) {
    final deadline = _deadline;
    if (deadline == null) return;
    _apply(
      group,
      Duration(microseconds: deadline - _clock.elapsedMicroseconds),
    );
  }

  /// 這個 isolate 裡活著的執行環境都套用同一個時限：現在起再過 [remaining]
  /// 就停下，null 是清掉。每個 runtime 有自己的 context group。
  static void apply(Duration? remaining) {
    _deadline = remaining == null
        ? null
        : _clock.elapsedMicroseconds + remaining.inMicroseconds;
    final natives = _natives;
    if (natives == null) return;
    for (final group in _groups) {
      _apply(group, remaining);
    }
  }

  static void _apply(Pointer group, Duration? remaining) {
    final natives = _natives;
    if (natives == null) return;
    if (remaining == null) {
      final clear = natives.clear;
      if (clear != null) {
        clear(group);
      } else {
        natives.set(group, double.infinity, nullptr, nullptr);
      }
      return;
    }
    var seconds = remaining.inMicroseconds / Duration.microsecondsPerSecond;
    if (!(seconds >= minimumSeconds)) seconds = minimumSeconds;
    natives.set(group, seconds, nullptr, nullptr);
  }
}
