import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 每一格開始時，決定手指現在在哪裡：取開始畫之前 12 毫秒的位置。
///
/// 鬆緊由使用者依手感選定。只在收到的座標之間取，不往前猜，文字只走手指
/// 真的到過的地方。每次參考最近三筆觸控，手指的微抖與觸控時間的誤差不會
/// 直接變成文字的抖動。Flutter 內建的重採樣固定往回取 38 毫秒，起步、反向與停下
/// 都晚一大段。這裡收到的是系統一有就送來的觸控，在畫這一格之前才取。
///
/// 按下照送達的時間立刻處理。放開時手指走過的路還沒畫完，就接著一格一格
/// 走完再放開，不一次補上。還不算拖動的輕點與長按沒有路要走，放開不等。
/// Android 與 iOS 共用。
mixin NativeTouchBinding on GestureBinding, SchedulerBinding {
  final Map<int, TouchTrack> _tracks = <int, TouchTrack>{};

  /// 上一格的時刻。剛開始畫、或從背景回來的第一格沒有。
  Duration? _lastFrame;

  TouchRelease? _release;

  /// 把一格開始畫的時刻換成觸控用的時鐘，單位是微秒。
  @protected
  int touchTime(int start) => start;

  @override
  void handlePointerEvent(PointerEvent event) {
    if (event.kind != PointerDeviceKind.touch) {
      super.handlePointerEvent(event);
      return;
    }
    final track = _tracks[event.pointer];
    switch (event) {
      case PointerDownEvent():
        // 上一次放開還沒走完就又按下，先收完，順序才對。
        for (final track in _tracks.values.toList(growable: false)) {
          if (track.ended) _end(track);
        }
        _tracks[event.pointer] = TouchTrack(event);
      case PointerMoveEvent() when track != null:
        track.add(event);
        if (framesEnabled && track.hasLater) {
          scheduleFrame();
        } else if (track.finish() case final move?) {
          // 手指停著，或畫面沒在更新（例如 App 在背景），不必等下一格。
          super.handlePointerEvent(move);
        }
        return;
      case PointerUpEvent() || PointerCancelEvent() when track != null:
        track.rest.add(event);
        if (framesEnabled && track.hasLater && track.reach > _slop) {
          scheduleFrame();
        } else {
          _end(track);
        }
        return;
      default:
        if (track != null && track.ended) {
          track.rest.add(event);
          return;
        }
    }
    super.handlePointerEvent(event);
  }

  /// 手指離開按下的地方多遠才算拖動。
  double get _slop {
    final view = platformDispatcher.implicitView;
    if (view == null) return kTouchSlop;
    return DeviceGestureSettings.fromView(view).touchSlop ?? kTouchSlop;
  }

  /// 走到最後的位置，送出放開與之後的事件。[lead] 見 [TouchRelease.takeLead]。
  void _end(TouchTrack track, {Duration lead = Duration.zero}) {
    _tracks.remove(track.pointer);
    if (track.finish() case final move?) super.handlePointerEvent(move);
    for (final event in track.rest) {
      if (event is! PointerUpEvent && event is! PointerCancelEvent) {
        super.handlePointerEvent(event);
        continue;
      }
      // 處理的途中可能又送出別根手指的放開，做完還原成外面那一次。
      final outer = _release;
      _release = event is PointerCancelEvent
          ? TouchRelease._(event.pointer, Duration.zero, canceled: true)
          : TouchRelease._(event.pointer, lead);
      try {
        super.handlePointerEvent(event);
      } finally {
        _release = outer;
      }
    }
  }

  @override
  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _lastFrame = null;
    super.handleAppLifecycleStateChanged(state);
  }

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    if (rawTimeStamp != null && _tracks.isNotEmpty) {
      // 引擎給的是這一格預計顯示的時刻，比開始畫的時刻晚一個週期。
      final rate = platformDispatcher.implicitView?.display.refreshRate ?? 0;
      final start = touchTime(
        rawTimeStamp.inMicroseconds - 1000000 ~/ (rate > 0 ? rate : 60),
      );
      var waiting = false;
      for (final track in _tracks.values.toList(growable: false)) {
        final event = track.sample(start);
        if (event != null) super.handlePointerEvent(event);
        if (track.hasLater) {
          waiting = true;
        } else if (track.ended) {
          _end(track, lead: _leadOf(track, start, rawTimeStamp));
        }
      }
      if (waiting) {
        addPostFrameCallback((_) => scheduleFrame());
      }
    }
    if (rawTimeStamp != null) _lastFrame = rawTimeStamp;
    super.handleBeginFrame(rawTimeStamp);
  }

  /// 不超過這一格與上一格的間隔，時鐘對不起來時也不會跳一大步。
  Duration _leadOf(TouchTrack track, int start, Duration frame) {
    final last = _lastFrame;
    if (last == null || frame <= last) return Duration.zero;
    final lead = Duration(microseconds: track.sinceMove(start));
    return lead < frame - last ? lead : frame - last;
  }
}

/// 正在處理的一次放開或取消。只在交給 App 的那段期間有，處理完就沒有了。
final class TouchRelease {
  TouchRelease._(this.pointer, this._lead, {this.canceled = false});

  static TouchRelease? get current {
    final binding = GestureBinding.instance;
    return binding is NativeTouchBinding ? binding._release : null;
  }

  final int pointer;

  /// 系統收走了這次觸控，例如拉下通知列、返回手勢接手。不是讀者甩出去的。
  final bool canceled;
  Duration _lead;

  /// 接手這根手指的清單。同一次放開可能讓別的清單也動起來，只補這一個。
  BuildContext? scrollable;

  /// 手指最後一次移動到這一格過了多久。只給 [scrollable]，而且只給一次。
  Duration takeLead(BuildContext context) {
    if (context != scrollable) return Duration.zero;
    final lead = _lead;
    _lead = Duration.zero;
    return lead;
  }
}

/// 一根手指。時間單位是微秒。
final class TouchTrack {
  TouchTrack(PointerDownEvent down)
    : pointer = down.pointer,
      _start = down.position,
      _path = [(_time(down), down.position)],
      _recent = [(_time(down), down.position)],
      _movedAt = _time(down),
      _sentAt = _time(down),
      _sent = down.position;

  /// 畫面落後手指多久。
  static const int _latency = 12000;

  /// 觸控比畫面新這麼多，就是兩邊的時鐘對不起來，直接用最新的位置。
  static const int _clockLimit = 100000;

  /// 手指停著這麼久才放開，就是先停下來了。
  static const int _stillLimit = 20000;

  /// 三筆算出的位置和前後兩筆之間差這麼多（邏輯像素），是手指在變速或轉向，
  /// 不是抖動。
  static const double _shakeLimit = .5;

  final int pointer;
  final Offset _start;

  /// 手指離開按下的地方最遠多少。
  double reach = 0;

  /// 放開與之後的事件，走完才送。
  final List<PointerEvent> rest = [];

  final List<(int, Offset)> _path;

  /// 最近五筆觸控，已經走過的也留著。
  final List<(int, Offset)> _recent;
  PointerMoveEvent? _latest;

  /// 最後一次真的換位置的時刻。停著時系統仍可能重複送同一個位置。
  int _movedAt;
  int _sentAt;
  Offset _sent;

  static int _time(PointerEvent event) => event.timeStamp.inMicroseconds;

  bool get ended => rest.isNotEmpty;

  /// 還沒走到最新的位置，下一格要接著走。
  bool get hasLater => _path.last.$2 != _sent;

  void add(PointerMoveEvent event) {
    final time = _time(event);
    if (event.position != _path.last.$2) _movedAt = time;
    if (time <= _path.last.$1) {
      // 系統只給整毫秒，同一毫秒的兩筆留後面那筆。
      _path.last = (_path.last.$1, event.position);
    } else {
      _path.add((time, event.position));
    }
    if (time <= _recent.last.$1) {
      _recent.last = _path.last;
    } else {
      _recent.add(_path.last);
      if (_recent.length > 5) _recent.removeAt(0);
    }
    _latest = event;
    reach = math.max(reach, (event.position - _start).distance);
  }

  /// 在 [frame] 開始畫的這一格該送出的移動。沒有新的觸控時不送。
  PointerMoveEvent? sample(int frame) {
    final want = frame - _latency;
    final newest = _path.last.$1;
    if (want >= newest || newest - frame > _clockLimit) return finish();
    final next = _path.indexWhere((p) => p.$1 > want);
    if (next == 0) return null;
    _path.removeRange(0, next - 1);
    final (from, a) = _path[0];
    final (to, b) = _path[1];
    final between = Offset.lerp(a, b, (want - from) / (to - from))!;
    return _move(want, _steady(want, between, a, b));
  }

  /// 最近三筆連成的直線在 [want] 的位置，留在前後兩筆 [a]、[b] 之間。
  /// 三筆不夠用時照兩筆之間的 [between]。
  Offset _steady(int want, Offset between, Offset a, Offset b) {
    final last = _recent.length - 1;
    // 觸控每秒 240 次時隔一筆取，三筆涵蓋的時間才夠長。
    final step = last >= 4 && _recent[last].$1 - _recent[last - 2].$1 < 12000
        ? 2
        : 1;
    if (last < 2 * step) return between;
    final (t0, p0) = _recent[last - 2 * step];
    final (t1, p1) = _recent[last - step];
    final (t2, p2) = _recent[last];
    if (t0 >= want || t2 - t0 > 23000 || t1 - t0 < 2000 || t2 - t1 < 2000) {
      return between;
    }
    final middle = (t0 + t1 + t2) / 3;
    final (d0, d1, d2) = (t0 - middle, t1 - middle, t2 - middle);
    final fit =
        (p0 + p1 + p2) / 3 +
        (p0 * d0 + p1 * d1 + p2 * d2) *
            ((want - middle) / (d0 * d0 + d1 * d1 + d2 * d2));
    double axis(double fit, double between, double a, double b) =>
        (fit - between).abs() > _shakeLimit
        ? between
        : fit.clamp(math.min(a, b), math.max(a, b));
    return Offset(
      axis(fit.dx, between.dx, a.dx, b.dx),
      axis(fit.dy, between.dy, a.dy, b.dy),
    );
  }

  /// 手指最後一次移動，到在 [frame] 開始畫的這一格該畫的時刻，過了多久。
  /// 停住才放開的不算。
  int sinceMove(int frame) {
    if (_time(rest.first) - _movedAt >= _stillLimit) return 0;
    return math.max(0, frame - _latency - _movedAt);
  }

  /// 直接走到最後的位置。
  PointerMoveEvent? finish() {
    _path.removeRange(0, _path.length - 1);
    final (time, position) = _path.last;
    return _move(time, position);
  }

  PointerMoveEvent? _move(int time, Offset position) {
    final latest = _latest;
    if (latest == null || time < _sentAt) return null;
    if (time == _sentAt && position == _sent) return null;
    final event = latest.copyWith(
      timeStamp: Duration(microseconds: time),
      position: position,
      delta: position - _sent,
    );
    _sentAt = time;
    _sent = position;
    return event;
  }
}

/// App 的 binding：Flutter 預設的那一份加上 [NativeTouchBinding]。
final class NightReaderBinding extends WidgetsFlutterBinding
    with NativeTouchBinding {
  static NightReaderBinding? _instance;

  /// 啟動失敗後重試會再呼叫，只建立一次。
  static void ensureInitialized() => _instance ??= NightReaderBinding();

  @override
  int touchTime(int start) {
    if (!Platform.isIOS) return start;
    // <time.h> 的 CLOCK_UPTIME_RAW 與 CLOCK_MONOTONIC_RAW，只差在算不算睡眠。
    final awake = _appleClock(8);
    return appleTouchTime(
      start,
      awake: awake ~/ 1000,
      sinceBoot: _appleClock(4) ~/ 1000,
    );
  }
}

/// iOS 引擎的畫面時間算進手機睡眠（`mach_continuous_time`），`UITouch.timestamp`
/// 不算；不扣掉的話，手機睡過之後每一筆觸控看起來都晚到很久。
///
/// 螢幕回報的是最高更新率，實際降到 60 Hz 時 [start] 會算得太晚；開始畫的
/// 時刻不會比現在晚，以現在為上限。
@visibleForTesting
int appleTouchTime(int start, {required int awake, required int sinceBoot}) =>
    math.min(start - math.max(0, sinceBoot - awake), awake);

final int Function(int) _appleClock = DynamicLibrary.process()
    .lookupFunction<Uint64 Function(Uint32), int Function(int)>(
      'clock_gettime_nsec_np',
      isLeaf: true,
    );
