import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';

/// 面板與接著做的事期間，自動捲動停在原處。文字閱讀器與漫畫閱讀器共用。
class AutoPageHold {
  AutoPageHold(this._onChanged);

  /// 開始停住或放開時呼叫；閱讀頁拆掉後不再呼叫。
  final VoidCallback _onChanged;

  /// 正在開著的面板與接著做的事有幾件；面板裡可以再開一層，也可能還沒收完
  /// 又開下一個，全部結束才放開。
  int _count = 0;
  bool get active => _count > 0;

  /// 做 [work]（打開面板到關掉，連同選了之後接著做的事）的期間停住，做完、
  /// 取消或失敗都放開。那時還有別頁蓋著 [context] 這個閱讀器，就等它移走、
  /// 正文露出來才放開。
  Future<T> during<T>(BuildContext context, Future<T> Function() work) async {
    _count += 1;
    _onChanged();
    try {
      return await work();
    } finally {
      unawaited(_drop(context));
    }
  }

  Future<void> _drop(BuildContext context) async {
    if (context.mounted) await TransitionSettled.uncovered(context);
    _count -= 1;
    if (context.mounted) _onChanged();
  }
}
