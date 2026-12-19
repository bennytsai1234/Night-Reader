import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/snapshot_sweep.dart';

class _Context extends PaintingContext {
  _Context(this.canvas) : super(ContainerLayer(), Rect.zero);
  @override
  final Canvas canvas;
  @override
  void paintChild(RenderObject child, Offset offset) {}
}

class _Commands implements Canvas {
  final shapes = <({RRect rect, Color color, Shader? shader})>[];
  final strips = <({ui.Image image, Rect src, Rect dest, double alpha})>[];

  @override
  void drawRRect(RRect rrect, Paint paint) {
    shapes.add((rect: rrect, color: paint.color, shader: paint.shader));
  }

  @override
  void drawImageRect(ui.Image image, Rect src, Rect dst, Paint paint) {
    strips.add((image: image, src: src, dest: dst, alpha: paint.color.a));
  }

  @override
  void save() {}
  @override
  void restore() {}
  @override
  void translate(double dx, double dy) {}
  @override
  void scale(double sx, [double? sy]) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 讀換場實際送出的每段來源、目的範圍與畫筆濃度。
List<int>? sweepColumns(WidgetTester tester) {
  final host = find.byType(SnapshotSweep);
  if (host.evaluate().isEmpty) return null;
  final box = tester.renderObject<RenderBox>(host.first);
  final commands = _Commands();
  box.paint(_Context(commands), Offset.zero);
  if (commands.strips.isEmpty) return null;
  final widget = tester.widget(
    find.byElementPredicate(
      (e) => e is RenderObjectElement && e.renderObject == box,
    ),
  );
  // 由換場元件提供的兩張定格圖辨認來源，不讀圖的內容。
  final dynamic input = widget;
  final ui.Image? before = input.before as ui.Image?;
  final ui.Image? after = input.after as ui.Image?;
  final result = List<int>.filled(box.size.width.round(), -1);
  for (final strip in commands.strips) {
    expect(strip.src, strip.dest);
    expect(strip.dest.top, 0);
    expect(strip.dest.bottom, box.size.height);
    final incoming = identical(strip.image, after);
    if (!incoming) {
      expect(strip.image, same(before));
      expect(strip.alpha, 1);
    }
    for (var x = strip.dest.left.round(); x < strip.dest.right.round(); x++) {
      if (strip.alpha < 1) expect(result[x], 0);
      result[x] = incoming ? (255 * strip.alpha).round() : 0;
    }
  }
  expect(result, isNot(contains(-1)));
  return result;
}

/// 取骨架實際使用的畫筆與呼吸時鐘，保留畫筆殘留透明度的影響。
Color skeletonColor(Offset point) {
  for (final e
      in find
          .byWidgetPredicate((w) => w is SkeletonBox || w is SkeletonShapes)
          .evaluate()) {
    final outer = e.findRenderObject()! as RenderBox;
    final local = outer.globalToLocal(point);
    if (!(Offset.zero & outer.size).contains(local)) continue;
    var box = outer;
    while (box is RenderProxyBox && box.child != null) {
      box = box.child!;
    }
    final commands = _Commands();
    box.paint(_Context(commands), Offset.zero);
    final w = e.widget;
    final phase = Skeleton.phaseOf(e);
    final breath = SkeletonLook.of(e).breath;
    final base = w is SkeletonBox
        ? w.color ?? Skeleton.colorOf(e)
        : Skeleton.colorOf(e);
    final width = MediaQuery.sizeOf(e).width;
    final shapes = w is SkeletonShapes
        ? w.shapes(box.size)
        : [
            SkeletonShape(
              Offset.zero & box.size,
              radius: (w as SkeletonBox).borderRadius,
            ),
          ];
    expect(commands.shapes, hasLength(shapes.length));
    for (var i = shapes.length - 1; i >= 0; i--) {
      final shape = shapes[i];
      if (!shape.radius.toRRect(shape.rect).contains(local)) continue;
      final command = commands.shapes[i];
      if (command.shader == null) return command.color;
      expect(command.shader, same(phase!.gradient(base, breath, width)));
      final u =
          (command.rect.left +
              (local.dx - shape.rect.left) /
                  shape.rect.width *
                  command.rect.width) /
          width;
      return base.withValues(
        alpha: base.a * phase.depthAt(u, breath) * command.color.a,
      );
    }
  }
  throw StateError('找不到 $point 的骨架');
}

int skeletonRed(int x, int y, {Color background = Colors.white}) =>
    (Color.alphaBlend(skeletonColor(Offset(x + 0.5, y + 0.5)), background).r *
            255)
        .round();
