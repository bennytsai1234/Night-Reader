// 以和夜讀相同的 Android 宿主與 Flutter 繪製引擎，量沒有正文時的顯示間隔。
// 模擬器專用的獨立建置入口。每次手指按下都畫一段固定長度的動畫。
import 'package:flutter/widgets.dart';

void main() => runApp(const _Control());

class _Control extends StatefulWidget {
  const _Control();

  @override
  State<_Control> createState() => _ControlState();
}

class _ControlState extends State<_Control>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (_) => _motion.forward(from: 0),
    child: CustomPaint(painter: _Band(_motion), size: Size.infinite),
  );
}

class _Band extends CustomPainter {
  _Band(this.motion) : super(repaint: motion);

  final Animation<double> motion;
  final _paint = Paint()..color = const Color(0xffeeeeee);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawColor(const Color(0xff000000), BlendMode.src);
    const height = 16.0;
    final top = (size.height - height) * (1 - motion.value);
    canvas.drawRect(Rect.fromLTWH(0, top, size.width, height), _paint);
  }

  @override
  bool shouldRepaint(_Band oldDelegate) => oldDelegate.motion != motion;
}
