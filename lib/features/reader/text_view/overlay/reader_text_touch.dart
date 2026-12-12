import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/zoomable_image_viewer.dart';

import '../core/text_view_types.dart';
import '../measure/document_index.dart';
import '../paragraph/paragraph_cache.dart' show IllustrationPaint;
import '../pipeline/layout_pipeline.dart';
import '../text/word_segmenter.dart';
import 'highlight_marks.dart';
import 'reader_mark_layers.dart';
import 'selection_service.dart';

/// 正文上的點擊、長按與選字：點正文時先取消選取、點到已畫的標註就打開它，
/// 長按插圖打開大圖、長按字選一個詞，拖選取的把手。
///
/// 正文層（`ReaderTextView`）把手勢接過來（[handleTapUp]、
/// [handleLongPressStart]），選字圖層照 [selection]、[paintFor]、[caretAt]
/// 畫；跳章、蓋紙、開始拖動時正文層呼叫 [clear]。排版與捲動位置透過建構時
/// 給的查詢讀。
final class ReaderTextTouch {
  ReaderTextTouch({
    required this._pipeline,
    required this._documentIndex,
    required this._marks,
    required this._scrollOffset,
    required this._context,
    required this._mounted,
    required this._selectionAllowed,
    required this._highlights,
    required this._onHighlightTap,
    required this._onContentTapUp,
  });

  final LayoutPipeline Function() _pipeline;
  final DocumentIndex _documentIndex;
  final ReaderMarkGeometry _marks;

  /// 目前的捲動位置；捲動還沒接上時是還原要停的位置，兩者都沒有時是 null。
  final double? Function() _scrollOffset;

  /// 長按的觸感回饋與打開插圖大圖用。
  final BuildContext Function() _context;
  final bool Function() _mounted;

  /// 現在可以選字：開著選字、閱讀選單沒開。斷詞回來時再看一次。
  final bool Function() _selectionAllowed;
  final List<ReaderHighlightMark>? Function() _highlights;
  final ValueChanged<int>? Function() _onHighlightTap;
  final GestureTapUpCallback? Function() _onContentTapUp;

  /// 正文上的選取。
  final SelectionService selection = SelectionService();
  final WordSegmenter _wordSegmenter = const WordSegmenter();

  /// 每次長按或取消都換號；選詞要等原生斷詞回來，期間若已取消或又長按
  /// 別處，舊結果作廢。
  int _selectionRequest = 0;

  /// 拖把手時 viewport 座標 [point] 最近的游標位置（見
  /// [TextGeometry.caretAt]）。
  SelectionPoint? caretAt(ReaderTextSelection selection, Offset point) {
    final scrollOffset = _scrollOffset();
    if (scrollOffset == null) return null;
    return _pipeline().geometry.caretAt(
      selection,
      point.translate(0, scrollOffset),
    );
  }

  /// 選取在高 [viewportHeight] 的 viewport 上要畫的東西：只算看得到的那
  /// 一段，兩端另外照開頭、結尾那個字找（選取跨好幾屏時，畫面外的段落排版
  /// 可能已經丟掉）。
  SelectionPaint paintFor(
    ReaderTextSelection selection,
    double viewportHeight,
  ) {
    const nothing = (
      boxes: <LineBox>[],
      startBox: null,
      endBox: null,
      reachAbove: null,
      reachBelow: null,
    );
    final pipeline = _pipeline();
    final geometry = pipeline.geometry;
    if (!geometry.isSelectionCurrent(selection)) {
      // 章節重新切分、換內容或樣式換代後，舊 offset 不再對應畫面。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_mounted() && identical(this.selection.selection, selection)) {
          clear();
        }
      });
      return nothing;
    }
    final scroll = _scrollOffset();
    if (scroll == null) return nothing;
    List<LineBox> within(int chapterIndex, int start, int end) => [
      for (final box in geometry.lineBoxesWithin(
        chapterIndex,
        start,
        end,
        top: scroll,
        bottom: scroll + viewportHeight,
      ))
        LineBox(
          left: box.left,
          top: box.top - scroll,
          right: box.right,
          bottom: box.bottom - scroll,
        ),
    ];
    // 開頭、結尾那個字是表情符號這類兩個單位的字時，兩個單位一起量。
    final start = selection.start;
    final startText = start.blocks.displayText;
    final firstEnd =
        start.offset + 2 <= startText.length &&
            (startText.codeUnitAt(start.offset) & 0xFC00) == 0xD800
        ? start.offset + 2
        : start.offset + 1;
    final end = selection.end;
    final endText = end.blocks.displayText;
    final lastStart =
        end.offset >= 2 &&
            (endText.codeUnitAt(end.offset - 1) & 0xFC00) == 0xDC00
        ? end.offset - 2
        : end.offset - 1;
    final starts = within(start.blocks.chapterIndex, start.offset, firstEnd);
    final ends = within(end.blocks.chapterIndex, lastStart, end.offset);
    // 能延伸到的範圍照文件索引裡第一塊、最後一塊正文的位置量，不查字形。
    final chapters = geometry.selectableChapters(selection);
    final top = _reachClosed(selection, chapters.first, forward: false)
        ? geometry.bodyEdgeOf(chapters.first, top: true)
        : null;
    final bottom = _reachClosed(selection, chapters.last, forward: true)
        ? geometry.bodyEdgeOf(chapters.last, top: false)
        : null;
    return (
      boxes: [
        for (final part in selection.parts)
          ...within(part.blocks.chapterIndex, part.range.start, part.range.end),
      ],
      startBox: starts.isEmpty ? null : starts.first,
      endBox: ends.isEmpty ? null : ends.last,
      reachAbove: top == null ? null : scroll - top,
      reachBelow: bottom == null ? null : bottom - (scroll + viewportHeight),
    );
  }

  /// 選取在 [forward] 那一側最遠只能到 [edge] 這一章：跨章時已經用掉唯一
  /// 的章界；[edge] 是相鄰的那一章；或相鄰那一章不能選（只有章名，或排好
  /// 的正文停在這一章、相鄰那一章取不到、付費、已經是書頭書尾）。相鄰章還
  /// 在載入時不知道，回傳 false，自動捲動照捲、等它排進來。
  bool _reachClosed(
    ReaderTextSelection selection,
    ChapterBlocks edge, {
    required bool forward,
  }) {
    if (selection.crossesChapter ||
        edge.chapterIndex != selection.chapterIndex) {
      return true;
    }
    final neighbor = edge.chapterIndex + (forward ? 1 : -1);
    if (neighbor < 0) return true;
    final pipeline = _pipeline();
    final blocks = pipeline.blocksOf(neighbor);
    if (blocks != null && ReaderTextSelection.bodyOf(blocks).isEmpty) {
      return true;
    }
    final center = _documentIndex.centerKey;
    final documentEdge = forward
        ? _documentIndex.forwardEdgeKey
        : _documentIndex.backwardEdgeKey ??
              (_documentIndex.metricsFor(center) == null ? null : center);
    return documentEdge?.chapterIndex == edge.chapterIndex &&
        pipeline.edgeFinal(forward: forward);
  }

  /// 文件座標 [point] 上的插圖（落在圖上才算）；沒有時回傳 null。
  IllustrationPaint? _illustrationAt(Offset point) {
    final key = _documentIndex.blockAtOffset(point.dy);
    if (key == null) return null;
    final pipeline = _pipeline();
    final blocks = pipeline.blocksOf(key.chapterIndex);
    if (blocks == null ||
        key.blockIndex >= blocks.blocks.length ||
        !blocks.blocks[key.blockIndex].isIllustration) {
      return null;
    }
    final top = _documentIndex.topOf(key);
    final paint = pipeline.paragraphCache
        .acquireEntry(key, pipeline.epoch)
        ?.illustration;
    if (top == null || paint == null) return null;
    final rect = paint.box.rect.shift(
      Offset(pipeline.layoutSpec.textPaddingLeft, top),
    );
    return rect.contains(point) ? paint : null;
  }

  Future<void> handleLongPressStart(LongPressStartDetails details) async {
    final request = ++_selectionRequest;
    final scrollOffset = _scrollOffset();
    // 長按插圖打開大圖，不選字（ADR 0050）。
    final illustration = scrollOffset == null
        ? null
        : _illustrationAt(details.localPosition.translate(0, scrollOffset));
    if (illustration != null) {
      selection.clear();
      final context = _context();
      unawaited(Feedback.forLongPress(context));
      unawaited(
        Navigator.of(
          context,
        ).push(ZoomableImageViewer.route(FileImage(File(illustration.path)))),
      );
      return;
    }
    final hit = scrollOffset == null
        ? null
        : _pipeline().geometry.glyphAt(
            details.localPosition.translate(0, scrollOffset),
          );
    if (hit == null) {
      selection.clear();
      return;
    }
    if (!_mounted() || !_selectionAllowed()) return;
    unawaited(Feedback.forLongPress(_context()));
    final epoch = _pipeline().epoch;
    final paragraphText = hit.blocks.displayText.substring(
      hit.paragraph.start,
      hit.paragraph.end,
    );
    final localOffset = hit.offset - hit.paragraph.start;
    // 先反白長按的那個字：斷詞要過一次原生呼叫，回來前不能完全沒有回饋。
    final character = WordSegmenter.characterAt(paragraphText, localOffset);
    final base = ReaderTextSelection(
      blocks: hit.blocks,
      epoch: epoch,
      range: ChapterTextRange(
        hit.paragraph.start + character.start,
        hit.paragraph.start + character.end,
      ),
    );
    selection.select(base);
    // 斷詞回來才擴成詞；這段期間選取被拖動或換掉就不擴，斷詞一直沒回來就
    // 停在單字。
    final word = await _wordSegmenter.wordAt(paragraphText, localOffset);
    if (!_mounted() ||
        request != _selectionRequest ||
        !_selectionAllowed() ||
        epoch != _pipeline().epoch ||
        !identical(_pipeline().blocksOf(hit.blocks.chapterIndex), hit.blocks) ||
        !identical(selection.selection, base) ||
        selection.dragging) {
      return;
    }
    final range = ChapterTextRange(
      hit.paragraph.start + word.start,
      hit.paragraph.start + word.end,
    );
    if (range.start == base.start.offset && range.end == base.end.offset) {
      return;
    }
    selection.select(
      ReaderTextSelection(blocks: hit.blocks, epoch: epoch, range: range),
    );
  }

  /// 取消選取，等著斷詞的那一次長按也作廢。
  void clear() {
    _selectionRequest += 1;
    selection.clear();
  }

  /// 有選取時取消它並回傳 true（返回鍵先收起選取）。
  bool dismiss() {
    if (!selection.active) return false;
    clear();
    return true;
  }

  void handleTapUp(TapUpDetails details) {
    // 選取中點正文只取消選取，不觸發翻頁或叫出選單。
    if (selection.active) {
      clear();
      return;
    }
    // 點到已畫的標註：打開那個標註，不翻頁、不叫選單。
    if (_onHighlightTap() case final onHighlightTap?) {
      final id = _marks.highlightAt(_highlights(), details.localPosition);
      if (id != null) {
        onHighlightTap(id);
        return;
      }
    }
    _onContentTapUp()?.call(details);
  }

  void dispose() => selection.dispose();
}
