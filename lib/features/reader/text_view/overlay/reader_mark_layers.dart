import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/widgets.dart';

import 'package:night_reader/core/chinese/chinese_text_converter.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_segmenter.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/measure/document_index.dart';
import 'package:night_reader/features/reader/text_view/pipeline/layout_pipeline.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/reader_text_colors.dart';

import 'bookmark_arrival.dart';
import 'bookmark_marks.dart';
import 'highlight_marks.dart';
import 'mark_shape.dart';
import 'tts_highlight_overlay.dart';

/// 書籤記號、標註與朗讀高亮在 viewport 上的行框。
///
/// 書籤與標註照那一章的正文找到的位置、行框都記著（[_MarksByChapter]）。行框
/// 記在文件座標上（還沒扣捲動位置，x 從正文欄左緣起算），已放行段落的座標
/// 沒變就沿用，捲動時每一幀只扣掉捲動位置、加上當下的左邊距，不重新照錨點
/// 找字、不查字形（幾何的行框只記最近一次，幾個書籤與朗讀高亮輪流查會互相
/// 擠掉）。
final class ReaderMarkGeometry {
  ReaderMarkGeometry({
    required this._pipeline,
    required this._documentIndex,
    required this._scrollOffset,
    required this._viewportHeight,
  });

  /// 目前排版世代的排版管線；換代時整份換新，所以每次都重新取。
  final LayoutPipeline Function() _pipeline;
  final DocumentIndex _documentIndex;
  final double? Function() _scrollOffset;
  final double Function() _viewportHeight;

  final _bookmarks = _MarksByChapter<_FoundBookmark>();
  final _highlights = _MarksByChapter<_FoundHighlight>();

  /// 朗讀的那一句。停止朗讀後不會再來查，正文只弱引用，用來認是不是同一份。
  ({
    ReaderTtsHighlight sentence,
    WeakReference<ChapterBlocks> blocks,
    int placement,
    List<LineBox> boxes,
  })?
  _sentence;

  /// 書籤那一行在 viewport 上的行框；那一章還沒排好的不畫。
  List<({int id, LineBox box})> bookmarkLines(List<ReaderMark> marks) {
    final scroll = _scrollOffset();
    if (scroll == null) return const [];
    final pipeline = _pipeline();
    _bookmarks.retain(pipeline, marks, (mark) => mark.id);
    final left = pipeline.layoutSpec.textPaddingLeft;
    final placement = _documentIndex.placementRevision;
    final lines = <({int id, LineBox box})>[];
    for (final (:id, :location) in marks) {
      final blocks = pipeline.blocksOf(location.chapterIndex);
      if (blocks == null || blocks.displayText.isEmpty) continue;
      final found = _findBookmark((id: id, location: location), blocks);
      var line = found.line;
      if (line == null || line.placement != placement) {
        final world = pipeline.geometry
            .columnLineBoxes(
              location.chapterIndex,
              found.offset,
              found.offset + 1,
            )
            .boxes;
        // 那一段還沒排好：這次不畫、不記，下次再看。
        if (world.isEmpty) continue;
        line = found.line = (placement: placement, box: world.first);
      }
      lines.add((id: id, box: _onScreen(line.box, left, scroll)));
    }
    return lines;
  }

  _FoundBookmark _findBookmark(ReaderMark mark, ChapterBlocks blocks) {
    final held = _bookmarks.of(blocks);
    final known = held[mark.id];
    if (known != null && identical(known.location, mark.location)) return known;
    return held[mark.id] = _FoundBookmark(
      mark.location,
      _offsetIn(blocks, mark.location),
    );
  }

  /// 書籤那一句（分句同朗讀）在 viewport 上要鋪底色的列；還沒排好的是空的。
  List<Rect> bookmarkSentence(ReaderMark mark) {
    final scroll = _scrollOffset();
    final pipeline = _pipeline();
    final blocks = pipeline.blocksOf(mark.location.chapterIndex);
    if (scroll == null || blocks == null || blocks.displayText.isEmpty) {
      return const [];
    }
    final found = _findBookmark(mark, blocks);
    final placement = _documentIndex.placementRevision;
    var sentence = found.sentence;
    if (sentence == null || sentence.placement != placement) {
      final range = _sentenceAt(blocks, found.offset);
      final world = pipeline.geometry.columnLineBoxes(
        blocks.chapterIndex,
        range.start,
        range.end,
        fill: true,
      );
      final rows = MarkShape.rowsOf(world.boxes);
      sentence = (placement: placement, rows: rows);
      if (world.complete) found.sentence = sentence;
    }
    final left = pipeline.layoutSpec.textPaddingLeft;
    return [for (final row in sentence.rows) row.translate(left, -scroll)];
  }

  static ChapterTextRange _sentenceAt(ChapterBlocks blocks, int offset) {
    final text = blocks.displayText;
    final start = offset == 0 ? 0 : text.lastIndexOf('\n', offset - 1) + 1;
    final end = text.indexOf('\n', offset);
    final paragraph = text.substring(start, end < 0 ? text.length : end);
    final sentence = const ReaderTtsSegmenter()
        .segment(
          text: paragraph,
          chapterIndex: blocks.chapterIndex,
          startOffset: offset - start,
        )
        .firstOrNull;
    return sentence == null
        ? ChapterTextRange(offset, offset + 1)
        : ChapterTextRange(
            start + sentence.startCharOffset,
            start + sentence.endCharOffset,
          );
  }

  /// 標註在 viewport 上的字形範圍；那一章還沒排好的不畫。
  List<HighlightPaint> highlightPaints(List<ReaderHighlightMark> marks) {
    final scroll = _scrollOffset();
    if (scroll == null) return const <HighlightPaint>[];
    final pipeline = _pipeline();
    _highlights.retain(pipeline, marks, (mark) => mark.id);
    final left = pipeline.layoutSpec.textPaddingLeft;
    final placement = _documentIndex.placementRevision;
    final revision = _documentIndex.revisionNumber;
    final paints = <HighlightPaint>[];
    for (final mark in marks) {
      final blocks = pipeline.blocksOf(mark.location.chapterIndex);
      if (blocks == null || blocks.displayText.isEmpty) continue;
      final found = _find(mark, blocks);
      final range = found.range;
      if (range == null) continue;
      var lines = found.lines;
      if (lines == null ||
          lines.style != mark.style ||
          lines.placement != placement ||
          // 缺了幾段的，文件索引多排進幾段後再看齊了沒。
          (!lines.complete && lines.revision != revision)) {
        final world = pipeline.geometry.columnLineBoxes(
          mark.location.chapterIndex,
          range.start,
          range.end,
          fill: mark.style == HighlightStyle.fill,
        );
        // 那一段還沒排好：這次不畫、不記，下次再看。
        if (world.boxes.isEmpty) continue;
        lines = found.lines = (
          style: mark.style,
          placement: placement,
          revision: revision,
          boxes: world.boxes,
          rows: MarkShape.rowsOf(world.boxes),
          complete: world.complete,
        );
      }
      // 跨好幾屏的標註有幾段的排版不在手上（畫面外丟掉了）時，記下的框
      // 缺了那幾段；每幀只算畫面上看得到的那一段，捲回來的段落照樣畫到。
      // 排齊的照記下的框，只畫畫面上的那幾行。
      final bottom = scroll + _viewportHeight();
      // 相鄰行決定底色的邊界，所以上下多取幾行，捲到畫面邊緣時形狀才不會變。
      final margin = _viewportHeight() / 4;
      final complete = lines.complete;
      final boxes = complete
          ? lines.boxes.where((box) => box.bottom > scroll && box.top < bottom)
          : pipeline.geometry.columnLineBoxesWithin(
              mark.location.chapterIndex,
              range.start,
              range.end,
              top: scroll - margin,
              bottom: bottom + margin,
              fill: mark.style == HighlightStyle.fill,
            );
      final rows = complete
          ? lines.rows.where(
              (row) =>
                  row.bottom > scroll - margin && row.top < bottom + margin,
            )
          : MarkShape.rowsOf(boxes);
      paints.add((
        boxes: [
          for (final box in boxes)
            if (box.bottom > scroll && box.top < bottom)
              _onScreen(box, left, scroll),
        ],
        rows: [for (final row in rows) row.translate(left, -scroll)],
        color: mark.color,
        style: mark.style,
      ));
    }
    return paints;
  }

  /// 書籤、標註一個都不剩時不再畫那一層，記下的位置與正文在這裡放掉。
  void dropBookmarks() => _bookmarks.clear();
  void dropHighlights() => _highlights.clear();

  /// viewport 上 [point] 點到的標註；同一個字有好幾個標註時取最後畫的。
  int? highlightAt(List<ReaderHighlightMark>? marks, Offset point) {
    final scroll = _scrollOffset();
    if (marks == null || marks.isEmpty || scroll == null) return null;
    final hit = _pipeline().geometry.glyphAt(point.translate(0, scroll));
    if (hit == null) return null;
    int? found;
    for (final mark in marks) {
      if (mark.location.chapterIndex != hit.blocks.chapterIndex) continue;
      final range = _find(mark, hit.blocks).range;
      if (range != null && range.containsOffset(hit.offset)) {
        if (found == null || mark.id > found) found = mark.id;
      }
    }
    return found;
  }

  /// [mark] 在 [blocks] 裡的範圍；同一份正文只找一次，找不到的也記下。
  _FoundHighlight _find(ReaderHighlightMark mark, ChapterBlocks blocks) {
    final held = _highlights.of(blocks);
    final known = held[mark.id];
    if (known != null &&
        identical(known.mark.location, mark.location) &&
        known.mark.length == mark.length &&
        known.mark.unanchoredQuote == mark.unanchoredQuote) {
      return known;
    }
    return held[mark.id] = _FoundHighlight(
      mark,
      highlightRangeIn(mark, blocks),
    );
  }

  static int _offsetIn(ChapterBlocks blocks, ReaderLocation location) {
    final text = blocks.displayText;
    return ReaderContentLocationMapper.offsetIn(
      location: location,
      displayText: text,
      contentHash: blocks.contentHash,
    ).clamp(0, text.length - 1).toInt();
  }

  /// 朗讀的那一句在 viewport 上的行框；還沒排好的是空的。
  List<LineBox> sentenceLines(ReaderTtsHighlight sentence) {
    final scroll = _scrollOffset();
    final pipeline = _pipeline();
    final blocks = pipeline.blocksOf(sentence.chapterIndex);
    if (scroll == null || blocks == null) return const <LineBox>[];
    final placement = _documentIndex.placementRevision;
    final cached = _sentence;
    final List<LineBox> boxes;
    if (cached != null &&
        cached.sentence == sentence &&
        identical(cached.blocks.target, blocks) &&
        cached.placement == placement) {
      boxes = cached.boxes;
    } else {
      final world = pipeline.geometry.columnLineBoxes(
        sentence.chapterIndex,
        sentence.sentenceStart,
        sentence.sentenceEnd,
        fill: true,
      );
      boxes = world.boxes;
      _sentence = world.complete
          ? (
              sentence: sentence,
              blocks: WeakReference(blocks),
              placement: placement,
              boxes: boxes,
            )
          : null;
    }
    final left = pipeline.layoutSpec.textPaddingLeft;
    return [for (final box in boxes) _onScreen(box, left, scroll)];
  }

  /// 標註在那一章正文裡的範圍：開頭照錨點找回（正文變了照前後原文），往
  /// 後數記下的那麼多個字，段落分隔不算（分段和畫的時候不同也畫到同一段
  /// 字的結尾），不超出那一章。沒有錨點的照記下的原文核對，見
  /// [_unanchoredRangeIn]；那一章找不到原文時是 null，不畫。
  @visibleForTesting
  static ChapterTextRange? highlightRangeIn(
    ReaderHighlightMark mark,
    ChapterBlocks blocks,
  ) {
    final text = blocks.displayText;
    final start = _offsetIn(blocks, mark.location);
    if (mark.unanchoredQuote case final quote?) {
      return _unanchoredRangeIn(text, quote, near: start);
    }
    var end = start;
    var remaining = math.max(1, mark.length);
    while (end < text.length && remaining > 0) {
      if (text.codeUnitAt(end) != 0x0A) remaining--;
      end++;
    }
    return ChapterTextRange(start, end);
  }

  /// 沒有錨點的標註（從 Legado 的備份轉來的）：Legado 記的位置算進章名與
  /// 段首縮排、正文也可能和這台不同（替換規則、書源），原文更可能被讀者
  /// 在 Legado 的書籤裡改過，所以記下的位置不一定就是 [quote]。在那一章
  /// 找 [quote]，空白與換行不算（Legado 選到的字含段首縮排），取離記下的
  /// 位置 [near] 最近的一處（位置上就是原文時就是那裡）；找不到是 null。
  ///
  /// 正文照閱讀設定的繁簡轉換顯示，原文是 Legado 畫面上的寫法：[quote]
  /// 原樣、簡轉繁、繁轉簡（和正文同一套轉換）各找一次，讀者怎麼切換都
  /// 對得上。找的是畫面上的正文，轉換後字數變了也不用換算位置。
  static ChapterTextRange? _unanchoredRangeIn(
    String text,
    String quote, {
    required int near,
  }) {
    final wanted = {
      for (final convertType in const [0, 1, 2])
        String.fromCharCodes(
          _converter
              .convert(quote, convertType: convertType)
              .codeUnits
              .where((unit) => !_isBlank(unit)),
        ),
    }..remove('');
    if (wanted.isEmpty) return null;
    // 去掉空白後的正文，記下每個字在原本正文裡的位置。
    final kept = <int>[];
    final positions = <int>[];
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (_isBlank(unit)) continue;
      kept.add(unit);
      positions.add(i);
    }
    final haystack = String.fromCharCodes(kept);
    ChapterTextRange? best;
    var bestDistance = 0;
    for (final words in wanted) {
      for (
        var at = haystack.indexOf(words);
        at >= 0;
        at = haystack.indexOf(words, at + 1)
      ) {
        final start = positions[at];
        final distance = (start - near).abs();
        if (best == null || distance < bestDistance) {
          best = ChapterTextRange(start, positions[at + words.length - 1] + 1);
          bestDistance = distance;
        }
      }
    }
    return best;
  }

  static const ChineseTextConverter _converter = ChineseTextConverter();

  /// 空白與換行，含全形空白（段首縮排）。
  static bool _isBlank(int unit) =>
      unit <= 0x20 ||
      unit == 0xA0 ||
      unit == 0x3000 ||
      unit == 0xFEFF ||
      (unit >= 0x2000 && unit <= 0x200B);

  static LineBox _onScreen(LineBox box, double left, double scroll) => LineBox(
    left: left + box.left,
    top: box.top - scroll,
    right: left + box.right,
    bottom: box.bottom - scroll,
  );
}

/// 一個書籤在那一章正文裡的位置，與它那一行的框（文件座標）。
final class _FoundBookmark {
  _FoundBookmark(this.location, this.offset);

  final ReaderLocation location;
  final int offset;
  ({int placement, LineBox box})? line;

  /// 剛加的那一句要鋪底色的列；沒亮過的是 null。
  ({int placement, List<Rect> rows})? sentence;
}

/// 一個標註在那一章正文裡的範圍（找不到原文時是 null），與它的行框（文件
/// 座標）。
final class _FoundHighlight {
  _FoundHighlight(this.mark, this.range);

  final ReaderHighlightMark mark;
  final ChapterTextRange? range;
  ({
    HighlightStyle style,
    int placement,
    int revision,
    List<LineBox> boxes,
    List<Rect> rows,
    bool complete,
  })?
  lines;
}

/// 找到的記號照章分開記，每章一份，綁著那一章當下的正文。整本書的記號都會
/// 交進來，只有還排在文件裡的章留著：章節退場或整份換新時，那一章記下的
/// 一起放掉，不替排版管線多留一份正文。
final class _MarksByChapter<T> {
  final Map<int, ({ChapterBlocks blocks, Map<int, T> found})> _chapters = {};
  Object? _marks;

  /// 畫之前呼叫：放掉已經不在的章，以及 [marks] 換一份後拿掉的記號。
  void retain<M>(LayoutPipeline pipeline, List<M> marks, int Function(M) id) {
    _chapters.removeWhere(
      (chapter, held) => !identical(pipeline.blocksOf(chapter), held.blocks),
    );
    if (identical(_marks, marks)) return;
    _marks = marks;
    final ids = {for (final mark in marks) id(mark)};
    _chapters.removeWhere((_, held) {
      held.found.removeWhere((id, _) => !ids.contains(id));
      return held.found.isEmpty;
    });
  }

  Map<int, T> of(ChapterBlocks blocks) {
    final held = _chapters[blocks.chapterIndex];
    if (held != null && identical(held.blocks, blocks)) return held.found;
    final found = <int, T>{};
    _chapters[blocks.chapterIndex] = (blocks: blocks, found: found);
    return found;
  }

  void clear() {
    _chapters.clear();
    _marks = null;
  }
}

/// 墊在正文下、跟著捲動的三層：標註、書籤（含剛加的那一句）、朗讀高亮（由下而上）。底色
/// 畫在字的下面，字保持原色。
/// 每一層只在有東西要畫時才跟著捲動每一幀重建。
final class ReaderMarkLayers extends StatelessWidget {
  const ReaderMarkLayers({
    super.key,
    required this.geometry,
    required this.scroll,
    required this.textLeft,
    required this.highlightColor,
    required this.highlightStrength,
    this.highlights,
    this.marks,
    this.ttsHighlight,
  });

  final ReaderMarkGeometry geometry;

  /// 正文的捲動；捲動時有東西要畫的層跟著重建。
  final Listenable scroll;

  /// 正文欄的左緣（viewport 座標），書籤記號畫在它左邊的邊距裡。
  final double textLeft;

  /// 書籤記號與朗讀高亮的顏色；[highlightStrength] 只套在朗讀高亮和剛加
  /// 書籤的那一句。
  final Color highlightColor;
  final double highlightStrength;
  final ValueListenable<List<ReaderHighlightMark>>? highlights;
  final ValueListenable<List<ReaderMark>?>? marks;
  final ReaderTtsHighlight? ttsHighlight;

  @override
  Widget build(BuildContext context) {
    final tts = ttsHighlight;
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: <Widget>[
        if (highlights case final highlights?)
          Positioned.fill(
            // 標註只畫在正文可視區內（同朗讀高亮）。
            child: ClipRect(
              child: ValueListenableBuilder(
                valueListenable: highlights,
                builder: (context, items, _) {
                  if (items.isEmpty) {
                    geometry.dropHighlights();
                    return const SizedBox.shrink();
                  }
                  return ListenableBuilder(
                    listenable: scroll,
                    builder: (context, _) {
                      final paints = geometry.highlightPaints(items);
                      if (paints.isEmpty) return const SizedBox.shrink();
                      return HighlightMarksOverlay(items: paints);
                    },
                  );
                },
              ),
            ),
          ),
        if (marks case final marks?)
          Positioned.fill(
            child: _BookmarkLayer(
              geometry: geometry,
              scroll: scroll,
              marks: marks,
              highlights: highlights,
              ttsHighlight: tts,
              textLeft: textLeft,
              color: highlightColor,
              flash: ReaderTextColors.of(context)
                  .highlightFill(highlightColor, highlightStrength),
            ),
          ),
        if (tts != null && tts.isValid)
          Positioned.fill(
            // 朗讀高亮只畫在正文可視區內，捲到邊緣的句子不會在邊距與頁尾區
            // 留下沒有字的色帶。
            child: ClipRect(
              child: ListenableBuilder(
                listenable: scroll,
                builder: (context, _) => TtsHighlightOverlay(
                  sentence: geometry.sentenceLines(tts),
                  color: ReaderTextColors.of(context)
                      .highlightFill(highlightColor, highlightStrength),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 書籤的短線，和剛加的那一句亮一下。動畫只重畫這一層，不重建、不排版，
/// 正文不動。
final class _BookmarkLayer extends StatefulWidget {
  const _BookmarkLayer({
    required this.geometry,
    required this.scroll,
    required this.marks,
    required this.highlights,
    required this.ttsHighlight,
    required this.textLeft,
    required this.color,
    required this.flash,
  });

  final ReaderMarkGeometry geometry;
  final Listenable scroll;
  final ValueListenable<List<ReaderMark>?> marks;
  final ValueListenable<List<ReaderHighlightMark>>? highlights;
  final ReaderTtsHighlight? ttsHighlight;
  final double textLeft;
  final Color color;

  /// 那一句亮到底的底色，同朗讀高亮。
  final Color flash;

  @override
  State<_BookmarkLayer> createState() => _BookmarkLayerState();
}

class _BookmarkLayerState extends State<_BookmarkLayer>
    with TickerProviderStateMixin {
  late BookmarkArrival _arrivals = _open();

  BookmarkArrival _open() => BookmarkArrival(
    vsync: this,
    onSettled: () => setState(() {}),
    marks: widget.marks.value,
  );

  @override
  void initState() {
    super.initState();
    widget.marks.addListener(_onMarks);
  }

  @override
  void didUpdateWidget(_BookmarkLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.marks == widget.marks) return;
    oldWidget.marks.removeListener(_onMarks);
    widget.marks.addListener(_onMarks);
    _arrivals.dispose();
    _arrivals = _open();
  }

  @override
  void dispose() {
    widget.marks.removeListener(_onMarks);
    _arrivals.dispose();
    super.dispose();
  }

  void _onMarks() => setState(
    () => _arrivals.update(
      widget.marks.value,
      still: MediaQuery.disableAnimationsOf(context),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final drawn = _arrivals.drawn;
    if (drawn.isEmpty) {
      widget.geometry.dropBookmarks();
      return const SizedBox.shrink();
    }
    final glowing = _arrivals.glowing.toList();
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.scroll,
        if (glowing.isNotEmpty) widget.highlights,
      ]),
      builder: (context, _) {
        final lines = widget.geometry.bookmarkLines(drawn);
        if (lines.isEmpty) return const SizedBox.shrink();
        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            // 底色只畫在正文可視區內（同朗讀高亮）。
            if (glowing.isNotEmpty) ClipRect(child: _flash(glowing)),
            BookmarkMarksOverlay(
              lines: [for (final line in lines) line.box],
              growth: {
                for (final (i, line) in lines.indexed)
                  i: ?_arrivals.growthOf(line.id),
              },
              textLeft: widget.textLeft,
              color: widget.color,
            ),
          ],
        );
      },
    );
  }

  Widget _flash(List<({ReaderMark mark, Animation<double> glow})> glowing) {
    final tts = widget.ttsHighlight;
    return BookmarkFlashOverlay(
      sentences: [
        for (final (:mark, :glow) in glowing)
          (rows: widget.geometry.bookmarkSentence(mark), glow: glow),
      ],
      covered: [
        if (widget.highlights?.value case final highlights?)
          for (final paint in widget.geometry.highlightPaints(highlights))
            if (paint.style == HighlightStyle.fill) paint.rows,
        if (tts != null && tts.isValid)
          MarkShape.rowsOf(widget.geometry.sentenceLines(tts)),
      ],
      color: widget.flash,
    );
  }
}
