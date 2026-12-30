import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 與 Flutter Text 相容的介面文字：構造參數、const、Text.rich 及 Text 類型
/// 比對全部保留，只在顯示時依介面語言轉換。書籍正文不要使用本元件。
class UiText extends Text {
  const UiText(
    super.data, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    this.translate = true,
  });

  const UiText.rich(
    super.textSpan, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    this.translate = true,
  }) : super.rich();

  /// 書名、作者、正文、使用者輸入的文字不應跟著介面語言轉換。
  final bool translate;

  /// 拖曳溢位文字在量測前先拿到與畫面相同的文字。
  Text displayText(BuildContext context) {
    if (!translate || !UiLanguageScope.isSimplified(context)) {
      return this;
    }
    // 介面是簡體時，字典載入完成要重建一次（載入前轉換原樣返回）。
    ChineseDisplay.readyOf(context);
    final dataValue = data;
    final convertedSpan = textSpan;
    final semantics = semanticsLabel == null
        ? null
        : UiLanguageText.toSimplified(semanticsLabel!);
    if (dataValue != null) {
      return Text(
        UiLanguageText.toSimplified(dataValue),
        style: style,
        strutStyle: strutStyle,
        textAlign: textAlign,
        textDirection: textDirection,
        locale: locale,
        softWrap: softWrap,
        overflow: overflow,
        textScaler: textScaler,
        maxLines: maxLines,
        semanticsLabel: semantics,
        textWidthBasis: textWidthBasis,
        textHeightBehavior: textHeightBehavior,
        selectionColor: selectionColor,
      );
    }
    return Text.rich(
      UiLanguageText.convertSpan(convertedSpan!),
      style: style,
      strutStyle: strutStyle,
      textAlign: textAlign,
      textDirection: textDirection,
      locale: locale,
      softWrap: softWrap,
      overflow: overflow,
      textScaler: textScaler,
      maxLines: maxLines,
      semanticsLabel: semantics,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
      selectionColor: selectionColor,
    );
  }

  @override
  Widget build(BuildContext context) {
    final displayed = displayText(context);
    return InkCentered(
      child: identical(displayed, this) ? super.build(context) : displayed,
    );
  }
}

/// 把文字畫到「字墨」在行框正中間：字型的上下留白不對稱（思源黑體：行框中線在
/// 基線上方 0.436 個字高、方塊字的字墨中心在基線上方約 0.38 個字高），不修的話
/// 置中的按鈕、圓形、膠囊與清單列裡的字會偏低約 0.06 個字高。
/// 只改畫的位置，版面大小不變；位移照這一行實際用到的字型量，換字型也成立。
///
/// [UiText] 自己已經包了；不走 [UiText] 的 `Text`（含 [UiText.displayText] 轉出來的）
/// 要自己包一層，同一段文字不要包兩次。
class InkCentered extends SingleChildRenderObjectWidget {
  const InkCentered({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => RenderInkCentered();
}

/// [InkCentered] 的渲染物件。
class RenderInkCentered extends RenderShiftedBox {
  RenderInkCentered() : super(null);

  /// 方塊字與數字的字墨中心在基線上方幾個字高。
  static const double inkCenter = 0.38;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      child?.getDryLayout(constraints) ?? constraints.smallest;

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    size = child.size;
    (child.parentData! as BoxParentData).offset = Offset(0, -_shift(child));
  }

  double _shift(RenderBox child) {
    final paragraph = _firstParagraph(child);
    // 基線要問直接的子節點（版面進行中只能問自己的子節點），裡面包了幾層都一樣。
    final baseline = child.getDistanceToBaseline(TextBaseline.alphabetic);
    if (paragraph == null || baseline == null) return 0;
    // 欄寬一格一格在變時（進出多選、列尾收合），第一行的框沒變就不重新量字。
    final line = (
      paragraph.text,
      paragraph.textScaler,
      baseline,
      paragraph.textSize.height,
    );
    if (line == _measured) return _measuredShift;
    _measured = line;
    return _measuredShift = _measureShift(paragraph, baseline);
  }

  /// 上次量的那一行：字、字級縮放、基線與整段的高；都一樣時第一行的框也一樣。
  (InlineSpan, TextScaler, double, double)? _measured;
  double _measuredShift = 0;

  double _measureShift(RenderParagraph paragraph, double baseline) {
    final boxes = _firstGlyphBoxes(paragraph);
    if (boxes.isEmpty) {
      // 窄到一個字都放不下時量不到，寬了再量。
      _measured = null;
      return 0;
    }
    final line = boxes.first;
    final fontSize = paragraph.textScaler.scale(
      paragraph.text.style?.fontSize ?? 14,
    );
    return baseline - (line.top + line.bottom) / 2 - inkCenter * fontSize;
  }

  /// 第一個量得到字框的完整字（字素）：表情符號與組合字由好幾個碼元組成，
  /// 只量第一個碼元會量不到框。只取畫面上開頭的幾個字，不走完整段文字。
  static List<TextBox> _firstGlyphBoxes(RenderParagraph paragraph) {
    var start = 0;
    var tries = 0;
    for (final glyph in _leadingText(paragraph.text).characters) {
      final end = start + glyph.length;
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
        boxHeightStyle: ui.BoxHeightStyle.max,
      );
      if (boxes.isNotEmpty || ++tries >= _glyphTries) return boxes;
      start = end;
    }
    return const [];
  }

  /// 開頭最多試幾個字（例如只有零寬的字）。
  static const _glyphTries = 4;

  /// 畫面上開頭的字，取到 [_leadingLength] 個碼元為止：照畫出來的字，不用
  /// 朗讀用的替代文字；內嵌的元件佔一個位置。
  static String _leadingText(InlineSpan span) {
    final buffer = StringBuffer();
    span.visitChildren((child) {
      if (child is TextSpan) {
        final text = child.text ?? '';
        final room = _leadingLength - buffer.length;
        buffer.write(text.length > room ? text.substring(0, room) : text);
      } else if (child is PlaceholderSpan) {
        buffer.writeCharCode(PlaceholderSpan.placeholderCodeUnit);
      }
      return buffer.length < _leadingLength;
    });
    return buffer.toString();
  }

  /// 開頭取幾個碼元：夠放 [_glyphTries] 個由好幾個碼元組成的表情符號。
  static const _leadingLength = 64;

  static RenderParagraph? _firstParagraph(RenderObject node) {
    if (node is RenderParagraph) return node;
    RenderParagraph? found;
    node.visitChildren((child) => found ??= _firstParagraph(child));
    return found;
  }
}
