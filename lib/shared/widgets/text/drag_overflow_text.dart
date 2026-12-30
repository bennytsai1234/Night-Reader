import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/core/input/native_touch.dart';

import '../../theme/app_tokens.dart';
import '../skeleton/skeleton_text.dart';
import 'ui_text.dart';

/// 算得出一行一定放得下的短標題，不必先排一次字才知道（清單、選單一格換上
/// 很多列時，每一列都省一次）。寧可說不確定：說放得下卻放不下，字會被切掉
/// 又拖不動。
///
/// 只認單純字串，而且每個字都是一格寬以內的常用字（[_plainUnit]）；表情符號、
/// 組合字、由右到左的文字都照舊先排。每個字當成 [_roomPerGlyph] 個字級寬：
/// 一般字型不到一個字級，介面字型是使用者選的，留餘量。
@visibleForTesting
bool surelyFitsOneLine(TextSpan span, TextScaler textScaler, double maxWidth) {
  final text = span.text;
  final style = span.style;
  if (text == null || span.children != null || style == null) return false;
  if ((style.wordSpacing ?? 0) != 0) return false;
  final glyph =
      textScaler.scale(style.fontSize ?? kDefaultFontSize) * _roomPerGlyph +
      math.max(0, style.letterSpacing ?? 0);
  if (text.length * glyph > maxWidth) return false;
  return text.codeUnits.every(_plainUnit);
}

const double _roomPerGlyph = 1.5;

/// 英數與半形標點、常用的西文標點、注音、假名、漢字、全形標點與英數。假名的
/// 濁點（組合字）與控制字元不算。
bool _plainUnit(int unit) =>
    (unit >= 0x20 && unit <= 0x7E) ||
    (unit >= 0x4E00 && unit <= 0x9FFF) ||
    (unit >= 0x3001 && unit <= 0x301C) ||
    (unit >= 0xFF01 && unit <= 0xFF5E) ||
    (unit >= 0x3041 && unit <= 0x3096) ||
    (unit >= 0x30A0 && unit <= 0x30FF) ||
    (unit >= 0x3105 && unit <= 0x312F) ||
    (unit >= 0x3400 && unit <= 0x4DBF) ||
    const {0xB7, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026}.contains(unit);

/// 文字放得下時照原本的行數與排版；放不下時前幾行照常換行，最後一行接著排
/// 剩下的字，讀者可以左右拖動看完，不會自動跑馬燈，也不把卡片撐寬
///
///
/// 以實際欄寬、字級與系統的粗體、字距覆寫量測 [Text]：沒有限制行數的文字
/// 照常換行，不會被改成可拖。混合字樣的 [Text.rich] 放不下時整段排成一行拖。
/// 文字已經拖到邊上、還往邊外拖時，手勢讓給外層（列的滑動動作、換頁）；
/// 手勢途中才拖到邊上時，剩下的位移接著拖外層的分頁，放開後停到整頁。
/// 外層分頁已經在該方向的邊界時，手勢留在字上，同一次手勢反向可以拉回。
/// 可拖的那一行在還有字的那一側淡出一小段（[_EdgeFadeMask]），拖到底就不淡。
/// 骨架照同一套排法畫（[dragOverflowCut]、[dragOverflowTailSpan]）。
class DragOverflowText extends StatelessWidget {
  const DragOverflowText({
    super.key,
    required this.child,
    this.wholeGlyphEdge = false,
  });

  final Text child;

  /// 只有一行、放不下時，可拖的那一行收窄到最後一個放得下的完整字：停著時
  /// 裁切邊不切在半個字上，外層跟著縮（膠囊）。一個完整的字都放不下時照欄寬。
  final bool wholeGlyphEdge;

  @override
  Widget build(BuildContext context) {
    final child = this.child is UiText
        ? (this.child as UiText).displayText(context)
        : this.child;
    // 介面文字（UiText）要把字墨置中：原樣回傳時 UiText 自己會做，轉成簡體的與拖曳版
    // 在這裡包。一般 Text（閱讀器頁首頁尾的資訊列，骨架條對著畫出來的字）不動。
    final centersInk = this.child is UiText;
    final centersItself = identical(child, this.child);
    Widget centered(Widget widget) =>
        centersInk && !centersItself ? InkCentered(child: widget) : widget;
    // 上次量到放得下的那一段：欄寬一格一格在變（進出多選、列尾收合）時，只要
    // 還排得下一行就給同一個元件，不重新量。
    Widget? fitted;
    Object? fittedFor;
    var fittedWidth = double.infinity;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth || constraints.maxWidth <= 0) {
          return centered(child);
        }

        final defaults = DefaultTextStyle.of(context);
        final maxLines = child.maxLines ?? defaults.maxLines;
        if (maxLines == null) return centered(child);
        final textAlign =
            child.textAlign ?? defaults.textAlign ?? TextAlign.start;
        final span = skeletonTextSpan(
          context,
          text: child.data,
          child: child.textSpan,
          style: child.style,
        );
        final textScaler = child.textScaler ?? MediaQuery.textScalerOf(context);
        if (surelyFitsOneLine(span, textScaler, constraints.maxWidth)) {
          return centered(child);
        }
        final textDirection = child.textDirection ?? Directionality.of(context);
        final locale = child.locale ?? Localizations.maybeLocaleOf(context);
        final textHeightBehavior =
            child.textHeightBehavior ?? defaults.textHeightBehavior;
        final textWidthBasis = child.textWidthBasis ?? defaults.textWidthBasis;
        final measured = (
          span,
          maxLines,
          textAlign,
          textDirection,
          textScaler,
          locale,
          textHeightBehavior,
          textWidthBasis,
        );
        if (constraints.maxWidth >= fittedWidth && measured == fittedFor) {
          return fitted!;
        }
        final painter = TextPainter(
          text: span,
          textAlign: textAlign,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          strutStyle: child.strutStyle,
          textHeightBehavior: textHeightBehavior,
          textWidthBasis: textWidthBasis,
          maxLines: maxLines,
          ellipsis: '…',
        )..layout(maxWidth: constraints.maxWidth);
        final exceeds = painter.didExceedMaxLines;
        final height = painter.height;
        final data = child.data;
        final cut = exceeds && data != null ? dragOverflowCut(painter) : 0;
        final oneLine = painter.maxIntrinsicWidth;
        painter.dispose();
        if (!exceeds) {
          // 折成幾行才放得下的不算：欄寬變了要重排。
          if (oneLine <= constraints.maxWidth) {
            fittedWidth = oneLine;
            fittedFor = measured;
            return fitted = centered(child);
          }
          return centered(child);
        }

        // 介面文字每一段各自置中字墨：可拖的那一行包在捲動裡，從外面量不到
        // 它的基線（會拿整行高度當基線，字偏高約 0.2 個字高）。
        Widget text(InlineSpan span, {int? maxLines, bool softWrap = true}) {
          final text = Text.rich(
            span,
            style: child.style,
            strutStyle: child.strutStyle,
            textAlign: child.textAlign,
            textDirection: child.textDirection,
            locale: child.locale,
            softWrap: softWrap,
            overflow: TextOverflow.clip,
            textScaler: child.textScaler,
            maxLines: maxLines,
            textWidthBasis: child.textWidthBasis,
            textHeightBehavior: child.textHeightBehavior,
            selectionColor: child.selectionColor,
          );
          return centersInk ? InkCentered(child: text) : text;
        }

        final tail = dragOverflowTailSpan(
          data == null ? child.textSpan! : TextSpan(text: data.substring(cut)),
        );
        final width = wholeGlyphEdge && maxLines == 1
            ? _wholeGlyphWidth(context, tail, constraints.maxWidth)
            : constraints.maxWidth;
        // 高度維持原本幾行的高，書卡、分組清單與漫畫換章分隔的上下內容
        // 不移位；行高取整差的零點幾像素裁掉。
        final dragText = Semantics(
          label: child.semanticsLabel ?? data ?? child.textSpan!.toPlainText(),
          excludeSemantics: true,
          child: SizedBox(
            width: width == constraints.maxWidth ? null : width,
            height: height,
            child: ClipRect(
              child: OverflowBox(
                alignment: AlignmentDirectional.topStart,
                maxHeight: double.infinity,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (cut > 0)
                      text(
                        TextSpan(text: _trimBreak(data!.substring(0, cut))),
                        maxLines: maxLines - 1,
                      ),
                    _DragLine(
                      // 清單重用卡片時，新的字不沿用上一段的橫向位置。
                      key: ValueKey(tail.toPlainText()),
                      width: width,
                      child: text(tail, softWrap: false),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        return dragText;
      },
    );
  }

  /// 排成一行的 [tail] 停著時露出的寬度：從捲動起點那一側（由左往右是左邊，
  /// 由右往左是右邊）量到 [maxWidth] 內最後一個完整的字（字素）的外緣；一個
  /// 完整的字都放不下時是 [maxWidth]。照畫面位置查裁切邊附近固定幾個字，
  /// 查的次數不隨字數增加；左右混排的字也照畫出來的位置量。
  double _wholeGlyphWidth(
    BuildContext context,
    InlineSpan tail,
    double maxWidth,
  ) {
    final defaults = DefaultTextStyle.of(context);
    // 和畫出來的那一行同樣的對齊與寬度基準：置中時尾端空白會移動每個字。
    final painter = TextPainter(
      text: skeletonTextSpan(context, child: tail, style: child.style),
      textAlign: child.textAlign ?? defaults.textAlign ?? TextAlign.start,
      textDirection: child.textDirection ?? Directionality.of(context),
      textScaler: child.textScaler ?? MediaQuery.textScalerOf(context),
      locale: child.locale ?? Localizations.maybeLocaleOf(context),
      strutStyle: child.strutStyle,
      textHeightBehavior:
          child.textHeightBehavior ?? defaults.textHeightBehavior,
      textWidthBasis: child.textWidthBasis ?? defaults.textWidthBasis,
    )..layout();
    try {
      // 可拖那一行的捲動方向跟著外層的書寫方向：由右往左時停著露出右端，
      // 裁切邊在左邊。
      final fromLeft = Directionality.of(context) == TextDirection.ltr;
      final clip = fromLeft ? maxWidth : painter.width - maxWidth;
      final y = painter.height / 2;
      final closest = painter.getClosestGlyphForOffset(Offset(clip, y));
      if (closest == null) return maxWidth;

      // 連字時最靠近的字不一定蓋到裁切邊，壓在邊上的可能是它前後的字，
      // 或是裁切邊上那個插入點前後的字。
      final range = closest.graphemeClusterCodeUnitRange;
      final caret = painter.getPositionForOffset(Offset(clip, y)).offset;
      final text = painter.plainText;
      Rect? cut;
      TextRange? cutRange;
      for (final candidate in {
        range,
        _graphemeBefore(text, range.start),
        _graphemeAfter(text, range.end),
        _graphemeBefore(text, caret),
        _graphemeAfter(text, caret),
      }) {
        if (candidate.isCollapsed) continue;
        final bounds = _bounds(painter, candidate);
        if (bounds != null &&
            bounds.left < clip - _edgeTolerance &&
            bounds.right > clip + _edgeTolerance) {
          cut = bounds;
          cutRange = candidate;
          break;
        }
      }
      // 沒有字壓在裁切邊上：整個欄寬都只露出完整的字。
      if (cut == null) return maxWidth;

      // 壓在邊上的字整個收到看不到的那一側；它就是起點那一側的第一個字時，
      // 一個完整的字都放不下。
      final first = painter.getClosestGlyphForOffset(
        Offset(fromLeft ? 0 : painter.width, y),
      );
      if (first?.graphemeClusterCodeUnitRange == cutRange) return maxWidth;
      final edge = fromLeft ? cut.left : painter.width - cut.right;
      return edge > 0 && edge < maxWidth ? edge : maxWidth;
    } finally {
      painter.dispose();
    }
  }

  /// 字框超出裁切邊不到這麼多（遠小於一個實體像素）時當作沒被切到：排版的
  /// 浮點誤差會讓剛好貼齊的字超出一點點。
  static const _edgeTolerance = 0.01;

  /// [text] 在 [offset] 前面那一個字（字素）；在開頭時是空的。
  static TextRange _graphemeBefore(String text, int offset) {
    final range = CharacterRange.at(text, offset)..moveBack();
    return TextRange(
      start: range.stringBeforeLength,
      end: range.stringBeforeLength + range.current.length,
    );
  }

  /// [text] 從 [offset] 起的那一個字（字素）；在結尾時是空的。
  static TextRange _graphemeAfter(String text, int offset) {
    final range = CharacterRange.at(text, offset)..moveNext();
    return TextRange(start: offset, end: offset + range.current.length);
  }

  /// [range] 那幾個字畫出來的範圍；量不到時是 null。
  static Rect? _bounds(TextPainter painter, TextRange range) {
    final boxes = painter.getBoxesForSelection(
      TextSelection(baseOffset: range.start, extentOffset: range.end),
    );
    if (boxes.isEmpty) return null;
    return boxes
        .map((box) => box.toRect())
        .reduce((a, b) => a.expandToInclude(b));
  }
}

/// 可拖的那一行：橫向捲動；已經在邊上、還往邊外拖時不接手勢。手勢途中才
/// 拖到邊上時，剩下的位移接著拖外層的水平捲動（主頁分頁），放開後停到整頁。
class _DragLine extends StatefulWidget {
  const _DragLine({super.key, required this.width, required this.child});

  final double width;
  final Widget child;

  @override
  State<_DragLine> createState() => _DragLineState();
}

class _DragLineState extends State<_DragLine> {
  final _controller = ScrollController();

  /// 外層的分頁捲動（主頁的分頁）；第一次拖到邊界時才找。
  ScrollableState? _pagerState;
  ScrollPosition? _pagerPosition;

  /// 已經把剩下的位移交給外層分頁的那次拖曳。用分頁自己的拖曳活動，
  /// 拖曳期間才不會被 `jumpTo` 的吸附拉回去；放開後由分頁的 physics
  /// 停到整頁。
  Drag? _pagerDrag;

  /// 這一次手勢已經把剩下的位移交給外層；到放開前都給外層，不拉回字。
  bool _handedOff = false;

  /// 目前這條手勢的辨識器；系統取消時它會記下來。
  _EdgeYieldingDragRecognizer? _recognizer;

  @override
  void dispose() {
    if (_pagerAlive) _pagerDrag?.cancel();
    _controller.dispose();
    super.dispose();
  }

  /// 接手的外層分頁還在，而且沒有被換掉（鎖住分頁時 Flutter 會換一個
  /// 新的 ScrollPosition）。
  bool get _pagerAlive {
    final state = _pagerState;
    if (state == null || !state.mounted) return false;
    final position = state.position;
    return identical(position, _pagerPosition) && position.hasContentDimensions;
  }

  void _move(DragUpdateDetails details) {
    if (!_controller.hasClients) return;
    if (_handedOff) {
      if (!_pagerAlive) {
        _endHandoff();
        return;
      }
      _pagerDrag?.update(details);
      return;
    }
    final position = _controller.position;
    final target = (position.pixels - details.delta.dx).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    // 字吃掉的手指位移；剩下的是拖到邊界後多出來的，交給外層。
    final consumed = position.pixels - target;
    final remaining = details.delta.dx - consumed;
    if (target != position.pixels) _controller.jumpTo(target);
    if (remaining.abs() > 0.01) _startHandoff(details, remaining);
  }

  /// 找最近的外層分頁：往上會先經過書架的直向清單，跳過它。
  ScrollableState? _findPager() {
    ScrollableState? found;
    context.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is Scrollable &&
          axisDirectionToAxis(widget.axisDirection) == Axis.horizontal) {
        final state = (element as StatefulElement).state;
        if (state is ScrollableState && _isPaged(state.position.physics)) {
          found = state;
          return false;
        }
      }
      return true;
    });
    return found;
  }

  /// 一次拖動會經過好幾層捲動物件；只有分頁那種才接手剩下的位移。
  /// 分頁列鎖住（整頁編輯）時不接手。
  bool _isPaged(ScrollPhysics physics) {
    var paged = false;
    ScrollPhysics? current = physics;
    while (current != null) {
      if (current is NeverScrollableScrollPhysics) return false;
      if (current is PageScrollPhysics) paged = true;
      current = current.parent;
    }
    return paged;
  }

  /// 書名已經在邊界、外層分頁還能往這個方向動時才讓給外層；分頁也在
  /// 邊界（只有一頁或末頁）時留下來，同一次手勢反向才拉得回字。
  bool _pagerCanMove(double dx) {
    final state = _findPager();
    // 沒有可接手的分頁（例如列的滑動動作）：照舊在邊界讓給外層。
    if (state == null || !state.mounted) return true;
    final position = state.position;
    if (position is! ScrollPositionWithSingleContext ||
        !position.hasContentDimensions) {
      return true;
    }
    final target = (position.pixels - dx).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    return (target - position.pixels).abs() > 0.01;
  }

  /// 開始接手：分頁要真的能往這個方向動，才把拖曳交出去。分頁已經在
  /// 邊界時不接手，同一次手勢反向才拉得回字。
  void _startHandoff(DragUpdateDetails details, double remaining) {
    final state = _pagerState ??= _findPager();
    if (state == null || !state.mounted) return;
    final position = state.position;
    if (position is! ScrollPositionWithSingleContext ||
        !position.hasContentDimensions) {
      return;
    }
    final target = (position.pixels - remaining).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() < 0.01) return;

    _pagerPosition = position;
    _pagerDrag =
        position.drag(
          DragStartDetails(
            globalPosition: details.globalPosition,
            localPosition: details.localPosition,
            sourceTimeStamp: details.sourceTimeStamp,
          ),
          () {},
        )..update(
          DragUpdateDetails(
            globalPosition: details.globalPosition,
            localPosition: details.localPosition,
            delta: Offset(remaining, 0),
            primaryDelta: remaining,
            sourceTimeStamp: details.sourceTimeStamp,
          ),
        );
    _handedOff = true;
  }

  void _settle(DragEndDetails details) {
    // 系統取消（例如來電、手勢被搶走）不該照最後的速度甩到下一頁。
    if (_recognizer?.cancelled ?? false) {
      _cancel();
      return;
    }
    final velocity = TouchRelease.velocityOr(details.velocity)
        .pixelsPerSecond
        .dx;
    final drag = _pagerDrag;
    if (_handedOff && drag != null) {
      if (_pagerAlive) {
        drag.end(
          DragEndDetails(
            velocity: Velocity(pixelsPerSecond: Offset(velocity, 0)),
            primaryVelocity: velocity,
          ),
        );
      }
      _endHandoff();
      return;
    }
    _endHandoff();
    if (!_controller.hasClients) return;
    if (velocity.abs() < kMinFlingVelocity) return;
    final position = _controller.position;
    _controller.animateTo(
      (position.pixels - velocity * 0.25).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 300),
      curve: Curves.decelerate,
    );
  }

  void _cancel() {
    if (_handedOff && _pagerAlive) _pagerDrag?.cancel();
    _endHandoff();
  }

  void _endHandoff() {
    _handedOff = false;
    _pagerDrag = null;
    _pagerState = null;
    _pagerPosition = null;
  }

  @override
  Widget build(BuildContext context) {
    final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
    return RawGestureDetector(
      gestures: {
        _EdgeYieldingDragRecognizer:
            GestureRecognizerFactoryWithHandlers<_EdgeYieldingDragRecognizer>(
              () {
                final recognizer = _EdgeYieldingDragRecognizer(
                  _controller,
                  canHandOff: _pagerCanMove,
                );
                _recognizer = recognizer;
                return recognizer;
              },
              (recognizer) => recognizer
                ..gestureSettings = gestureSettings
                ..onStart = ((_) => _endHandoff())
                ..onUpdate = _move
                ..onEnd = _settle
                ..onCancel = _cancel,
            ),
      },
      child: _EdgeFadeMask(
        controller: _controller,
        child: SingleChildScrollView(
          controller: _controller,
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: widget.width),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// 可拖的那一行，還有字的那一側淡出 [_width] 寬，看得出後面還有。離底不到
/// 這麼寬時照剩下的寬度淡，拖到底剛好淡完，不會跳一下。
///
/// 淡的是字本身，不疊底色：同一行字會放在卡片、玻璃、封面與按下的高亮上。
/// 排出來放得下時不開圖層。
class _EdgeFadeMask extends SingleChildRenderObjectWidget {
  const _EdgeFadeMask({required this.controller, required super.child});

  final ScrollController controller;

  @override
  _RenderEdgeFadeMask createRenderObject(BuildContext context) =>
      _RenderEdgeFadeMask(controller);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderEdgeFadeMask renderObject,
  ) => renderObject.controller = controller;
}

class _RenderEdgeFadeMask extends RenderProxyBox {
  _RenderEdgeFadeMask(this._controller);

  /// 和其他淡出（頁首、分頁列）同一段。
  static const double _width = AppGlass.headerFadeHeight;

  ScrollController _controller;
  set controller(ScrollController value) {
    if (identical(value, _controller)) return;
    if (attached) {
      _controller.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _controller = value;
    markNeedsLayout();
  }

  bool _overflows = false;

  @override
  bool get alwaysNeedsCompositing => _overflows;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _controller.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    // 裡面的捲動排完才知道放不放得下。
    final overflows = _controller.position.maxScrollExtent > 0;
    if (overflows == _overflows) return;
    _overflows = overflows;
    markNeedsCompositingBitsUpdate();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_overflows || size.isEmpty) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final position = _controller.position;
    final widest = math.min(_width, size.width / 2);
    final before = math.min(widest, position.extentBefore);
    final after = math.min(widest, position.extentAfter);
    // 由右往左排時，捲動的起點在右邊。
    final fromLeft = position.axisDirection == AxisDirection.right;
    const solid = Color(0xFF000000);
    const clear = Color(0x00000000);
    // 靠邊的那一格照還剩多少字淡：剩得少時不會淡到全透明。
    Color edge(double fade) => Color.lerp(solid, clear, fade / widest)!;
    final (left, right) = fromLeft ? (before, after) : (after, before);
    final mask = layer is ShaderMaskLayer
        ? layer! as ShaderMaskLayer
        : ShaderMaskLayer();
    layer = mask
      ..shader = LinearGradient(
        colors: [edge(left), solid, solid, edge(right)],
        stops: [0, left / size.width, 1 - right / size.width, 1],
      ).createShader(Offset.zero & size)
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(mask, super.paint, offset);
  }
}

/// 橫向拖動，但文字已經拖到左邊、還往右拖（或在右邊往左拖）時不接，讓外層
/// 的橫向手勢（列的滑動動作、換頁）贏。
class _EdgeYieldingDragRecognizer extends HorizontalDragGestureRecognizer {
  _EdgeYieldingDragRecognizer(this._controller, {this.canHandOff});

  final ScrollController _controller;

  /// 外層分頁能不能往手指的方向動；不能時書名留在自己手上。
  final bool Function(double dx)? canHandOff;

  final Map<int, Offset> _starts = {};
  double _dx = 0;

  /// 這一條手勢被系統取消（不是使用者放開）；放開時不能照速度甩頁。
  bool cancelled = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _starts[event.pointer] = event.position;
    _dx = 0;
    cancelled = false;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    final start = _starts[event.pointer];
    if (start != null && event is PointerMoveEvent) {
      _dx = event.position.dx - start.dx;
    }
    if (event is PointerCancelEvent) cancelled = true;
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _starts.remove(event.pointer);
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    if (!super.hasSufficientGlobalDistanceToAccept(
      pointerDeviceKind,
      deviceTouchSlop,
    )) {
      return false;
    }
    if (!_controller.hasClients) return true;
    final position = _controller.position;
    final atStart = _dx > 0 && position.pixels <= position.minScrollExtent;
    final atEnd = _dx < 0 && position.pixels >= position.maxScrollExtent;
    if ((atStart || atEnd) && (canHandOff?.call(_dx) ?? true)) return false;
    return true;
  }
}

/// [painter]（照 [Text] 的行數上限排好、放不下）最後一行從第幾個字開始：
/// 那一行起的字都排在可拖的那一行。只有一行時是 0。
int dragOverflowCut(TextPainter painter) {
  final lines = painter.computeLineMetrics();
  if (lines.length <= 1) return 0;
  final last = lines.last;
  return painter
      .getLineBoundary(
        painter.getPositionForOffset(
          Offset(0, last.baseline - last.ascent + last.height / 2),
        ),
      )
      .start;
}

/// 可拖的那一行要排的字：換行符號換成空白，整段排在同一行；每一段的字樣
/// 照舊。
InlineSpan dragOverflowTailSpan(InlineSpan span) => switch (span) {
  TextSpan() when span.runtimeType == TextSpan => TextSpan(
    text: span.text?.replaceAll('\n', ' '),
    children: span.children?.map(dragOverflowTailSpan).toList(),
    style: span.style,
    recognizer: span.recognizer,
    mouseCursor: span.mouseCursor,
    onEnter: span.onEnter,
    onExit: span.onExit,
    semanticsLabel: span.semanticsLabel,
    locale: span.locale,
    spellOut: span.spellOut,
  ),
  _ => span,
};

/// 前幾行結尾的換行已經由分行表示，留著會多排一個空行。
String _trimBreak(String head) =>
    head.endsWith('\n') ? head.substring(0, head.length - 1) : head;
