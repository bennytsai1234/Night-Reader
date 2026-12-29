import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// [of]（切換島或分段切換）裡選取膠囊畫在畫面上的哪裡：這個元件最後畫的那塊
/// 圓角矩形。
Rect lensRect(WidgetTester tester, Finder of) {
  final track = find
      .descendant(of: of, matching: find.byType(CustomPaint))
      .evaluate()
      .map((e) => e.renderObject!)
      .whereType<RenderCustomPaint>()
      .firstWhere((r) => r.painter != null);
  final canvas = _RRectCanvas();
  track.painter!.paint(canvas, track.size);
  return canvas.last!.outerRect.shift(track.localToGlobal(Offset.zero));
}

class _RRectCanvas implements Canvas {
  RRect? last;

  @override
  void drawRRect(RRect rrect, Paint paint) => last = rrect;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
