import 'package:flutter/material.dart';

/// Typography scale tokens — 夜讀 (Yè Dú)
class AppTextStyles {
  AppTextStyles._();

  /// [style] 的一行字在目前的系統字級下多高。
  static double lineHeightOf(BuildContext context, TextStyle style) =>
      MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;

  /// 放進固定 [height] 高的地方（頁首的標題、同一列的搜尋框）的字樣：字放大
  /// 到一行比 [height] 高時先收緊行高，收到 [_tightest] 還放不下才縮字，字照樣
  /// 置中、不被裁掉；放得下時不變。
  static TextStyle fitLine(
    BuildContext context,
    TextStyle style, {
    required double height,
  }) {
    if (lineHeightOf(context, style) <= height) return style;
    final fontSize = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    final tight = height / fontSize;
    if (tight >= _tightest) return style.copyWith(height: tight);
    return style.copyWith(
      fontSize: style.fontSize! * tight / _tightest,
      height: _tightest,
    );
  }

  /// 行高比這個還小時，字的上下緣會畫到行外面。
  static const double _tightest = 1.15;

  /// 單行輸入框的提示字最多幾行：字放大後一行放不下時可以換到 [lines] 行，
  /// 一般字級照舊一行（null）。可以換行時輸入框要一起給
  /// `maintainHintSize: false`，填了字以後提示字才不會繼續占高度。
  static int? hintLines(BuildContext context, int lines) =>
      MediaQuery.textScalerOf(context).scale(1) > 1 ? lines : null;

  /// 正文、資訊列與介面文字的標點字型（`assets/fonts/NightReaderPunct-*.ttf`，由同目錄
  /// `generate_punct_font.py` 從 Noto Sans CJK TC 產生）。
  ///
  /// 只收「，。、；：！？」的繁中置中字形、改為教育部位置的「」『』
  /// （直筆外緣貼字格中線，各佔四分之一格），以及置中的刪節號「…」與拉滿
  /// 整格的破折號「—」（系統回退會落到 Roboto 的西文窄字形）。放在字型清單首位，標點不受
  /// 手機系統字型的語系與廠商設定影響；其餘字元交給後面的字族（正文的回退
  /// 字族，介面是介面字型或平台預設字族，見 `buildAppTheme`）與平台回退，
  /// 與未指定字型時相同。上下度量和 Noto Sans CJK 相同，混排時行高與基線
  /// 不變。
  static const String punctuationFontFamily = 'NightReaderPunct';

  static const TextStyle display = TextStyle(
    fontSize: 88,
    height: 1.15,
    fontWeight: FontWeight.bold,
  );
  static const TextStyle title4Xl = TextStyle(
    fontSize: 64,
    height: 1.15,
    fontWeight: FontWeight.bold,
  );
  static const TextStyle title3Xl = TextStyle(
    fontSize: 44,
    height: 1.2,
    fontWeight: FontWeight.bold,
  );
  static const TextStyle title2Xl = TextStyle(
    fontSize: 32,
    height: 1.25,
    fontWeight: FontWeight.bold,
  );

  static const TextStyle titleXl = TextStyle(
    fontSize: 24,
    height: 1.3,
    fontWeight: FontWeight.w600,
  );
  static const TextStyle titleLg = TextStyle(
    fontSize: 20,
    height: 1.3,
    fontWeight: FontWeight.w600,
  );
  static const TextStyle titleMd = TextStyle(
    fontSize: 17,
    height: 1.35,
    fontWeight: FontWeight.w600,
  );

  static const TextStyle bodyLg = TextStyle(fontSize: 20, height: 1.5);
  static const TextStyle bodyMd = TextStyle(fontSize: 17, height: 1.5);
  static const TextStyle bodyBase = TextStyle(fontSize: 15, height: 1.5);
  static const TextStyle bodySm = TextStyle(fontSize: 13, height: 1.45);
  static const TextStyle bodyXs = TextStyle(fontSize: 11, height: 1.45);

  static const TextStyle uiMd = TextStyle(
    fontSize: 15,
    height: 1.3,
    fontWeight: FontWeight.w500,
  );
  static const TextStyle uiSm = TextStyle(
    fontSize: 13,
    height: 1.3,
    fontWeight: FontWeight.w500,
  );
  static const TextStyle uiXs = TextStyle(
    fontSize: 11,
    height: 1.3,
    fontWeight: FontWeight.w500,
  );

  // Legacy mappings for incremental migration
  static const TextStyle labelXs = TextStyle(fontSize: 11, height: 1.2);
  static const TextStyle labelSm = TextStyle(fontSize: 12, height: 1.2);

  /// 徽章、標籤等極小輔助文字（書源標記、網址）。
  static const TextStyle micro = TextStyle(fontSize: 10, height: 1.2);
  static const TextStyle titleSm = TextStyle(
    fontSize: 18,
    height: 1.3,
    fontWeight: FontWeight.bold,
  );
}
