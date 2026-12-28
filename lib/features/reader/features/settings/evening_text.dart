import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';

/// 整晚慢慢變（ADR 0106）。只看當地鐘面，不累加計時器走過的時間。
abstract final class EveningText {
  static const _start = 20;
  static const _morning = 6;

  /// 用開始那一天認同一晚。只做日曆運算，跨月底、夏令時間也不扣 24 小時。
  static int? nightOf(DateTime now) {
    if (now.hour >= _morning && now.hour < _start) return null;
    final day = DateTime.utc(
      now.year,
      now.month,
      now.day - (now.hour < _morning ? 1 : 0),
    );
    return day.year * 10000 + day.month * 100 + day.day;
  }

  /// 20:00 素色、21:50 牛皮、23:40 燭光、01:30 深夜。每五分鐘一階，
  /// 先捨入到實際畫出的色值，相鄰兩階一樣就不用重做文字。
  static Color? colorAt(
    DateTime now,
    StylePalette palette, {
    int? manualNight,
  }) {
    final night = nightOf(now);
    if (palette.brightness != Brightness.dark ||
        night == null ||
        night == manualNight) {
      return null;
    }
    final minutes = (now.hour - _start) % 24 * 60 + now.minute;
    final step = minutes ~/ 5;
    final plain = AppStyle.plain.dark.readerText;
    final kraft = AppStyle.kraft.dark.readerText;
    final candle = NightTextStyle.candle.text;
    if (step < 22) return _mix(plain, kraft, step);
    if (step < 44) return _mix(kraft, candle, step - 22);
    return _mix(
      candle,
      _darkestOn(palette.readerBackground),
      (step - 44).clamp(0, 22),
    );
  }

  static Color _mix(Color a, Color b, int step) =>
      Color(Color.lerp(a, b, step / 22)!.toARGB32());

  /// 保留讀者選的紙。關掉純黑後紙較亮，從燭光往深夜找仍有同樣對比的最後一階。
  static Color _darkestOn(Color paper) {
    final midnight = NightTextStyle.midnight.text;
    if (paper == Colors.black) return midnight;
    final minimum = AppLayers.contrastRatio(midnight, Colors.black);
    final candle = NightTextStyle.candle.text;
    var low = 0, high = 22;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (AppLayers.contrastRatio(_mix(candle, midnight, mid), paper) >=
          minimum) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return _mix(candle, midnight, low);
  }
}
