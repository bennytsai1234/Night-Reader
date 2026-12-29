import 'dart:math' as math;

import 'package:flutter/gestures.dart';

/// 正文上的雙指捏合。只有兩指真的在靠近時才接手，其他手勢照舊：
///
/// - 只有一根手指時不搶。移動超過觸控門檻就退出，不會比長按選字還晚退，
///   捲動起步的時機和沒有它時一樣。
/// - 兩指都還沒被別的手勢拿走時，靠近一點點就接手；翻頁、長按選字與左緣
///   目錄都收到取消。
/// - 第一指已經在捲動時，要靠近得更明顯才接手，捲動由 [onStart] 停住。
/// - 第一指已經長按選字時不接手。
class BookMapPinchRecognizer extends OneSequenceGestureRecognizer {
  BookMapPinchRecognizer({super.debugOwner});

  /// 這時能不能打開地圖；按下與接手前各問一次。
  bool Function()? canStart;

  /// 接手了；兩指中間的位置。
  void Function(Offset focal)? onStart;

  /// 兩指距離是接手時的幾倍。
  void Function(double scale)? onUpdate;

  /// 任一指離開；放手前兩指的距離每秒變幾倍（取自然對數）。
  void Function(double rate)? onEnd;

  /// 接手之後觸控被系統收走，不是放手。
  void Function()? onCancel;

  /// 放手前這麼久之內的移動才算數，停住再放手就是 0。
  static const Duration _memory = Duration(milliseconds: 50);

  /// 這段時間裡兩指的距離，由舊到新。
  final List<({Duration at, double span})> _recent = [];

  final Map<int, _Finger> _fingers = {};
  double _downSpan = 0;
  double? _startSpan;

  /// 這一輪已經捏完或不該捏，等手指全部離開。
  bool _finished = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      super.isPointerAllowed(event) &&
      (_fingers.isNotEmpty || (canStart?.call() ?? false));

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _fingers[event.pointer] = _Finger(event.position);
    if (_fingers.length == 2) {
      _downSpan = _span;
    } else if (_fingers.length > 2) {
      resolvePointer(event.pointer, GestureDisposition.rejected);
    }
  }

  double get _span {
    final [a, b, ...] = _fingers.values.toList();
    return (a.position - b.position).distance;
  }

  @override
  void handleEvent(PointerEvent event) {
    final finger = _fingers[event.pointer];
    if (finger == null) return;
    if (event is PointerMoveEvent) {
      finger.position = event.position;
      final slop = computeHitSlop(event.kind, gestureSettings);
      // 長按住不動的那一指自己不會再有事件，另一指移動時一起看。
      for (final each in _fingers.values) {
        each.settleFate(slop);
      }
      if (_fingers.length == 2) {
        _recent.add((at: event.timeStamp, span: _span));
        while (_recent.length > 2 &&
            event.timeStamp - _recent.first.at > _memory) {
          _recent.removeAt(0);
        }
      }
      _track(slop);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (_startSpan != null) {
        _startSpan = null;
        final rate = _rateAt(event.timeStamp);
        _recent.clear();
        event is PointerUpEvent ? onEnd?.call(rate) : onCancel?.call();
      }
      _finished = true;
      resolvePointer(event.pointer, GestureDisposition.rejected);
      _fingers.remove(event.pointer);
      stopTrackingPointer(event.pointer);
    }
  }

  /// [now] 放手時，兩指距離每秒變幾倍（取自然對數）。
  double _rateAt(Duration now) {
    if (_recent.length < 2) return 0;
    final first = _recent.first;
    final last = _recent.last;
    final passed = last.at - first.at;
    if (now - last.at > _memory || passed <= Duration.zero) return 0;
    if (first.span <= 0 || last.span <= 0) return 0;
    return math.log(last.span / first.span) *
        Duration.microsecondsPerSecond /
        passed.inMicroseconds;
  }

  void _track(double slop) {
    if (_startSpan case final start?) {
      if (_fingers.length >= 2) onUpdate?.call(_span / start);
      return;
    }
    if (_finished || _fingers.length != 2) {
      for (final entry in _fingers.entries) {
        if (entry.value.moved) {
          resolvePointer(entry.key, GestureDisposition.rejected);
        }
      }
      return;
    }
    final closer = _downSpan - _span;
    final taken = _fingers.values.any((finger) => finger.lost);
    if (closer < (taken ? kTouchSlop * 1.5 : slop / 2)) {
      if (_fingers.values.any((finger) => finger.moved)) {
        // 往外張開或兩指同方向滑：讓給原本的手勢。
        if (!taken) resolve(GestureDisposition.rejected);
      }
      return;
    }
    // 第二指按下時，正在捲動的手勢會馬上把它收走，所以只看第一指。
    if (_fingers.values.first.held || !(canStart?.call() ?? false)) {
      _finished = true;
      resolve(GestureDisposition.rejected);
      return;
    }
    _startSpan = _span;
    resolve(GestureDisposition.accepted);
    final [a, b, ...] = _fingers.values.toList();
    onStart?.call((a.position + b.position) / 2);
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) => _fingers[pointer]?.lost = true;

  @override
  void didStopTrackingLastPointer(int pointer) {
    _fingers.clear();
    _recent.clear();
    _startSpan = null;
    _finished = false;
  }

  @override
  String get debugDescription => 'book map pinch';
}

class _Finger {
  _Finger(this.down) : position = down;

  final Offset down;
  Offset position;

  /// 這根手指已經歸別的手勢，或自己退出了。
  bool lost = false;

  /// 離開按下的地方超過觸控門檻了。
  bool moved = false;

  /// 沒有移動就歸了別的手勢：長按選字。
  bool held = false;

  /// 先移動還是先長按，定了就不改：長按選字後拖著走不會變成捲動。捲動也在
  /// 超過門檻的這一筆事件拿走手指，而且比這裡早收到，所以先看距離。
  void settleFate(double slop) {
    if (moved || held) return;
    if ((position - down).distance > slop) {
      moved = true;
    } else if (lost) {
      held = true;
    }
  }
}
