// 骨架和換上的內容對不對得上（ADR 0029）：骨架畫的每一塊（字條、圖示、
// 色塊、卡片）在內容裡都有同一個位置、同樣大小的一塊，反過來也一樣。
//
// 骨架從畫面上的 [SkeletonShapes] 讀出它畫的形狀；內容從排好的畫面量：每一
// 行字一條（和字一樣寬、字號一樣高，對著那一行的中線），圖片、自己畫的
// 小圖與小塊的色塊（圖示方塊、開關、數值膠囊、步進鈕）整塊，分組卡片照
// 卡片的範圍。
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'layout_position.dart';

import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

/// 一個畫面上的形狀，全域座標。
class SkeletonLayout {
  const SkeletonLayout({required this.marks, required this.cards});

  final List<Rect> marks;
  final List<Rect> cards;
}

/// [skeleton] 這個 [SkeletonShapes] 畫的形狀。
SkeletonLayout skeletonLayoutOf(WidgetTester tester, Finder skeleton) {
  final element = tester.element(skeleton);
  final box = element.renderObject! as RenderBox;
  final origin = box.localToGlobal(Offset.zero);
  final shapes = (element.widget as SkeletonShapes).shapes(box.size);
  return SkeletonLayout(
    marks: [
      for (final shape in shapes)
        if (shape.fill == null)
          (shape.clip?.intersect(shape.rect) ?? shape.rect).shift(origin),
    ],
    cards: [
      for (final shape in shapes)
        if (shape.fill != null) shape.rect.shift(origin),
    ],
  );
}

/// 高度在這以內的色塊是一條線（例如書卡 2 高的進度線）。
const double _thinLine = 4;

/// [content] 底下排好的畫面量出來的形狀。骨架畫成一塊底、裡面另畫圖示與字的
/// 按鈕（動作鈕、目錄的圓鈕）在 [cards] 給它的範圍，這裡也往裡面量，不當成
/// 一整塊。
SkeletonLayout contentLayoutOf(
  WidgetTester tester,
  Finder content, {
  List<Rect> cards = const [],
}) {
  final root = tester.renderObject(content);
  final width = root is RenderBox
      ? root.size.width
      : (root as RenderSliver).constraints.crossAxisExtent;
  final marks = <Rect>[];
  // 分段控制整條軌道是一塊（和閱讀器面板的骨架一樣）。
  final segmented = [
    for (final element
        in find
            .descendant(
              of: content,
              matching: find.byWidgetPredicate(
                (widget) => widget is GlassSegmented,
              ),
            )
            .evaluate())
      tester.getRect(find.byWidget(element.widget)),
  ];
  final buttons = [
    for (final element
        in find
            .descendant(
              of: content,
              matching: find.byWidgetPredicate(
                (widget) => widget is ButtonStyleButton,
              ),
            )
            .evaluate())
      tester.getRect(find.byWidget(element.widget)),
  ];
  void collect(RenderObject object) {
    // 透明度是 0 的一層畫面上看不到（例如勾選圈還沒淡入的填色），裡面的
    // 色塊與字都不算。
    switch (object) {
      case RenderOpacity(:final opacity) when opacity == 0:
        return;
      case RenderAnimatedOpacity(:final opacity) when opacity.value == 0:
        return;
    }
    if (object is RenderBox && object.hasSize && !object.size.isEmpty) {
      final rect = MatrixUtils.transformRect(
        layoutTransformTo(object),
        Offset.zero & object.size,
      );
      if (segmented.any((track) => _near(track, rect))) {
        marks.add(rect);
        return;
      }
      if (cards.any((card) => _near(card, rect))) {
        object.visitChildren(collect);
        return;
      }
      switch (object) {
        case RenderParagraph():
          for (final line in _lines(object)) {
            final clipped = horizontallyClippedPaintRect(object, line);
            if (!clipped.isEmpty) marks.add(clipped);
          }
          return;
        case RenderImage():
          marks.add(rect);
          return;
        // 小塊的色塊整塊畫；大塊的（卡片、分段控制的軌道）往裡面找。細線
        // （書卡的進度線）再寬都是一塊：骨架照整條底線畫，不照已讀的那段。
        case RenderDecoratedBox(:final Decoration decoration)
            when decoration is BoxDecoration &&
                (rect.width < width * 0.5 || rect.height <= _thinLine) &&
                (decoration.color?.a ?? 0) > 0:
          // 左右捲動的一排切在邊上的那一格，只算看得到的部分。
          final clipped = horizontallyClippedPaintRect(object, rect);
          if (!clipped.isEmpty) marks.add(clipped);
          return;
        // 按鈕按下時的水波紋那一層看不到，不算。圖示按鈕的水波紋比按鈕的
        // 點擊範圍小一圈，所以看落不落在按鈕裡。
        case RenderCustomPaint(painter: CustomPainter())
            when rect.width < width * 0.5 &&
                !buttons.any(
                  (button) =>
                      button.inflate(0.5).contains(rect.topLeft) &&
                      button.inflate(0.5).contains(rect.bottomRight),
                ):
          marks.add(rect);
          return;
        case RenderPhysicalShape(:final color)
            when rect.width < width * 0.5 && color.a > 0:
          marks.add(rect);
          return;
        case RenderPhysicalModel(:final color)
            when rect.width < width * 0.5 && color.a > 0:
          marks.add(rect);
          return;
      }
    }
    object.visitChildren(collect);
  }

  root.visitChildren(collect);
  final contentCards = [
    for (final element
        in find
            .descendant(of: content, matching: find.byType(GroupedSection))
            .evaluate())
      for (final clip
          in find
              .descendant(
                of: find.byWidget(element.widget),
                matching: find.byType(ClipRRect),
              )
              .evaluate()
              .take(1))
        tester.getRect(find.byWidget(clip.widget)),
    ..._slicedCards(tester, content),
  ];
  return SkeletonLayout(marks: marks, cards: contentCards);
}

/// 一列一項的組（[GroupedSection.sliced]）沒有整張卡片的元件：從第一段到
/// 最後一段接成一張，中間要一段接一段、一樣寬，斷開或錯開就是兩張。捲在畫面
/// 外沒建的段不算，那張卡片只到建出來的最後一段。
List<Rect> _slicedCards(WidgetTester tester, Finder content) {
  final cards = <Rect>[];
  var open = false;
  for (final element
      in find
          .descendant(of: content, matching: find.byType(GroupedSliceItem))
          .evaluate()) {
    final slice = element.widget as GroupedSliceItem;
    final clip = find
        .descendant(
          of: find.byElementPredicate((e) => identical(e, element)),
          matching: find.byType(ClipRRect),
        )
        .first;
    final rect = tester.getRect(clip);
    if (open &&
        slice.index > 0 &&
        (rect.top - cards.last.bottom).abs() < 0.01 &&
        rect.left == cards.last.left &&
        rect.right == cards.last.right) {
      cards.add(cards.removeLast().expandToInclude(rect));
    } else {
      cards.add(rect);
    }
    open = slice.index < slice.count - 1;
  }
  return cards;
}

/// 拖動文字的段落以完整寬度排版，但螢幕只能看到視窗裡的一部分。
/// 骨架量測要照實際畫出的左右範圍；上下仍交給頁面可見區判斷。
Rect horizontallyClippedPaintRect(RenderObject object, Rect line) {
  Rect? horizontalClip;
  RenderObject current = object;
  while (true) {
    final parent = current.parent;
    if (parent is! RenderObject) break;
    final localClip = parent.describeApproximatePaintClip(current);
    if (localClip != null) {
      final globalClip = MatrixUtils.transformRect(
        layoutTransformTo(parent),
        localClip,
      );
      horizontalClip = horizontalClip == null
          ? globalClip
          : horizontalClip.intersect(globalClip);
    }
    current = parent;
  }
  final clip = horizontalClip;
  if (clip == null) return line;
  final left = math.max(line.left, clip.left);
  final right = math.min(line.right, clip.right);
  return Rect.fromLTRB(left, line.top, math.max(left, right), line.bottom);
}

bool _near(Rect a, Rect b, [double tolerance = 0.5]) =>
    (a.left - b.left).abs() <= tolerance &&
    (a.top - b.top).abs() <= tolerance &&
    (a.right - b.right).abs() <= tolerance &&
    (a.bottom - b.bottom).abs() <= tolerance;

List<Rect> _lines(RenderParagraph paragraph) {
  final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
  if (text.trim().isEmpty) return const [];
  final fontSize = paragraph.textScaler.scale(
    paragraph.text.style?.fontSize ?? 14,
  );
  // 每一行：左右取所有字的範圍，上下取最寬的那一段字。一行裡換了字型的
  // 那一小段（例如刪節號「…」來自另一個字型）字框比較高，併進去會把整行
  // 的中線拉偏，但畫面上的字並沒有跟著動。
  final lines = <({Rect all, Rect widest})>[];
  for (final box in paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: text.length),
  )) {
    final rect = box.toRect();
    if (rect.top >= paragraph.size.height || rect.width <= 0) continue;
    final index = lines.indexWhere(
      (line) => (line.all.center.dy - rect.center.dy).abs() < rect.height / 2,
    );
    if (index < 0) {
      lines.add((all: rect, widest: rect));
    } else {
      final line = lines[index];
      lines[index] = (
        all: line.all.expandToInclude(rect),
        widest: rect.width > line.widest.width ? rect : line.widest,
      );
    }
  }
  final transform = layoutTransformTo(paragraph);
  return [
    for (final (:all, :widest) in lines)
      MatrixUtils.transformRect(transform, () {
        final height = math.min(fontSize, widest.height);
        final width = math.min(
          math.max(all.width, height),
          paragraph.size.width,
        );
        return Rect.fromLTWH(
          all.left,
          widest.center.dy - height / 2,
          width,
          height,
        );
      }()),
  ];
}

/// 兩邊在 [visible] 裡的形狀逐一配對，傳回對不上的（空的就是一樣）。
List<String> skeletonMismatches(
  SkeletonLayout skeleton,
  SkeletonLayout content, {
  required Rect visible,
  double tolerance = 0.5,
}) {
  bool same(Rect a, Rect b) => _near(a, b, tolerance);
  List<Rect> inView(List<Rect> rects) => [
    for (final rect in rects)
      if (visible.contains(rect.topLeft) && visible.contains(rect.bottomRight))
        rect,
  ];
  String show(Rect r) =>
      '(${r.left.toStringAsFixed(1)}, ${r.top.toStringAsFixed(1)}) '
      '${r.width.toStringAsFixed(1)}×${r.height.toStringAsFixed(1)}';
  final out = <String>[];
  void pair(String kind, List<Rect> drawn, List<Rect> real) {
    final left = inView(real);
    for (final rect in inView(drawn)) {
      final index = left.indexWhere((other) => same(rect, other));
      if (index < 0) {
        out.add('骨架多出$kind ${show(rect)}');
      } else {
        left.removeAt(index);
      }
    }
    for (final rect in left) {
      out.add('內容有、骨架沒有的$kind ${show(rect)}');
    }
  }

  pair('形狀', skeleton.marks, content.marks);
  pair('卡片', skeleton.cards, content.cards);
  return out;
}
