import 'package:flutter_test/flutter_test.dart';

/// 第 0 幀按下，接著每幀移一步，下一幀放手。連甩時放手算停頓的第一幀。
class FrameDrag {
  FrameDrag(
    this.tester,
    this.at, {
    required this.step,
    required this.steps,
    this.rounds = 1,
    this.pause = 1,
  }) : assert(steps > 0 && rounds > 0 && pause > 0);

  final WidgetTester tester;
  final Offset at;
  final Offset step;
  final int steps;
  final int rounds;
  final int pause;
  TestGesture? _gesture;
  bool done = false;
  int get _period => steps + 1 + pause;

  Future<void> onFrame(int frame) async {
    if (done) return;
    if (frame >= rounds * _period) {
      done = true;
      return;
    }
    final within = frame % _period;
    final timeStamp = Duration(milliseconds: 16 * frame);
    if (within == 0) {
      _gesture = await tester.startGesture(at);
    } else if (within <= steps) {
      await _gesture!.moveBy(step, timeStamp: timeStamp);
    } else if (within == steps + 1) {
      await _gesture!.up(timeStamp: timeStamp);
      if (rounds == 1) done = true;
    }
  }

  double _start = 0;
  final _distances = <double>[];

  /// 在每幀畫完後讀取位置，只量手指實際拖動，不含放手後的慣性。
  void sample(int frame, double pixels) {
    if (done) return;
    final within = frame % _period;
    if (within == 0) _start = pixels;
    if (within == steps) _distances.add(pixels - _start);
  }

  void expectDistances(Matcher distance) {
    expect(_distances, hasLength(rounds));
    expect(_distances, everyElement(distance), reason: '每次拖曳都要實際向前捲動');
  }
}
