import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/painting.dart';

import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/viewport/reader_viewport_controller.dart'
    show ReaderVisibleText;

import '../core/text_view_types.dart';
import '../measure/document_index.dart';
import '../overlay/mark_edges.dart';
import '../overlay/selection_service.dart';
import '../paragraph/paragraph_cache.dart';

/// 段首縮排的字數；標題與接續上一個 block 的段落不縮排。
int indentCharsFor(ChapterBlock block, ReaderLayoutSpec spec) {
  if (block.isTitle || block.isContinuation) return 0;
  return spec.style.textIndent.clamp(0, 8).toInt();
}

/// 正文只弱引用：用來認是不是同一份，不替排版管線多留一章。
typedef _LineBoxMemo = ({
  WeakReference<ChapterBlocks> blocks,
  ChapterTextRange range,
  bool fill,
  int revision,
  List<LineBox> boxes,
});

/// 章內文字 offset 與正文座標之間的換算：朗讀高亮與選字反白的框、長按
/// 點到的字、拖把手的游標、閱讀位置與還原的捲動位置。
///
/// 座標都是正文座標（文件索引的 y，x 從 viewport 左緣起算）；換成
/// viewport 座標時由呼叫端扣掉捲動位置。一份只對應一個排版世代：
/// [epoch] 與 [paragraphCache] 換代時重建。段落還沒排好時查不到，回傳
/// null 或空清單。
final class TextGeometry {
  TextGeometry({
    required this._paragraphCache,
    required this._epoch,
    required this._documentIndex,
    required this._blocksOf,
    required this._layoutSpec,
  });

  /// 比這矮的框是對齊補白（零高度的佔位格），不是字。
  static const double _spacerHeightEpsilon = 0.5;

  final ParagraphCache _paragraphCache;
  final LayoutEpoch _epoch;
  final DocumentIndex _documentIndex;
  final ChapterBlocks? Function(int chapterIndex) _blocksOf;
  final ReaderLayoutSpec Function() _layoutSpec;
  _LineBoxMemo? _lineBoxMemo;

  /// 選取是否還對得上畫面：兩端那一章重新切分、換內容或樣式換代後，舊
  /// offset 不再對應畫面。
  bool isSelectionCurrent(ReaderTextSelection selection) =>
      selection.epoch == _epoch &&
      identical(
        _blocksOf(selection.start.blocks.chapterIndex),
        selection.start.blocks,
      ) &&
      identical(
        _blocksOf(selection.end.blocks.chapterIndex),
        selection.end.blocks,
      );

  /// 選取的兩端拖得到的章，由前到後：跨章時就是那兩章；同一章時再加前後
  /// 相鄰、可以當一端的章（最多跨一個章界）。相鄰章取不到、付費、只有章名
  /// 或還沒排進來時不算。
  List<ChapterBlocks> selectableChapters(ReaderTextSelection selection) {
    if (selection.crossesChapter) {
      return <ChapterBlocks>[selection.start.blocks, selection.end.blocks];
    }
    final chapter = selection.chapterIndex;
    return <ChapterBlocks>[
      ?_selectableChapter(chapter - 1),
      selection.start.blocks,
      ?_selectableChapter(chapter + 1),
    ];
  }

  /// [chapter] 可以當選取的一端：章節內容還在、有正文（不只章名），而且
  /// 已經有一部分排進文件索引。
  ChapterBlocks? _selectableChapter(int chapter) {
    final blocks = chapter < 0 ? null : _blocksOf(chapter);
    if (blocks == null ||
        ReaderTextSelection.bodyOf(blocks).isEmpty ||
        _documentIndex.chapterRange(chapter) == null) {
      return null;
    }
    return blocks;
  }

  /// [blocks] 的正文在正文座標上的頂端（[top]）或底端：第一段、最後一段
  /// 正文那一塊還沒排進文件索引時是 null。
  double? bodyEdgeOf(ChapterBlocks blocks, {required bool top}) {
    final body = ReaderTextSelection.bodyOf(blocks);
    if (body.isEmpty) return null;
    final offset = top ? body.start : body.end - 1;
    final block = blocks.blockForCharOffset(offset);
    if (!block.charRange.containsOffset(offset)) return null;
    return top
        ? _documentIndex.topOf(block.key)
        : _documentIndex.bottomOf(block.key);
  }

  /// [start, end) 在正文上的字形範圍，每條視覺行一個框。
  ///
  /// 框的左右取自 Paragraph 的 glyph boxes，而不是整行寬：句段從行中間
  /// 開始或結束時，只標出屬於它的字，不波及同一行的其他句子。朗讀高亮
  /// 與選字反白在捲動時每幀都要畫，所以文件索引與這段文字都沒變時沿用
  /// 上次的結果；有 block 還沒排好時不記，下次再算。
  List<LineBox> lineBoxes(int chapterIndex, int start, int end) =>
      _fromViewportLeft(columnLineBoxes(chapterIndex, start, end).boxes);

  /// 同 [lineBoxes]，但 x 從正文欄左緣起算，要記下來的用這個：正文欄左右
  /// 移（固定每行字數時轉向）不重排，畫的時候再加當下的左邊距。另外回傳
  /// 範圍內的 block 是不是都排好了（沒排好的那幾塊沒有框），只在排齊時記。
  /// [fill] 時回傳底色的框：上下以字墨為中心，左右往有空白的地方外擴、不
  /// 碰到隔壁的字（[MarkEdges]）。
  ({List<LineBox> boxes, bool complete}) columnLineBoxes(
    int chapterIndex,
    int start,
    int end, {
    bool fill = false,
  }) {
    final blocks = _blocksOf(chapterIndex);
    if (blocks == null) return (boxes: const <LineBox>[], complete: false);
    final range = ChapterTextRange(math.max(0, start), math.max(0, end));
    if (range.isEmpty) return (boxes: const <LineBox>[], complete: true);
    final memo = _lineBoxMemo;
    if (memo != null &&
        identical(memo.blocks.target, blocks) &&
        memo.range == range &&
        memo.fill == fill &&
        memo.revision == _documentIndex.revisionNumber) {
      return (boxes: memo.boxes, complete: true);
    }
    final result = <LineBox>[];
    final blockList = blocks.blocks;
    var complete =
        blocks.finalBlockCount != null ||
        range.end <= blockList.last.charRange.end;
    var low = 0;
    var high = blockList.length;
    while (low < high) {
      final middle = low + (high - low) ~/ 2;
      if (blockList[middle].charRange.end <= range.start) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    for (var index = low; index < blockList.length; index += 1) {
      final block = blockList[index];
      if (block.charRange.start >= range.end) break;
      if (!block.charRange.intersects(range)) continue;
      if (!_addBlockBoxes(result, blocks, block, range, fill: fill)) {
        complete = false;
      }
    }
    _lineBoxMemo = complete
        ? (
            blocks: WeakReference(blocks),
            range: range,
            fill: fill,
            revision: _documentIndex.revisionNumber,
            boxes: result,
          )
        : null;
    return (boxes: result, complete: complete);
  }

  /// [start, end) 落在文件座標 [top, bottom) 之間的字形範圍，每條視覺行
  /// 一個框，只含這段高度裡的行；不記結果。選取跨好幾屏時只畫看得到的
  /// 那一段：畫面外的段落排版可能已經丟掉，照 [lineBoxes] 算出的頭尾不一
  /// 定是真的頭尾。
  List<LineBox> lineBoxesWithin(
    int chapterIndex,
    int start,
    int end, {
    required double top,
    required double bottom,
  }) => _fromViewportLeft(
    columnLineBoxesWithin(chapterIndex, start, end, top: top, bottom: bottom),
  );

  /// 同 [lineBoxesWithin]，x 與 [fill] 同 [columnLineBoxes]。
  List<LineBox> columnLineBoxesWithin(
    int chapterIndex,
    int start,
    int end, {
    required double top,
    required double bottom,
    bool fill = false,
  }) {
    final blocks = _blocksOf(chapterIndex);
    final range = ChapterTextRange(math.max(0, start), math.max(0, end));
    if (blocks == null || range.isEmpty) return const <LineBox>[];
    final result = <LineBox>[];
    for (final key in _documentIndex.keysInRange(top, bottom)) {
      if (key.chapterIndex != chapterIndex ||
          key.blockIndex >= blocks.blocks.length) {
        continue;
      }
      final block = blocks.blocks[key.blockIndex];
      if (!block.charRange.intersects(range)) continue;
      _addBlockBoxes(result, blocks, block, range, fill: fill);
    }
    result.removeWhere((box) => box.bottom <= top || box.top >= bottom);
    return result;
  }

  List<LineBox> _fromViewportLeft(List<LineBox> boxes) {
    final left = _layoutSpec().textPaddingLeft;
    return [
      for (final box in boxes)
        LineBox(
          left: left + box.left,
          top: box.top,
          right: left + box.right,
          bottom: box.bottom,
        ),
    ];
  }

  /// 把 [block] 裡屬於 [range] 的字形框加到 [result]（文件座標，x 從正文欄
  /// 左緣起算）；那一塊還沒進文件索引或還沒排好時回傳 false。
  bool _addBlockBoxes(
    List<LineBox> result,
    ChapterBlocks blocks,
    ChapterBlock block,
    ChapterTextRange range, {
    required bool fill,
  }) {
    final top = _documentIndex.topOf(block.key);
    final boxes = top == null
        ? null
        : _blockLocalBoxesForRange(blocks, block, range, fill: fill);
    if (top == null || boxes == null) return false;
    for (final box in boxes) {
      addLine(
        result,
        LineBox(
          left: box.left,
          top: top + box.top,
          right: box.right,
          bottom: top + box.bottom,
        ),
      );
    }
    return true;
  }

  /// 把一塊的行框 [line] 接到 [lines] 後面。
  ///
  /// block 可以切在行中，同一條視覺行會由前後兩個 block 各給一段，併成一個
  /// 框，避免半透明色在接縫處疊深。同一行的兩段幾乎等高同位；行高小時，下
  /// 一塊第一行的字框會高出那一塊一點點，只碰到前一行的下緣，那是另一行，
  /// 上緣讓到前一行的下緣。
  @visibleForTesting
  static void addLine(List<LineBox> lines, LineBox line) {
    final previous = lines.isEmpty ? null : lines.last;
    final overlap = previous == null
        ? 0.0
        : math.min(previous.bottom, line.bottom) -
              math.max(previous.top, line.top);
    if (previous == null || overlap <= 0) {
      lines.add(line);
      return;
    }
    final lower = math.min(
      previous.bottom - previous.top,
      line.bottom - line.top,
    );
    if (overlap > lower / 2) {
      lines.last = LineBox(
        left: math.min(previous.left, line.left),
        top: math.min(previous.top, line.top),
        right: math.max(previous.right, line.right),
        bottom: math.max(previous.bottom, line.bottom),
      );
    } else {
      lines.add(
        LineBox(
          left: line.left,
          top: previous.bottom,
          right: line.right,
          bottom: line.bottom,
        ),
      );
    }
  }

  /// [start, end) 在正文上佔的上下範圍；左右不用，固定為 0。範圍內的
  /// block 都還沒進文件索引時回傳 null。
  Rect? rangeRect(ChapterBlocks blocks, int start, int end) {
    double? top;
    double? bottom;
    final range = ChapterTextRange(math.max(0, start), math.max(0, end));
    for (final block in blocks.blocks) {
      if (!block.charRange.intersects(range) &&
          !(range.isEmpty && block.charRange.containsOffset(range.start))) {
        continue;
      }
      final blockTop = _documentIndex.topOf(block.key);
      if (blockTop == null) continue;
      double localTop = 0;
      double localBottom = _documentIndex.extentOf(block.key) ?? 0;
      final boxes = _blockLocalBoxesForRange(blocks, block, range, fill: false);
      if (boxes != null && boxes.isNotEmpty) {
        localTop = boxes.first.top;
        localBottom = boxes
            .map((box) => box.bottom)
            .reduce(math.max)
            .toDouble();
      }
      final rangeTop = blockTop + localTop;
      final rangeBottom = blockTop + localBottom;
      top = top == null ? rangeTop : math.min(top, rangeTop);
      bottom = bottom == null ? rangeBottom : math.max(bottom, rangeBottom);
    }
    if (top == null || bottom == null) return null;
    return Rect.fromLTRB(0, top, 0, bottom);
  }

  /// 讓 [anchor] 那個字所在的行落在 viewport 的 [anchorLine] 時的捲動位置。
  /// 段落還沒排好時以 block 頂端代替那一行；block 還沒進文件索引時回傳
  /// null。
  double? scrollOffsetForAnchor(
    ScrollAnchor anchor,
    ChapterBlocks blocks, {
    required double anchorLine,
  }) {
    final resolved = _visualPositionForChar(blocks, anchor.charOffsetInChapter);
    final key = resolved?.key ?? anchor.blockKey;
    final top = _documentIndex.topOf(key);
    if (top == null) return null;
    final lineTop = resolved?.localTop ?? 0.0;
    // 錨線落在插圖裡（停在圖中間離開）時對齊那張圖的頂端，回來看到整張
    // 圖（ADR 0050）。
    final point = top + lineTop + anchor.visualOffsetPx;
    final hitKey = _documentIndex.blockAtOffset(point);
    if (hitKey != null &&
        hitKey.chapterIndex == blocks.chapterIndex &&
        hitKey.blockIndex < blocks.blocks.length &&
        blocks.blocks[hitKey.blockIndex].isIllustration) {
      final illustrationTop = _documentIndex.topOf(hitKey);
      if (illustrationTop != null) return illustrationTop - anchorLine;
    }
    return top + lineTop - anchorLine + anchor.visualOffsetPx;
  }

  /// [hit] 那一行的閱讀位置：行首的字，加上 [worldY] 與那個字上緣的距離。
  /// 段落還沒排好時取 block 的第一個字。
  ReaderLocation? locationAt(
    DocumentOffsetHit hit, {
    required double worldY,
    required int chapterCount,
  }) {
    final blocks = _blocksOf(hit.key.chapterIndex);
    if (blocks == null || hit.key.blockIndex >= blocks.blocks.length) {
      return null;
    }
    final block = blocks.blocks[hit.key.blockIndex];
    if (block.isIllustration) {
      // 插圖不佔字：記成圖後面那個字，往上偏到圖裡；還原時錨線落在圖裡
      // 就對齊圖頂（[scrollOffsetForAnchor]）。
      final height = _documentIndex.extentOf(hit.key) ?? 0.0;
      final visual = (worldY - (hit.blockTop + height))
          .clamp(
            ReaderLocation.minVisualOffsetPx,
            ReaderLocation.maxVisualOffsetPx,
          )
          .toDouble();
      return ReaderLocation(
            chapterIndex: hit.key.chapterIndex,
            charOffset: block.charRange.start,
            visualOffsetPx: visual,
          )
          .normalized(
            chapterCount: chapterCount,
            chapterLength: blocks.displayText.length,
          )
          .withContentIdentity(
            contentHash: blocks.contentHash,
            displayText: blocks.displayText,
          );
    }
    var lineTop = 0.0;
    var charOffset = block.charRange.start;
    final entry = _paragraphCache.acquireEntry(hit.key, _epoch);
    if (entry != null) {
      final paragraph = entry.paragraph;
      final line = _lineAt(paragraph, hit.offsetInBlock + entry.localTop);
      if (line != null) {
        final group = blocks.groupContaining(hit.key);
        final textMap = ParagraphTextMap.forBlocks(
          group,
          indentLength: indentCharsFor(group.first, _layoutSpec()),
        );
        final position = paragraph.getPositionForOffset(
          Offset(0, line.top + 0.1),
        );
        final groupStart = group.first.charRange.start;
        final groupEnd = group.last.charRange.end;
        charOffset =
            (groupStart +
                    textMap.sourceOffsetForParagraphOffset(position.offset))
                .clamp(groupStart, groupEnd)
                .toInt();
        // 量存下的那個字的框，和還原（[_visualPositionForChar]）同一條路：
        // 段首行左端是縮排，縮排框和字框不同高，量縮排框重開整頁會移。
        final boxTop = textBoxTopForOffset(
          paragraph,
          textMap.paragraphOffsetForSourceOffset(
            (charOffset - groupStart).clamp(0, textMap.sourceLength).toInt(),
          ),
          textMap.paragraphLength,
        );
        lineTop = (boxTop ?? line.top) - entry.localTop;
      }
    }
    final visual = (worldY - (hit.blockTop + lineTop))
        .clamp(
          ReaderLocation.minVisualOffsetPx,
          ReaderLocation.maxVisualOffsetPx,
        )
        .toDouble();
    return ReaderLocation(
          chapterIndex: hit.key.chapterIndex,
          charOffset: charOffset,
          visualOffsetPx: visual,
        )
        .normalized(
          chapterCount: chapterCount,
          chapterLength: blocks.displayText.length,
        )
        .withContentIdentity(
          contentHash: blocks.contentHash,
          displayText: blocks.displayText,
        );
  }

  /// 文件座標 [top]～[bottom] 之間整行看得到的字，一章一段、由前到後。上下
  /// 邊切到的那一行、插圖與還沒排好的段落不算。
  List<ReaderVisibleText> textWithin(double top, double bottom) {
    final found = <ReaderVisibleText>[];
    for (final key in _documentIndex.keysInRange(top, bottom)) {
      final blocks = _blocksOf(key.chapterIndex);
      final blockTop = _documentIndex.topOf(key);
      final height = _documentIndex.extentOf(key);
      if (blocks == null ||
          blockTop == null ||
          height == null ||
          key.blockIndex >= blocks.blocks.length) {
        continue;
      }
      final block = blocks.blocks[key.blockIndex];
      if (block.isIllustration) continue;
      final start = blockTop >= top
          ? block.charRange.start
          : _firstWholeLine(blocks, block, top - blockTop);
      final end = blockTop + height <= bottom
          ? block.charRange.end
          : _firstCutLine(blocks, block, bottom - blockTop);
      if (start == null || end == null || end <= start) continue;
      final last = found.lastOrNull;
      if (last != null && last.chapterIndex == key.chapterIndex) {
        found.last = (
          chapterIndex: last.chapterIndex,
          contentHash: last.contentHash,
          start: math.min(last.start, start),
          end: math.max(last.end, end),
        );
      } else {
        found.add((
          chapterIndex: key.chapterIndex,
          contentHash: blocks.contentHash,
          start: start,
          end: end,
        ));
      }
    }
    return found;
  }

  /// 行高含行距，邊緣切到不到這個比例時字還是完整的。
  static const double _lineSlack = .2;

  /// [block] 裡上緣在 [y]（這一塊的座標）以下的第一行，從第幾個字開始。
  int? _firstWholeLine(ChapterBlocks blocks, ChapterBlock block, double y) {
    final line = _lineOf(block, y);
    if (line == null) return null;
    final slack = (line.bottom - line.top) * _lineSlack;
    return _lineStart(
      blocks,
      block,
      line.top >= y - slack ? line.top : line.bottom,
    );
  }

  /// [block] 裡下緣超過 [y]（這一塊的座標）的第一行，從第幾個字開始：之前
  /// 的字都整行看得到。
  int? _firstCutLine(ChapterBlocks blocks, ChapterBlock block, double y) {
    final line = _lineOf(block, y);
    if (line == null) return null;
    final slack = (line.bottom - line.top) * _lineSlack;
    return _lineStart(
      blocks,
      block,
      line.bottom <= y + slack ? line.bottom : line.top,
    );
  }

  /// [block] 在 [y] 這個高度的那一行，都是這一塊的座標。
  ({double top, double bottom})? _lineOf(ChapterBlock block, double y) {
    final entry = _paragraphCache.acquireEntry(block.key, _epoch);
    if (entry == null) return null;
    final line = _lineAt(entry.paragraph, y + entry.localTop);
    if (line == null) return null;
    return (
      top: line.top - entry.localTop,
      bottom: line.bottom - entry.localTop,
    );
  }

  /// [block] 裡從 [y] 開始的那一行，行首是章內第幾個字；已經過了這一塊的
  /// 最後一行時是這一塊的結尾。
  int? _lineStart(ChapterBlocks blocks, ChapterBlock block, double y) {
    final entry = _paragraphCache.acquireEntry(block.key, _epoch);
    if (entry == null) return null;
    final height = _documentIndex.extentOf(block.key) ?? 0;
    if (y >= height - 1) return block.charRange.end;
    final group = blocks.groupContaining(block.key);
    final textMap = ParagraphTextMap.forBlocks(
      group,
      indentLength: indentCharsFor(group.first, _layoutSpec()),
    );
    final position = entry.paragraph.getPositionForOffset(
      Offset(0, y + entry.localTop + 0.1),
    );
    return (group.first.charRange.start +
            textMap.sourceOffsetForParagraphOffset(position.offset))
        .clamp(block.charRange.start, block.charRange.end)
        .toInt();
  }

  /// 長按點到的字：只接受真的落在字形上的點，縮排、段距、行尾空白與
  /// 標題都不算。回傳章內 offset 與它所屬的來源段落。
  ({ChapterBlocks blocks, ChapterTextRange paragraph, int offset})? glyphAt(
    Offset point,
  ) {
    final hit = _documentIndex.hitTest(point.dy);
    if (hit == null) return null;
    final blocks = _blocksOf(hit.key.chapterIndex);
    if (blocks == null) return null;
    final paragraphRange = blocks.sourceParagraphRange(hit.key);
    if (paragraphRange == null) return null;
    final at = _paragraphPointAt(blocks, hit, point.dx);
    if (at == null) return null;
    final position = at.paragraph.getPositionForOffset(at.local);
    final candidate = position.affinity == TextAffinity.downstream
        ? position.offset
        : position.offset - 1;
    // 縮排、插入的換行與補白都不是字。
    if (candidate >= at.textMap.paragraphLength ||
        at.textMap.isInsertedParagraphOffset(candidate)) {
      return null;
    }
    // 量整個字：一個字可能佔好幾個單位，點到的是它的開頭。
    final glyph = glyphRangeAt(at.paragraph, candidate);
    final onGlyph = at.paragraph
        .getBoxesForRange(glyph.start, glyph.end)
        .any((box) => box.toRect().inflate(4).contains(at.local));
    if (!onGlyph) return null;
    final offset =
        at.groupStart + at.textMap.sourceOffsetForParagraphOffset(glyph.start);
    if (!paragraphRange.containsOffset(offset)) return null;
    return (blocks: blocks, paragraph: paragraphRange, offset: offset);
  }

  /// 拖把手時 [point] 最近的游標位置，可以跨段、跨進相鄰的章（拖得到的
  /// 章見 [selectableChapters]）；點超出拖得到的正文上下緣，或超出已經排
  /// 好的正文時，夾回邊上，所以不會換到更遠的章。落在章名上時取那一章正
  /// 文的開頭，落在插圖上時取插圖的位置（圖前後兩個字之間），那一段還沒
  /// 排好時照落在那一塊的上半或下半取頭或尾。選取已經對不上畫面時回傳
  /// null。
  SelectionPoint? caretAt(ReaderTextSelection selection, Offset point) {
    if (!isSelectionCurrent(selection)) return null;
    final chapters = selectableChapters(selection);
    final top =
        bodyEdgeOf(chapters.first, top: true) ??
        _documentIndex.chapterRange(chapters.first.chapterIndex)?.top;
    final bottom =
        bodyEdgeOf(chapters.last, top: false) ??
        _documentIndex.chapterRange(chapters.last.chapterIndex)?.bottom;
    if (top == null || bottom == null) return null;
    final worldY = point.dy.clamp(top, math.max(top, bottom - 0.5)).toDouble();
    final hit = _documentIndex.hitTest(worldY);
    if (hit == null) return null;
    ChapterBlocks? blocks;
    for (final chapter in chapters) {
      if (chapter.chapterIndex == hit.key.chapterIndex) blocks = chapter;
    }
    if (blocks == null || hit.key.blockIndex >= blocks.blocks.length) {
      return null;
    }
    final block = blocks.blocks[hit.key.blockIndex];
    if (block.isTitle) {
      return (blocks: blocks, offset: ReaderTextSelection.bodyOf(blocks).start);
    }
    if (block.isIllustration) {
      return (blocks: blocks, offset: block.charRange.start);
    }
    final at = _paragraphPointAt(blocks, hit, point.dx);
    if (at == null) {
      final height = _documentIndex.extentOf(hit.key) ?? 0.0;
      return (
        blocks: blocks,
        offset: hit.offsetInBlock < height / 2
            ? block.charRange.start
            : block.charRange.end,
      );
    }
    final position = at.paragraph.getPositionForOffset(at.local);
    return (
      blocks: blocks,
      offset:
          at.groupStart +
          at.textMap.sourceOffsetForParagraphOffset(position.offset),
    );
  }

  ({BlockKey key, double localTop})? _visualPositionForChar(
    ChapterBlocks blocks,
    int charOffsetInChapter,
  ) {
    final rawBlock = blocks.blockForCharOffset(charOffsetInChapter);
    final group = blocks.groupContaining(rawBlock.key);
    if (group.isEmpty) return null;
    final head = group.first;
    final rawEntry = _paragraphCache.acquireEntry(rawBlock.key, _epoch);
    if (rawEntry == null) return null;
    final textMap = ParagraphTextMap.forBlocks(
      group,
      indentLength: indentCharsFor(head, _layoutSpec()),
    );
    final sourceLocalOffset = (charOffsetInChapter - head.charRange.start)
        .clamp(0, textMap.sourceLength)
        .toInt();
    final groupLocalOffset = textMap.paragraphOffsetForSourceOffset(
      sourceLocalOffset,
    );
    final paragraphY =
        textBoxTopForOffset(
          rawEntry.paragraph,
          groupLocalOffset,
          textMap.paragraphLength,
        ) ??
        0.0;
    var owningKey = rawBlock.key;
    var owningLocalTop = rawEntry.localTop;
    for (final member in group) {
      final memberEntry = _paragraphCache.acquireEntry(member.key, _epoch);
      if (memberEntry == null) continue;
      if (memberEntry.localTop <= paragraphY + 0.001) {
        owningKey = member.key;
        owningLocalTop = memberEntry.localTop;
      } else {
        break;
      }
    }
    return (key: owningKey, localTop: paragraphY - owningLocalTop);
  }

  List<ui.TextBox>? _blockLocalBoxesForRange(
    ChapterBlocks blocks,
    ChapterBlock block,
    ChapterTextRange range, {
    required bool fill,
  }) {
    final entry = _paragraphCache.acquireEntry(block.key, _epoch);
    if (entry == null) return null;
    final group = blocks.groupContaining(block.key);
    if (group.isEmpty) return null;
    final groupStart = group.first.charRange.start;
    final sourceStart = math.max(range.start, block.charRange.start);
    final sourceEnd = math.min(range.end, block.charRange.end);
    if (sourceEnd <= sourceStart) return const <ui.TextBox>[];
    // Paragraph 內除了縮排 placeholder，還有排版插入的換行；兩者都要
    // 經 ParagraphTextMap 換算，否則框會在每個插入換行之後偏一個字。
    final local =
        ParagraphTextMap.forBlocks(
          group,
          indentLength: indentCharsFor(group.first, _layoutSpec()),
        ).paragraphRangeForSourceRange(
          sourceStart - groupStart,
          sourceEnd - groupStart,
        );
    final glyphBoxes = entry.paragraph.getBoxesForRange(local.start, local.end);
    final boxes = fill
        ? _fillBoxes(entry.paragraph, glyphBoxes, blocks, block, range)
        : boxesPerLine(entry.paragraph, glyphBoxes);
    if (boxes.isEmpty) return boxes;
    return <ui.TextBox>[
      for (final box in boxes)
        ui.TextBox.fromLTRBD(
          box.left,
          box.top - entry.localTop,
          box.right,
          box.bottom - entry.localTop,
          box.direction,
        ),
    ];
  }

  /// [range] 落在 [block] 裡的那幾行底色的框（Paragraph 座標）。字格的上下留白
  /// 不對稱，照字格鋪字會偏上，所以上下以字墨為中心。
  List<ui.TextBox> _fillBoxes(
    ui.Paragraph paragraph,
    List<ui.TextBox> glyphBoxes,
    ChapterBlocks blocks,
    ChapterBlock block,
    ChapterTextRange range,
  ) {
    final style = _layoutSpec().style;
    final em = block.isTitle ? style.titleFontSize : style.fontSize;
    final text = blocks.displayText;
    final lines = _glyphLines(paragraph, glyphBoxes);
    final result = <ui.TextBox>[];
    for (final (index, (:number, :box)) in lines.indexed) {
      final line = paragraph.getLineMetricsAt(number);
      if (line == null) {
        result.add(box);
        continue;
      }
      // 行首、行尾外面沒有字。block 切在行中的那一側緊接著下一塊，不外擴。
      final opensLeft = box.left <= line.left + _lineEdgeEpsilon;
      final lineRight = line.left + line.width;
      final opensRight = box.right >= lineRight - _lineEdgeEpsilon;
      // 英文在空格換行時，字框含行尾看不見的空格，行寬不含。
      final inkRight = math.min(box.right, lineRight);
      final starts = index == 0 && range.start >= block.charRange.start;
      final ends =
          index == lines.length - 1 && range.end <= block.charRange.end;
      final left = starts
          ? MarkEdges.before(text, range.start, em: em, atLineStart: opensLeft)
          : opensLeft
          ? MarkEdges.pad
          : 0.0;
      final right = ends
          ? MarkEdges.after(text, range.end, em: em, atLineEnd: opensRight)
          : opensRight
          ? MarkEdges.pad
          : 0.0;
      final (:top, :bottom) = MarkEdges.around(
        baseline: line.baseline,
        em: em,
        lineHeight: line.height,
      );
      result.add(
        ui.TextBox.fromLTRBD(
          box.left - left,
          top,
          math.max(box.left - left, inkRight + right),
          bottom,
          box.direction,
        ),
      );
    }
    return result;
  }

  static const double _lineEdgeEpsilon = 0.5;

  /// [point] 在 [hit] 所屬 group Paragraph 上的位置；同時回傳 Paragraph
  /// 內座標與 offset 換算表。
  ({
    ui.Paragraph paragraph,
    Offset local,
    ParagraphTextMap textMap,
    int groupStart,
  })?
  _paragraphPointAt(ChapterBlocks blocks, DocumentOffsetHit hit, double x) {
    final entry = _paragraphCache.acquireEntry(hit.key, _epoch);
    if (entry == null) return null;
    final group = blocks.groupContaining(hit.key);
    if (group.isEmpty) return null;
    final spec = _layoutSpec();
    return (
      paragraph: entry.paragraph,
      local: Offset(
        x - spec.textPaddingLeft,
        hit.offsetInBlock + entry.localTop,
      ),
      textMap: ParagraphTextMap.forBlocks(
        group,
        indentLength: indentCharsFor(group.first, spec),
      ),
      groupStart: group.first.charRange.start,
    );
  }

  /// 每條視覺行併成一個框，垂直方向夾在該行的行格內。
  ///
  /// Paragraph 回傳的 glyph box 高度是字型自身的 ascent + descent
  /// （Noto Sans CJK 約 1.45 em），不隨行高倍率縮放：行高設得比這小時，
  /// 相鄰兩行的框會疊進對方；同一行裡不同字型的 run（中文、拉丁字、
  /// 數字）高度也各不相同。以行格為界，上下兩行的框恰好相接。
  ///
  /// 對齊補白（[LineSpacer]）是零高度的佔位格，框落在行底，正好是和下一
  /// 行的交界；照它找最近的字可能找到下一行，下一行的框就被撐到這一行的
  /// 補白那麼寬。補白夾在字與字之間，這一行的框本來就由兩旁的字撐滿，所以
  /// 不算它。
  @visibleForTesting
  static List<ui.TextBox> boxesPerLine(
    ui.Paragraph paragraph,
    List<ui.TextBox> boxes,
  ) {
    final result = <ui.TextBox>[];
    for (final (:number, :box) in _glyphLines(paragraph, boxes)) {
      final line = paragraph.getLineMetricsAt(number);
      if (line == null) {
        result.add(box);
        continue;
      }
      final slotTop = line.baseline - line.ascent;
      var slotBottom = slotTop + line.height;
      final next = paragraph.getLineMetricsAt(number + 1);
      if (next != null) {
        slotBottom = math.min(slotBottom, next.baseline - next.ascent);
      }
      result.add(
        ui.TextBox.fromLTRBD(
          box.left,
          math.max(box.top, slotTop),
          box.right,
          math.min(box.bottom, slotBottom),
          box.direction,
        ),
      );
    }
    return result;
  }

  /// 每條視覺行的字框併成一個，還沒夾進行格；對齊補白不算（見
  /// [boxesPerLine]）。
  static List<({int number, ui.TextBox box})> _glyphLines(
    ui.Paragraph paragraph,
    List<ui.TextBox> boxes,
  ) {
    final lines = <int, ui.TextBox>{};
    for (final box in boxes) {
      if (box.bottom - box.top < _spacerHeightEpsilon) continue;
      final glyph = paragraph.getClosestGlyphInfoForOffset(
        Offset((box.left + box.right) / 2, (box.top + box.bottom) / 2),
      );
      final lineNumber = glyph == null
          ? null
          : paragraph.getLineNumberAt(glyph.graphemeClusterCodeUnitRange.start);
      if (lineNumber == null) continue;
      final existing = lines[lineNumber];
      lines[lineNumber] = existing == null
          ? box
          : ui.TextBox.fromLTRBD(
              math.min(existing.left, box.left),
              math.min(existing.top, box.top),
              math.max(existing.right, box.right),
              math.max(existing.bottom, box.bottom),
              box.direction,
            );
    }
    return [
      for (final MapEntry(key: number, value: box) in lines.entries)
        (number: number, box: box),
    ];
  }

  static ({double top, double bottom})? _lineAt(
    ui.Paragraph paragraph,
    double dy,
  ) {
    final lineCount = paragraph.numberOfLines;
    if (lineCount <= 0) return null;
    final position = paragraph.getPositionForOffset(Offset(0, dy));
    final lineNumber =
        (paragraph.getLineNumberAt(math.max(0, position.offset)) ??
                lineCount - 1)
            .clamp(0, lineCount - 1)
            .toInt();
    final line = paragraph.getLineMetricsAt(lineNumber);
    if (line == null) return null;
    final lineTop = line.baseline - line.ascent;
    return (top: lineTop, bottom: lineTop + line.height);
  }

  /// [offset] 所在的那一個字（字素）在 [paragraph] 裡的範圍。一個字可能佔
  /// 好幾個 UTF-16 單位（😀、𠮷、👩‍💻）；只量其中一個單位時 Flutter 不給框
  /// （`getBoxesForRange` 只回傳整個落在範圍裡的字形）。
  static ui.TextRange glyphRangeAt(ui.Paragraph paragraph, int offset) {
    final range = paragraph
        .getGlyphInfoAt(offset)
        ?.graphemeClusterCodeUnitRange;
    if (range == null || range.start > offset || range.end <= offset) {
      return ui.TextRange(start: offset, end: offset + 1);
    }
    return range;
  }

  /// [offset] 所在的那一個字的框。
  static List<ui.TextBox> glyphBoxesAt(ui.Paragraph paragraph, int offset) {
    final range = glyphRangeAt(paragraph, offset);
    return paragraph.getBoxesForRange(range.start, range.end);
  }

  @visibleForTesting
  static double? textBoxTopForOffset(
    ui.Paragraph paragraph,
    int textOffset,
    int textLength,
  ) {
    if (textLength <= 0) return 0.0;
    final safeOffset = textOffset.clamp(0, textLength).toInt();
    final start = safeOffset >= textLength ? textLength - 1 : safeOffset;
    final boxes = glyphBoxesAt(paragraph, start);
    if (boxes.isEmpty) return null;
    return boxes.first.top;
  }
}
