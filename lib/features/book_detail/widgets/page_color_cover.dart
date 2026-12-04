import 'package:flutter/widgets.dart';

/// 一層頁面底色，照 [opacity] 淡入淡出蓋在內容上面：書籍詳情定位目前閱讀
/// 章節時，蓋滿了才跳、跳完再掀開。
///
/// 每一幀只重畫這一層的顏色：不重建、不包內容做透明度、不開離屏圖層，底下
/// 的內容與玻璃都不受影響。[opacity] 為 0 時什麼都不畫；不接點擊，呼叫端
/// 自己決定底下的內容接不接。
class PageColorCover extends StatelessWidget {
  const PageColorCover({super.key, required this.opacity, required this.color});

  /// 0 透明、1 蓋滿。
  final Animation<double> opacity;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _PageColorCoverPainter(opacity, color),
        ),
      ),
    );
  }
}

class _PageColorCoverPainter extends CustomPainter {
  _PageColorCoverPainter(this.opacity, this.color) : super(repaint: opacity);

  final Animation<double> opacity;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final value = opacity.value;
    if (value <= 0) return;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = color.withValues(alpha: color.a * value),
    );
  }

  @override
  bool shouldRepaint(_PageColorCoverPainter old) =>
      old.color != color || old.opacity != opacity;
}
