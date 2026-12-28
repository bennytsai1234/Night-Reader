import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_segmenter.dart';

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

enum SelectionEdge { start, end }

/// 選取落在某一段正文裡的那部分：第幾段正文（`ReaderContent.paragraphs` 的
/// 序號）、那一段的字，與選到的部分在段內的位置。
typedef ParagraphPiece = ({
  int paragraphIndex,
  String paragraph,
  int start,
  int end,
});

/// 選取照正文段落切開（見 [ReaderTextSelection.inParagraphs]），交給上層
/// 對回原文。[contentHash] 是選取時畫面上那份正文的身分；[pieces] 照先後
/// 排、段落序號相連；[crossesIllustration] 是選取中間夾著插圖。
typedef ParagraphSelection = ({
  int chapterIndex,
  String contentHash,
  List<ParagraphPiece> pieces,
  bool crossesIllustration,
});

/// 在選取開頭留書籤要的東西（見 [ReaderTextSelection.asBookmark]）：位置
/// 已綁好那一章正文的錨點。
typedef SelectionBookmark = ({
  ReaderLocation location,
  String chapterTitle,
  String excerpt,
});

/// 把選到的字畫上標註要的東西（見 [ReaderTextSelection.asHighlight]）：
/// 開頭的位置已綁好那一章正文的錨點，[quote] 是畫到的字。
typedef SelectionHighlight = ({
  ReaderLocation location,
  String chapterTitle,
  String quote,
});

/// 在 [displayText] 的這一段正文（[paragraphStart]～[paragraphEnd]）裡，
/// 從 [start] 所在那一句的句首留一個書籤；[end] 是選取結尾，選得比一句
/// 長時清單帶到那裡。句子照朗讀的分句、在開頭所在的那一段裡切。選字選單
/// 的「書籤」與右上角的「加入書籤」共用這一套，章、章內位置、錨點與摘錄
/// 都一樣。
SelectionBookmark bookmarkInSentence({
  required String displayText,
  required String contentHash,
  required String chapterTitle,
  required int chapterIndex,
  required int paragraphStart,
  required int paragraphEnd,
  required int start,
  required int end,
}) {
  final paragraphText = displayText.substring(paragraphStart, paragraphEnd);
  final local = start - paragraphStart;
  var sentenceStart = start;
  var sentenceEnd = end;
  for (final sentence in const ReaderTtsSegmenter().segment(
    text: paragraphText,
    chapterIndex: chapterIndex,
    startOffset: local,
  )) {
    if (sentence.startCharOffset > local) break;
    if (local < sentence.endCharOffset) {
      sentenceStart = paragraphStart + sentence.startCharOffset;
      sentenceEnd = math.max(end, paragraphStart + sentence.endCharOffset);
      break;
    }
  }
  return (
    location: ReaderLocation(
      chapterIndex: chapterIndex,
      charOffset: sentenceStart,
    ).withContentIdentity(contentHash: contentHash, displayText: displayText),
    chapterTitle: chapterTitle,
    excerpt: displayText.substring(sentenceStart, sentenceEnd).trim(),
  );
}

/// 選取在 viewport 上要畫的東西：看得到的那一段的字形框（每條視覺行一個，
/// 跨章時照先後接起來）、開頭與結尾那個字的行框（不在畫面上或那一段還沒
/// 排好時是 null），以及選取能延伸到的範圍（[ReaderTextSelection] 的「能
/// 延伸到的章」從第一段正文到最後一段正文）的頂端還在 viewport 上緣上面多
/// 遠、底端還在下緣下面多遠（0 或負的是已經整個露出來；還不知道邊界在哪，
/// 例如相鄰章還在載入時是 null）：自動捲動最多捲到這裡。
typedef SelectionPaint = ({
  List<LineBox> boxes,
  LineBox? startBox,
  LineBox? endBox,
  double? reachAbove,
  double? reachBelow,
});

/// 選取的一端：哪一章（建立選取時那一章的章節內容）與章內 displayText 的
/// UTF-16 位置。兩端相等就是同一個位置（章節內容照參照比）。
typedef SelectionPoint = ({ChapterBlocks blocks, int offset});

/// 選取落在某一章裡的那一段：那一章的章節內容與章內範圍。
typedef SelectionPart = ({ChapterBlocks blocks, ChapterTextRange range});

/// 正文上的一段選取，兩端各帶章：可以跨段，最多跨一個章界（相鄰兩章，開頭
/// 那一章在前）；章名不算，選不到。兩端都停在字上：開頭不是段落分隔，結尾
/// 前一個不是段落分隔；跨章時開頭不在開頭那一章的正文結尾、結尾不在結尾那
/// 一章的正文開頭（那樣其實沒選到那一章的字）。
final class ReaderTextSelection {
  /// 同一章裡的選取。
  ReaderTextSelection({
    required ChapterBlocks blocks,
    required LayoutEpoch epoch,
    required ChapterTextRange range,
  }) : this.between(
         start: (blocks: blocks, offset: range.start),
         end: (blocks: blocks, offset: range.end),
         epoch: epoch,
       );

  /// 從 [start] 到 [end] 的選取；兩端在同一章或相鄰兩章。
  ReaderTextSelection.between({
    required this.start,
    required this.end,
    required this.epoch,
  }) : assert(
         identical(start.blocks, end.blocks)
             ? start.offset < end.offset
             : end.blocks.chapterIndex == start.blocks.chapterIndex + 1,
       ),
       assert(start.blocks.displayText.codeUnitAt(start.offset) != _lineFeed),
       assert(end.blocks.displayText.codeUnitAt(end.offset - 1) != _lineFeed);

  /// 兩端，開頭在前。章節內容是建立選取時那一章的；章節重新切分或換內容
  /// 後，這份參照就不再是目前的 ChapterBlocks，選取隨之失效。
  final SelectionPoint start;
  final SelectionPoint end;
  final LayoutEpoch epoch;

  static const int _lineFeed = 0x0A;

  /// 開頭那一章。書籤、朗讀、標註與替換規則都照這一章。
  int get chapterIndex => start.blocks.chapterIndex;

  /// 選取跨了章界（兩端在相鄰兩章）。
  bool get crossesChapter => !identical(start.blocks, end.blocks);

  /// 兩個選取的兩端都在同一個位置。
  bool sameSpan(ReaderTextSelection other) =>
      start == other.start && end == other.end;

  /// 選取在每一章裡的那一段，照先後排：同一章時一段，跨章時開頭那一章從
  /// 開頭到正文結尾、結尾那一章從正文開頭到結尾，各一段。
  List<SelectionPart> get parts => crossesChapter
      ? <SelectionPart>[
          (
            blocks: start.blocks,
            range: ChapterTextRange(start.offset, bodyOf(start.blocks).end),
          ),
          (
            blocks: end.blocks,
            range: ChapterTextRange(bodyOf(end.blocks).start, end.offset),
          ),
        ]
      : <SelectionPart>[
          (
            blocks: start.blocks,
            range: ChapterTextRange(start.offset, end.offset),
          ),
        ];

  /// 開頭那一章裡的那一段（[parts] 的第一段）。
  SelectionPart get _first => parts.first;

  /// 選到的字，照正文原樣（段落之間空一行，跨章時兩章之間也空一行；章名
  /// 不算）。插圖沒有字，選取跨過時在那個位置補一個換行，免得圖前後的兩
  /// 個字黏在一起。
  String get text => [for (final part in parts) _textOf(part)].join('\n\n');

  static String _textOf(SelectionPart part) {
    final display = part.blocks.displayText;
    final range = part.range;
    final buffer = StringBuffer();
    var cursor = range.start;
    for (final block in part.blocks.blocks) {
      if (!block.isIllustration) continue;
      final at = block.charRange.start;
      if (at >= range.end) break;
      // 選取開頭之前、或同一處有好幾張圖時不重複補。
      if (at <= cursor) continue;
      buffer.write(display.substring(cursor, at));
      buffer.write('\n');
      cursor = at;
    }
    buffer.write(display.substring(cursor, range.end));
    return buffer.toString();
  }

  /// [blocks] 的正文從第一段開頭到最後一段結尾（見 [bodyRangeOf]）。拖
  /// 把手時每一下都要用，同一份章節內容只算一次。
  static ChapterTextRange bodyOf(ChapterBlocks blocks) =>
      _bodies[blocks] ??= bodyRangeOf(blocks);

  static final Expando<ChapterTextRange> _bodies = Expando();

  /// [blocks] 的正文（章名、插圖不算）從第一段開頭到最後一段結尾；沒有
  /// 正文時是空範圍。
  static ChapterTextRange bodyRangeOf(ChapterBlocks blocks) {
    int? start;
    var end = 0;
    for (final block in blocks.sourceBlocks) {
      if (block.isTitle || block.isIllustration) continue;
      start ??= block.charRange.start;
      end = block.charRange.end;
    }
    return start == null
        ? const ChapterTextRange(0, 0)
        : ChapterTextRange(start, end);
  }

  /// 選取中間夾著插圖（插圖在選到的兩個字之間）。
  bool get crossesIllustration => parts.any(
    (part) => part.blocks.blocks.any(
      (block) =>
          block.isIllustration &&
          part.range.start < block.charRange.start &&
          block.charRange.start < part.range.end,
    ),
  );

  /// 選取照正文段落切開，每段選到的部分各一份；交給上層對回原文。只算開
  /// 頭那一章（跨章時用得到它的「隱藏」「替換」「AI 找替換規則」灰掉）。
  ParagraphSelection get inParagraphs {
    final (:blocks, :range) = _first;
    final pieces = <ParagraphPiece>[];
    int? paragraphIndex;
    ChapterTextRange? paragraph;
    void flush() {
      final current = paragraph;
      if (paragraphIndex == null || current == null) return;
      final start = math.max(range.start, current.start);
      final end = math.min(range.end, current.end);
      if (end > start) {
        pieces.add((
          paragraphIndex: paragraphIndex,
          paragraph: blocks.displayText.substring(current.start, current.end),
          start: start - current.start,
          end: end - current.start,
        ));
      }
    }

    for (final block in blocks.blocks) {
      if (block.isIllustration ||
          block.isTitle ||
          block.sourceParagraphIndex < 0) {
        continue;
      }
      if (block.sourceParagraphIndex != paragraphIndex) {
        flush();
        paragraphIndex = block.sourceParagraphIndex;
        paragraph = block.charRange;
      } else {
        paragraph = ChapterTextRange(paragraph!.start, block.charRange.end);
      }
    }
    flush();
    return (
      chapterIndex: chapterIndex,
      contentHash: blocks.contentHash,
      pieces: pieces,
      crossesIllustration: crossesIllustration,
    );
  }

  /// 在選取開頭那一句留書籤：書籤記在那一句的開頭（跳回時從整句讀起），
  /// 清單上從那一句開頭顯示到選取結尾（選得比一句短時顯示整句）；跨章時
  /// 只顯示到開頭那一章的正文結尾。句子照朗讀的分句、在開頭所在的那一段
  /// 裡切。位置和閱讀進度同一套（章內第幾個字，綁上這一章正文的身分與前
  /// 後原文）。
  SelectionBookmark get asBookmark {
    final (:blocks, :range) = _first;
    final paragraph =
        blocks.sourceParagraphRange(
          blocks.blockForCharOffset(range.start).key,
        ) ??
        range;
    return bookmarkInSentence(
      displayText: blocks.displayText,
      contentHash: blocks.contentHash,
      chapterTitle: blocks.title,
      chapterIndex: chapterIndex,
      paragraphStart: paragraph.start,
      paragraphEnd: paragraph.end,
      start: range.start,
      end: range.end,
    );
  }

  /// 選字「朗讀」的起點：選取開頭那一句的句首。分句與書籤 [asBookmark]
  /// 同一套（`bookmarkInSentence`）。
  ReaderLocation get asSpeechStart => asBookmark.location;

  /// 把選到的字畫上標註：從選取開頭畫到結尾，頭尾的空白不算（全是空白時
  /// [SelectionHighlight.quote] 是空的）；跨段時段落分隔照正文原樣記。位置
  /// 和書籤同一套（[asBookmark]）。只算開頭那一章（跨章時「標註」灰掉）。
  SelectionHighlight get asHighlight {
    final (:blocks, :range) = _first;
    final text = blocks.displayText;
    var start = range.start;
    var end = range.end;
    while (start < end && _isBlank(text.codeUnitAt(start))) {
      start++;
    }
    while (end > start && _isBlank(text.codeUnitAt(end - 1))) {
      end--;
    }
    // 選到的全是空白時 [quote] 是空的，不畫。
    return (
      location: ReaderLocation(
        chapterIndex: chapterIndex,
        charOffset: start,
      ).withContentIdentity(contentHash: blocks.contentHash, displayText: text),
      chapterTitle: blocks.title,
      quote: text.substring(start, end),
    );
  }

  /// 半形與全形空白、換行。
  static bool _isBlank(int unit) =>
      unit == 0x20 || unit == 0x3000 || unit == _lineFeed || unit == 0x09;

  /// 兩個位置的先後：先比章，再比章內位置。
  static int _compare(SelectionPoint a, SelectionPoint b) {
    final chapter = a.blocks.chapterIndex.compareTo(b.blocks.chapterIndex);
    return chapter != 0 ? chapter : a.offset.compareTo(b.offset);
  }

  /// 把 [edge] 拖到 [target]。[target] 夾在它那一章的正文裡，落在段落分隔
  /// 上時往字那邊靠；越過另一端時兩端互換（章一起換），且至少保留一個字
  /// （不拆開一個字的兩半）。跨章時開頭停在開頭那一章的正文結尾、或結尾
  /// 停在結尾那一章的正文開頭，等於沒選到那一章的字，縮回另一章。[target]
  /// 要在另一端那一章或相鄰的章（見 `TextGeometry.caretAt`）。回傳新選取
  /// 與目前拖動中的那一端。
  ({ReaderTextSelection selection, SelectionEdge edge}) moveEdge(
    SelectionEdge edge,
    SelectionPoint target,
  ) {
    final anchor = edge == SelectionEdge.start ? end : start;
    final targetBody = bodyOf(target.blocks);
    final to = (
      blocks: target.blocks,
      offset: target.offset.clamp(targetBody.start, targetBody.end).toInt(),
    );
    final order = _compare(to, anchor);
    final moving = order < 0
        ? SelectionEdge.start
        : order > 0
        ? SelectionEdge.end
        : edge;
    var low = order < 0 ? to : anchor;
    var high = order < 0 ? anchor : to;
    if (!identical(low.blocks, high.blocks)) {
      low = (blocks: low.blocks, offset: _skipBreaks(low, forward: true));
      high = (blocks: high.blocks, offset: _skipBreaks(high, forward: false));
      if (low.offset >= bodyOf(low.blocks).end) {
        low = (blocks: high.blocks, offset: bodyOf(high.blocks).start);
      } else if (high.offset <= bodyOf(high.blocks).start) {
        high = (blocks: low.blocks, offset: bodyOf(low.blocks).end);
      }
      if (!identical(low.blocks, high.blocks)) {
        return (
          selection: ReaderTextSelection.between(
            start: low,
            end: high,
            epoch: epoch,
          ),
          edge: moving,
        );
      }
    }
    final blocks = low.blocks;
    final text = blocks.displayText;
    final limits = bodyOf(blocks);
    // 另一端在這一章裡的位置；它原本在別章、縮回來時，是它換到的那一頭。
    final anchorOffset = identical(anchor.blocks, blocks)
        ? anchor.offset
        : moving == SelectionEdge.end
        ? low.offset
        : high.offset;
    var startOffset = low.offset;
    var endOffset = high.offset;
    while (startOffset < endOffset &&
        text.codeUnitAt(startOffset) == _lineFeed) {
      startOffset++;
    }
    while (endOffset > startOffset &&
        text.codeUnitAt(endOffset - 1) == _lineFeed) {
      endOffset--;
    }
    if (startOffset >= endOffset) {
      // 拖到另一端上（或兩端之間只剩段落分隔）：保留拖動那一側離另一端最近
      // 的一個字（段落分隔不算），不讓選取消失；那一側沒有字時取另一側的。
      var before = anchorOffset;
      while (before > limits.start &&
          text.codeUnitAt(before - 1) == _lineFeed) {
        before--;
      }
      var after = anchorOffset;
      while (after < limits.end && text.codeUnitAt(after) == _lineFeed) {
        after++;
      }
      final takeBefore = moving == SelectionEdge.start
          ? before > limits.start
          : after >= limits.end;
      if (takeBefore) {
        endOffset = before;
        startOffset = _isLowSurrogate(text, before - 1)
            ? before - 2
            : before - 1;
      } else {
        startOffset = after;
        endOffset = _isHighSurrogate(text, after) ? after + 2 : after + 1;
      }
    }
    return (
      selection: ReaderTextSelection(
        blocks: blocks,
        epoch: epoch,
        range: ChapterTextRange(startOffset, endOffset),
      ),
      edge: moving,
    );
  }

  /// [point] 往字那邊靠過段落分隔：開頭往後（[forward]）、結尾往前，不出
  /// 那一章的正文。
  static int _skipBreaks(SelectionPoint point, {required bool forward}) {
    final text = point.blocks.displayText;
    final body = bodyOf(point.blocks);
    var offset = point.offset;
    if (forward) {
      while (offset < body.end && text.codeUnitAt(offset) == _lineFeed) {
        offset++;
      }
    } else {
      while (offset > body.start && text.codeUnitAt(offset - 1) == _lineFeed) {
        offset--;
      }
    }
    return offset;
  }

  static bool _isHighSurrogate(String text, int index) =>
      index + 1 < text.length &&
      (text.codeUnitAt(index) & 0xFC00) == 0xD800 &&
      (text.codeUnitAt(index + 1) & 0xFC00) == 0xDC00;

  static bool _isLowSurrogate(String text, int index) =>
      index >= 1 &&
      (text.codeUnitAt(index) & 0xFC00) == 0xDC00 &&
      (text.codeUnitAt(index - 1) & 0xFC00) == 0xD800;
}

final class SelectionService extends ChangeNotifier {
  ReaderTextSelection? _selection;

  /// 正拖著把手：等斷詞回來的那次長按不把選取擴成詞，免得把手在手指下
  /// 突然換位置。
  bool dragging = false;

  /// 選字選單的「⋮」子選單開著：返回鍵先收回它，再按一次才清掉選取。
  final ValueNotifier<bool> submenuOpen = ValueNotifier<bool>(false);

  ReaderTextSelection? get selection => _selection;

  bool get active => _selection != null;

  void select(ReaderTextSelection selection) {
    _selection = selection;
    notifyListeners();
  }

  void clear() {
    if (_selection == null) return;
    _selection = null;
    notifyListeners();
  }

  @override
  void dispose() {
    submenuOpen.dispose();
    super.dispose();
  }
}
