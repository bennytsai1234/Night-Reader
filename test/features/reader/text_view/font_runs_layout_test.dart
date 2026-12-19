import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/layout/reader_paragraph_layout.dart';
import 'package:night_reader/features/reader/layout/reader_typography.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';

class _Runs extends Fake implements ui.ParagraphBuilder {
  final styles = <ui.TextStyle>[];
  final runs = <(String, ui.TextStyle)>[];
  @override
  void pushStyle(ui.TextStyle style) => styles.add(style);
  @override
  void pop() {
    styles.removeLast();
  }

  @override
  void addText(String text) => runs.add((text, styles.last));
}

void main() {
  test('漢字優先用下載字型，前後英數字沿用平台字型', () {
    const layout = ReaderParagraphLayout();
    const color = ui.Color(0xff000000);
    const family = 'TestDownloadedCjk';
    const style = BlockTextStyle(
      fontSize: 40,
      lineHeight: 1.5,
      letterSpacing: 0,
      fontFamily: family,
    );
    ui.TextStyle expected(List<String> families) => ui.TextStyle(
      color: color,
      fontSize: 40,
      height: 1.5,
      letterSpacing: 0,
      fontWeight: ui.FontWeight.normal,
      fontFamily: AppTextStyles.punctuationFontFamily,
      fontFamilyFallback: families,
      fontFeatures: kReaderCjkFontFeatures,
      locale: kReaderTextLocale,
    );
    final latin = expected([...kReaderFontFamilyFallback, family]);
    final cjk = expected([family, ...kReaderFontFamilyFallback]);
    expect(cjk, isNot(latin));
    final builder = _Runs()..pushStyle(layout.textStyle(style, color));
    layout.addFontRuns(builder, 'Abc臺灣頭髮2026', style, color);
    expect(builder.runs, [('Abc', latin), ('臺灣頭髮', cjk), ('2026', latin)]);
    expect(builder.styles, [latin]);
  });

  test('readerCjkRuns covers CJK, kana and full-width forms only', () {
    expect(readerCjkRuns('Ab臺灣12かな！x𠀋'), [
      (start: 2, end: 4),
      (start: 6, end: 9),
      (start: 10, end: 12),
    ]);
    expect(readerCjkRuns('Abc 123'), isEmpty);
    // 照字素切：附加的記號跟著前面的字，不拆成兩段字樣。
    expect(readerCjkRuns('葛\u{E0100}a'), [(start: 0, end: 3)]);
    expect(readerCjkRuns('漢\u0483a'), [(start: 0, end: 2)]);
    expect(readerCjkRuns('漢\u200Da'), [(start: 0, end: 2)]);
    expect(readerCjkRuns('a\u302Ab'), isEmpty, reason: 'CJK 範圍的聲調記號接在西文後');
    expect(readerCjkRuns('e\u0301'), isEmpty);
  });
}
