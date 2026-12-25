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
