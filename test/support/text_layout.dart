import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';

import 'dart:ui' as ui;

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/layout/reader_paragraph_layout.dart';
import 'package:night_reader/features/reader/text_view/layout/visual_line_layout_engine.dart';
import 'package:night_reader/features/reader/text_view/measure/document_index.dart';
import 'package:night_reader/features/reader/text_view/paragraph/paragraph_cache.dart';

extension PlanWholeBlock on VisualLineLayoutEngine {
  /// 一次排完一塊；App 裡分段排（[planBlockSteps]）。
  VisualLineBlockPlan planBlock({
    required String text,
    required int start,
    required int maxBlockChars,
    required BlockTextStyle textStyle,
    required double contentWidth,
    required double? cellWidth,
    required int indentChars,
  }) => planBlockSteps(
    text: text,
    start: start,
    maxBlockChars: maxBlockChars,
    textStyle: textStyle,
    contentWidth: contentWidth,
    cellWidth: cellWidth,
    indentChars: indentChars,
    probe: ParagraphProbe(),
  ).firstWhere((plan) => plan != null)!;
}

extension ChapterExtent on DocumentIndex {
  double chapterExtent(int chapterIndex) =>
      chapterRange(chapterIndex)?.extent ?? 0.0;
}

extension PutParagraph on ParagraphCache {
  void put(
    BlockKey key,
    LayoutEpoch epoch,
    ui.Paragraph paragraph, {
    ui.Color bakedColor = const ui.Color(0xFF000000),
  }) => putGroup([key], const [0.0], epoch, paragraph, bakedColor: bakedColor);
}

/// 只有字級不同的排版樣式。
StyleFingerprint styleOfSize(double fontSize) => StyleFingerprint(
  contentWidth: 288,
  fontSize: fontSize,
  lineHeight: 1.5,
  letterSpacing: 0,
  paragraphSpacing: 1,
  textIndent: 2,
  bold: false,
  textScaleFactor: 1,
  fontFamilySignature: 'system',
  platformFontSignature: 'test',
);

/// 字級 20 的一格。
const double cellSize = 20;
const cellStyle = BlockTextStyle(
  fontSize: cellSize,
  lineHeight: 1.5,
  letterSpacing: 0,
);

/// 測試字型（`test/fixtures/fonts/mixed_width_test.ttf`）的字寬：漢字與
/// 全形標點 1000、英文字母 500、i 與 l 250、數字 600、空格 250、😀 1200。
Future<void> loadMixedWidthFont() async {
  final bytes = File('test/fixtures/fonts/mixed_width_test.ttf')
      .readAsBytesSync();
  final loader = FontLoader(AppTextStyles.punctuationFontFamily)
    ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
  await loader.load();
}

/// 補白寬度來自字型量測，各平台差在浮點誤差內（CI 的 Linux 把 5 量成
/// 5.0000076），所以位置照比、寬度比到 0.001px。
Matcher spacersNear(List<LineSpacer> expected) =>
    pairwiseCompare<LineSpacer, LineSpacer>(
      expected,
      (e, a) => e.offset == a.offset && (e.width - a.width).abs() < 0.001,
      'spacers within 0.001px of',
    );
