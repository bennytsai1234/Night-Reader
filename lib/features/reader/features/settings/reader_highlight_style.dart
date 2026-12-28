import 'dart:ui';

import 'package:night_reader/shared/theme/app_style.dart';

/// 朗讀高亮與選字反白共用的顏色。[theme] 取目前風格的高亮色；
/// 其餘是固定色票。
enum ReaderHighlightColor {
  theme('跟隨主題', null),
  amber('琥珀', Color(0xFFFFC857)),
  blue('藍', Color(0xFF5AA9FF)),
  green('綠', Color(0xFF6CCB7A)),
  pink('粉', Color(0xFFFF7FAF)),
  gray('灰', Color(0xFF9E9E9E));

  const ReaderHighlightColor(this.label, this._color);

  final String label;
  final Color? _color;

  Color resolve(StylePalette palette) => _color ?? palette.highlight;

  /// 沒設定過或認不得時：灰（維護者自己讀書用的設定，2026-11-06）。
  static const ReaderHighlightColor defaultColor = gray;

  static ReaderHighlightColor parse(String? name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return defaultColor;
  }
}

/// 朗讀高亮的深淺（鋪底色的不透明度）。
abstract final class ReaderHighlightStrength {
  static const double min = 0.06;
  static const double max = StylePalette.maxHighlightStrength;
  static const double defaultValue = 0.5;

  static double normalize(double? value) {
    if (value == null || !value.isFinite) return defaultValue;
    return value.clamp(min, max).toDouble();
  }
}
