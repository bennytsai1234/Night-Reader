import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/core/input/touch_glide.dart';

/// 每一格開始時，決定手指現在在哪裡：取開始畫之前 11 毫秒的位置。這是每一格
/// 前後兩筆觸控幾乎都到齊的最短時間，再短就常停在最新一筆、下一格再補上。只走收到
/// 的座標，不往前猜。Flutter 內建的重採樣固定往回取 38 毫秒，起步、反向與停下都晚
/// 一大段。
///
/// 每次參考最近三筆觸控，手指的微抖與時間的零頭不會直接變成文字的抖動。
///
/// 手指慢慢收尾後，手機常晚一兩格才說手指離開，這段由正在捲動的清單先接著滑
/// （[TouchGlide]）。
///
/// 按下照送達的時間立刻處理。放開時手指走過的路還沒畫完，就接著一格一格
/// 走完再放開，不一次補上。還不算拖動的輕點與長按沒有路要走，放開不等。
mixin NativeTouchBinding on GestureBinding, SchedulerBinding {
  final Map<int, TouchTrack> _tracks = <int, TouchTrack>{};

  /// 上一格的時刻。剛開始畫、或從背景回來的第一格沒有。
  Duration? _lastFrame;

  TouchRelease? _release;
  TouchGlide? _dragging;

  // 只把實際收到移動的清單和這根手指配對。
  void _sendMove(TouchTrack track, PointerMoveEvent event) {
    final outer = _dragging;
    _dragging = track.glide;
    try {
      super.handlePointerEvent(event);
    } finally {
      _dragging = outer;
    }
  }

  /// 見 [TouchGlide.handOver]。
  void _handOver(ScrollPosition from, ScrollPositionWithSingleContext to) {
    for (final track in _tracks.values) {
      track.glide.handOver(from, to);
    }
  }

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
          _sendMove(track, move);
        }
        return;
      case PointerUpEvent() || PointerCancelEvent() when track != null:
        track.rest.add(event);
        if (framesEnabled &&
            track.reach > _slop &&
            (track.hasLater || track.canFling)) {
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

  /// 走到最後的位置，送出放開與之後的事件。[lead] 和 [steps] 見
  /// [TouchRelease.takeFling]。
  void _end(
    TouchTrack track, {
    Duration lead = Duration.zero,
    ReleaseSteps? steps,
  }) {
    _tracks.remove(track.pointer);
    if (track.finish() case final move?) _sendMove(track, move);
    for (final event in track.rest) {
      if (event is! PointerUpEvent && event is! PointerCancelEvent) {
        super.handlePointerEvent(event);
        continue;
      }
      // 處理的途中可能又送出別根手指的放開，做完還原成外面那一次。
      final outer = _release;
      _release = event is PointerCancelEvent
          ? TouchRelease._(event.pointer, Duration.zero, const [])
          : track.release(lead, steps);
      // 移動的時刻推算到毫秒以下，放開只有整毫秒，不能比最後的移動還早。
      final sent = Duration(microseconds: track._sentAt);
      try {
        super.handlePointerEvent(
          event.timeStamp < sent ? event.copyWith(timeStamp: sent) : event,
        );
      } finally {
        _release = outer;
      }
    }
  }

  @override
  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _lastFrame = null;
      for (final track in _tracks.values) {
        track.glide.stop();
      }
    }
    super.handleAppLifecycleStateChanged(state);
  }

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    if (rawTimeStamp != null && _tracks.isNotEmpty) {
      // 引擎給的是這一格預計顯示的時刻，比開始畫的時刻晚一個週期。
      final rate = platformDispatcher.implicitView?.display.refreshRate ?? 0;
      final period = 1000000 ~/ (rate > 0 ? rate : 60);
      final start = rawTimeStamp.inMicroseconds - period;
      final last = _lastFrame;
      var waiting = false;
      for (final track in _tracks.values.toList(growable: false)) {
        final shown = track._sentAt;
        final from = track._sent;
        final event = track.sample(start);
        if (event != null) _sendMove(track, event);
        final before = track._step;
        track._step = track._sent - from;
        if (track.hasLater && !track.slowsToEnd(start + period, from, before)) {
          waiting = true;
        } else if (track.ended) {
          _end(
            track,
            steps: last == null || rawTimeStamp <= last
                ? null
                : (
                    before: before,
                    now: track._path.last.$2 - from,
                    period: Duration(microseconds: period),
                  ),
            // 放手那一格沿手指的路接著走，剛好一格。中間沒畫的不補：文字已經
            // 停住幾格，再一次補走就是跳一大步。
            lead: last == null || rawTimeStamp <= last
                ? Duration.zero
                : Duration(
                    microseconds: (shown + period - track._movedAt).clamp(
                      0,
                      period,
                    ),
                  ),
          );
        } else if (track.glide.active) {
          // 已收到的觸控先走完。剛回前景、事件被鎖住、漏畫一格時不往前猜。
          if (locked ||
              _tracks.length != 1 ||
              last == null ||
              (rawTimeStamp - last).inMicroseconds > period * 1.5) {
            track.glide.stop();
          } else if (track.advance(start)) {
            waiting = true;
          }
        }
      }
      if (waiting) {
        addPostFrameCallback((_) => scheduleFrame());
      }
    }
    if (rawTimeStamp != null) _lastFrame = rawTimeStamp;
    super.handleBeginFrame(rawTimeStamp);
  }
}

/// 放手的前一格 [before] 與放手那一格 [now]，手指讓畫面走了多少（整個畫面的
/// 座標），一格多久。
typedef ReleaseSteps = ({Offset before, Offset now, Duration period});

/// 正在處理的一次放開或取消。只在交給 App 的那段期間有，處理完就沒有了。
final class TouchRelease {
  TouchRelease._(
    this.pointer,
    this._lead,
    this._touches, [
    this._glide,
    this._stop = false,
    this._steps,
  ]);

  static TouchRelease? get current {
    final binding = GestureBinding.instance;
    return binding is NativeTouchBinding ? binding._release : null;
  }

  final int pointer;

  /// 系統送來的最後幾筆觸控。停住才放開，或系統收走了這次觸控
  /// （拉下通知列、返回手勢接手）時是空的：不是讀者甩出去的。
  final List<(int, Offset)> _touches;
  final TouchGlide? _glide;
  final bool _stop;
  final ReleaseSteps? _steps;
  final Duration _lead;

  /// 接手這根手指的清單。同一次放開可能讓別的清單也動起來，只補這一個。
  BuildContext? scrollable;

  /// 放手的速度看最後這一小段，單位是微秒。再長會把減速前的速度算進來，再短
  /// 只剩兩三筆，手指的微抖會變成速度。
  static const int _recentSpan = 24000;

  /// 手指還在加速時，平台估的速度最多取到最後這一小段的幾倍。
  static const double _pushLimit = 1.5;

  /// 手指離開時的速度，照系統送來的觸控算，不照畫面走到的位置：畫面晚幾毫秒，
  /// 會把還在移動的手指看成停了，或往回走。
  ///
  /// 以最後 24 毫秒的走向為準。甩得快的人放手前還在加速，[platform]（還沒有
  /// 資料的平台估速）看得出來，所以同方向、比較快時採用它。平台的估法是拿
  /// 整段 0.1 秒的曲線往後推，減速時會推成停住或反向，這時不採用。
  VelocityEstimate estimate(VelocityTracker platform) {
    const still = VelocityEstimate(
      pixelsPerSecond: Offset.zero,
      confidence: 1,
      duration: Duration.zero,
      offset: Offset.zero,
    );
    if (_touches.length < 2) return still;
    for (final (time, position) in _touches) {
      platform.addPosition(Duration(microseconds: time), position);
    }
    final whole = platform.getVelocityEstimate();
    if (whole == null) return still;
    final recent = _recentSpeed();
    double axis(double recent, double platform) {
      final most = recent * _pushLimit;
      return platform.clamp(math.min(recent, most), math.max(recent, most));
    }

    return VelocityEstimate(
      pixelsPerSecond: Offset(
        axis(recent.dx, whole.pixelsPerSecond.dx),
        axis(recent.dy, whole.pixelsPerSecond.dy),
      ),
      confidence: whole.confidence,
      duration: whole.duration,
      offset: whole.offset,
    );
  }

  /// 最後這一小段連成的直線，每秒走多少。觸控送得慢時至少看兩筆。
  Offset _recentSpeed() {
    final end = _touches.last.$1;
    var first = _touches.length - 2;
    if (end - _touches[first].$1 > TouchTrack._sampleBreak) return Offset.zero;
    while (first > 0 && end - _touches[first - 1].$1 <= _recentSpan) {
      first--;
    }
    final points = _touches.sublist(first);
    var middle = 0.0;
    for (final (time, _) in points) {
      middle += (time - end) / points.length;
    }
    var along = Offset.zero;
    var spread = 0.0;
    for (final (time, position) in points) {
      final from = time - end - middle;
      along += (position - points.last.$2) * from;
      spread += from * from;
    }
    return along / spread * Duration.microsecondsPerSecond.toDouble();
  }

  /// 手勢自己估了 [estimated]，換成手指真正的速度。給不經過捲動清單的手勢用；
  /// 不是觸控放開時照原本的。
  static Velocity velocityOr(Velocity estimated) =>
      current?.velocity ?? estimated;

  /// 不經過捲動清單的手勢，放手有多快。快慢的界線和 Flutter 的甩動一樣。
  Velocity get velocity {
    final speed = estimate(VelocityTracker.withKind(PointerDeviceKind.touch))
        .pixelsPerSecond;
    if (speed.distance < kMinFlingVelocity) return Velocity.zero;
    return Velocity(pixelsPerSecond: speed)
        .clampMagnitude(0, kMaxFlingVelocity);
  }

  /// 只有這次拖動的清單能接手一次。吸附翻頁等手勢照原本的速度判斷。
  /// `lead` 是放手那一格要走多久，`advanced` 是放手前沿慣性先走了多遠。`steps`
  /// 是放手前後手指走的兩格，不是一格一格走到放手時沒有。
  ({Duration lead, double advanced, bool stop, ReleaseSteps? steps})? takeFling(
    BuildContext context,
  ) {
    final held = scrollable;
    if (held == null || context != (_glide?.heldBy(held) ?? held)) return null;
    scrollable = null;
    return (
      lead: _lead,
      advanced: _glide?.advancedIn(context) ?? 0,
      stop: _stop,
      steps: _steps,
    );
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
      _movedStamp = _time(down),
      _sentAt = _time(down),
      _sent = down.position;

  /// 畫面落後手指多久。
  static const int _latency = 11000;

  /// 兩筆觸控間隔過大，不用它們估速。和 Flutter 的連續取樣界線相同。
  static const int _sampleBreak = 40000;

  /// 三筆算出的位置和前後兩筆之間差這麼多（邏輯像素），是手指在變速或轉向，
  /// 不是抖動。
  static const double _shakeLimit = .5;

  /// 手指走直線時，旁邊那一軸每格晃這麼多（邏輯像素）不算轉向或變快。
  static const double _wobble = .5;

  /// 推算觸控的間隔最多看幾筆，少於 [_fewestTimed] 筆時不推算。
  static const int _timed = 13;
  static const int _fewestTimed = 5;

  /// 隔這麼久才來的觸控不算連續回報，間隔從這一筆重新算。
  static const int _reportBreak = 14000;

  /// 估放手的速度最多用幾筆，和平台一樣。
  static const int _estimated = 20;

  /// 看手指有沒有慢下來，要往回看多久。
  static const int _easeSpan = 50000;

  final int pointer;
  final Offset _start;
  final glide = TouchGlide();

  static TouchGlide? get dragging {
    final binding = GestureBinding.instance;
    return binding is NativeTouchBinding ? binding._dragging : null;
  }

  /// [pointer] 這次按下的拖動。不是觸控的沒有。
  static TouchGlide? glideOf(int pointer) {
    final binding = GestureBinding.instance;
    return binding is NativeTouchBinding
        ? binding._tracks[pointer]?.glide
        : null;
  }

  /// 正在拖 [from] 的手指改拖 [to]，見 [TouchGlide.handOver]。
  static void handOver(
    ScrollPosition from,
    ScrollPositionWithSingleContext to,
  ) {
    final binding = GestureBinding.instance;
    if (binding is NativeTouchBinding) binding._handOver(from, to);
  }

  /// 手指離開按下的地方最遠多少。
  double reach = 0;

  /// 放開與之後的事件，走完才送。
  final List<PointerEvent> rest = [];

  final List<(int, Offset)> _path;

  /// 最近的觸控，已經走過的也留著。至少二十筆，觸控很密時留滿 [_easeSpan]。
  final List<(int, Offset)> _recent;
  PointerMoveEvent? _latest;

  /// 最後一次真的換位置的時刻。停著時系統仍可能重複送同一個位置。
  int _movedAt;

  /// 同一刻照系統給的整毫秒。放開也是整毫秒，停了多久用這個比。
  int _movedStamp;

  /// 上一格手指讓畫面走了多少。
  Offset _step = Offset.zero;
  int _sentAt;
  Offset _sent;

  static int _time(PointerEvent event) => event.timeStamp.inMicroseconds;

  bool get ended => rest.isNotEmpty;

  /// 還沒走到最新的位置，下一格要接著走。
  bool get hasLater => _path.last.$2 != _sent;

  void add(PointerMoveEvent event) {
    glide.received();
    final stamp = _time(event);
    final time = _exactTime(stamp);
    if (event.position != _path.last.$2) {
      _movedAt = time;
      _movedStamp = stamp;
    }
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
      while (_recent.length > _estimated && _recent[1].$1 <= time - _easeSpan) {
        _recent.removeAt(0);
      }
    }
    _latest = event;
    reach = math.max(reach, (event.position - _start).distance);
  }

  /// 最近幾筆觸控的時刻，照系統給的整毫秒，和最後一筆推算出的時刻。
  final List<int> _stamps = [];
  int _exact = 0;

  /// 系統只給整毫秒，等速的手指換算成位置會忽快忽慢。回報的間隔固定，用最近幾筆
  /// 推回 [stamp] 這一毫秒裡的時刻。看不出間隔時取這一毫秒的中間。
  int _exactTime(int stamp) {
    if (_stamps.isNotEmpty) {
      if (stamp <= _stamps.last) return math.max(_exact, stamp);
      if (stamp - _stamps.last > _reportBreak) _stamps.clear();
    }
    _stamps.add(stamp);
    if (_stamps.length > _timed) _stamps.removeAt(0);
    // 每一筆真正的時刻都落在自己那一毫秒裡，取同時符合每一筆的那段的中間。
    var low = 0.0;
    var high = 999.0;
    final last = _stamps.length - 1;
    if (_stamps.length >= _fewestTimed) {
      final period = (stamp - _stamps.first) / last;
      for (var i = 0; i < last; i++) {
        final late = stamp - _stamps[i] - period * (last - i);
        low = math.max(low, -late);
        high = math.min(high, 999 - late);
      }
      if (low >= high) (low, high) = (0, 999);
    }
    return _exact = stamp + ((low + high) / 2).round();
  }

  /// 在 [frame] 開始畫的這一格該送出的移動。沒有新的觸控時不送。
  PointerMoveEvent? sample(int frame) {
    final want = frame - _latency;
    final newest = _path.last.$1;
    if (want >= newest) return finish();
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

  /// 到最後一筆為止，手指連續移動了幾次，最多數到三。起步前重送的位置不算，
  /// 和整段收到幾筆無關；最後一筆沒動就是停住了，一次也不算。
  int get _moves {
    var moves = 0;
    for (var i = _recent.length - 1; i > 0 && moves < 3; i--) {
      final (from, a) = _recent[i - 1];
      final (to, b) = _recent[i];
      if (a == b) break;
      moves++;
      if (to - from > _sampleBreak) break;
    }
    return moves;
  }

  bool get canFling {
    // 只移動一次看不出是不是連續移動，仍保留正常 60 Hz 短甩。
    final limit = _moves < 2 ? 17000 : _sampleBreak;
    return rest.first is PointerUpEvent &&
        _time(rest.first) - _movedStamp <= limit;
  }

  /// 手指正在慢下來：最後 20 毫秒的速度不到再前面 30 毫秒的七成。慢慢收尾時
  /// 系統常晚二三十毫秒才說手指離開；等速移動卻突然沒有回報，多半是真的按住了。
  bool get _easing {
    final end = _recent.last.$1;
    if (_recent.first.$1 > end - _easeSpan) return false;
    double at(int time) {
      final next = _recent.indexWhere((p) => p.$1 >= time);
      final (to, b) = _recent[next];
      if (to == time) return b.dy;
      final (from, a) = _recent[next - 1];
      return a.dy + (b.dy - a.dy) * (time - from) / (to - from);
    }

    final middle = at(end - 20000);
    final late = (_recent.last.$2.dy - middle) / 20;
    final early = (middle - at(end - _easeSpan)) / 30;
    return late * early > 0 && late.abs() < early.abs() * .7;
  }

  /// 手指慢慢收尾，下一筆觸控卻沒有出現：多半已經離開，只是還沒收到放開。
  /// 用原始觸控估速，不把先走的路算成手指的新座標。
  bool advance(int frame) {
    if (_moves < 3 || sinceMove(frame) > _sampleBreak || !_easing) return false;
    final end = _recent.length - 1;
    final direction = (_recent.last.$2.dy - _recent[end - 1].$2.dy).sign;
    final intervals = <int>[];
    for (var i = end; i > end - 3; i--) {
      final gap = _recent[i].$1 - _recent[i - 1].$1;
      final dy = _recent[i].$2.dy - _recent[i - 1].$2.dy;
      if (gap > _sampleBreak || dy * direction * 1000000 < 40 * gap) {
        return false;
      }
      intervals.add(gap);
    }
    intervals.sort();
    if (frame - _movedAt < intervals[1] * 1.5) return true;
    return glide.advance(
      sinceMove(frame),
      _sampleBreak - _latency,
      () => TouchRelease._(pointer, Duration.zero, _forSpeed),
      direction: direction,
    );
  }

  /// 給估速用的最後幾筆。
  List<(int, Offset)> get _forSpeed =>
      _recent.sublist(math.max(0, _recent.length - _estimated));

  TouchRelease release(Duration lead, [ReleaseSteps? steps]) {
    if (_time(rest.first) - (_stamps.lastOrNull ?? _recent.last.$1) >
        _sampleBreak) {
      return TouchRelease._(pointer, Duration.zero, const []);
    }
    return TouchRelease._(pointer, lead, _forSpeed, glide, !canFling, steps);
  }

  /// 扣掉顯示取樣的時間，最後的移動已經走完多久。
  int sinceMove(int time) => math.max(0, time - _latency - _movedAt);

  /// 已經放開，下一格 [next] 就會走完，而且從 [from] 剩下的路比上一格走的 [before]
  /// 還短。分兩格走會特別慢，這一格就走完，接著滑。中途折返的照原本一格一格走。
  bool slowsToEnd(int next, Offset from, Offset before) {
    if (!ended || next - _latency < _path.last.$1) return false;
    final left = [from, _sent, for (final (_, at) in _path.skip(1)) at];
    // 直向和橫向分開看，斜著拖時清單只走其中一邊。
    bool slows(double Function(Offset) axis) {
      final way = axis(before).sign;
      for (var i = 1; i < left.length; i++) {
        if ((axis(left[i]) - axis(left[i - 1])) * way < -_wobble) return false;
      }
      return (axis(left.last) - axis(from)).abs() <=
          axis(before).abs() + _wobble;
    }

    return slows((at) => at.dx) && slows((at) => at.dy);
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
}
