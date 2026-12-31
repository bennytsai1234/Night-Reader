import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/core/input/touch_glide.dart';

/// 每一格開始時，決定手指現在在哪裡：取開始畫之前 12 毫秒的位置。
///
/// 鬆緊由使用者依手感選定。觸控只在收到的座標之間取。連續移動時突然缺少回報，
/// 由已在捲動的清單短暫接手。每次參考最近三筆觸控，手指的微抖與時間的誤差不會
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
  int? _lastTouchFrame;
  int? _samplingStart;

  /// 只在這一格派送手指位移時有效，逾時的工作不能沿用舊畫面的時間。
  static int? get samplingStart {
    final binding = GestureBinding.instance;
    return binding is NativeTouchBinding ? binding._samplingStart : null;
  }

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
        track.add(event, previousFrame: _lastTouchFrame);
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

  /// 走到最後的位置，送出放開與之後的事件。[lead] 見 [TouchRelease.takeFling]。
  void _end(TouchTrack track, {Duration lead = Duration.zero}) {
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
          : track.release(lead);
      try {
        super.handlePointerEvent(event);
      } finally {
        _release = outer;
      }
    }
  }

  @override
  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _lastFrame = null;
      _lastTouchFrame = null;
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
      final start = touchTime(rawTimeStamp.inMicroseconds - period);
      _lastTouchFrame = start;
      var waiting = false;
      for (final track in _tracks.values.toList(growable: false)) {
        final event = track.sample(start);
        if (event != null) {
          _samplingStart = start;
          try {
            _sendMove(track, event);
          } finally {
            _samplingStart = null;
          }
        }
        if (track.hasLater) {
          waiting = true;
        } else if (track.ended) {
          _end(track, lead: _leadOf(track, start, rawTimeStamp, period));
        } else if (track.glide.active) {
          final last = _lastFrame;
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

  /// 放手那一格要走多久，最多一格。中間沒畫的不補：文字已經停住幾格，再一次補走
  /// 就是跳一大步。
  Duration _leadOf(TouchTrack track, int start, Duration frame, int period) {
    final last = _lastFrame;
    if (last == null || frame <= last) return Duration.zero;
    return Duration(
      microseconds: track.glide.started
          ? period
          : math.min(period, track.sinceMove(start)),
    );
  }
}

/// 正在處理的一次放開或取消。只在交給 App 的那段期間有，處理完就沒有了。
final class TouchRelease {
  TouchRelease._(
    this.pointer,
    this._lead,
    this._touches, [
    this._glide,
    this._stop = false,
  ]);

  static TouchRelease? get current {
    final binding = GestureBinding.instance;
    return binding is NativeTouchBinding ? binding._release : null;
  }

  final int pointer;

  /// 系統送來的最後幾筆觸控，沒有平滑過。停住才放開，或系統收走了這次觸控
  /// （拉下通知列、返回手勢接手）時是空的：不是讀者甩出去的。
  final List<(int, Offset)> _touches;
  final TouchGlide? _glide;
  final bool _stop;
  final Duration _lead;

  /// 接手這根手指的清單。同一次放開可能讓別的清單也動起來，只補這一個。
  BuildContext? scrollable;

  /// 放手的速度看最後這一小段，單位是微秒。再長會把減速前的速度算進來，再短
  /// 只剩兩三筆，手指的微抖會變成速度。
  static const int _recentSpan = 24000;

  /// 手指還在加速時，平台估的速度最多取到最後這一小段的幾倍。
  static const double _pushLimit = 1.5;

  /// 手指離開時的速度，照系統送來的觸控算，不照給畫面用的平滑位置：平滑會把
  /// 還在移動的手指看成停了，或往回走。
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
  /// `lead` 是放手那一格要走多久，`advanced` 是放手前沿慣性先走了多遠。
  ({Duration lead, double advanced, bool stop})? takeFling(
    BuildContext context,
  ) {
    final held = scrollable;
    if (held == null || context != (_glide?.heldBy(held) ?? held)) return null;
    scrollable = null;
    return (
      lead: _lead,
      advanced: _glide?.advancedIn(context) ?? 0,
      stop: _stop,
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
      _sentAt = _time(down),
      _sent = down.position;

  /// 畫面落後手指多久。
  static const int _latency = 12000;

  /// 觸控比畫面新這麼多，就是兩邊的時鐘對不起來，直接用最新的位置。
  static const int _clockLimit = 100000;

  /// 兩筆觸控間隔過大，不用它們估速。和 Flutter 的連續取樣界線相同。
  static const int _sampleBreak = 40000;

  /// 三筆算出的位置和前後兩筆之間差這麼多（邏輯像素），是手指在變速或轉向，
  /// 不是抖動。
  static const double _shakeLimit = .5;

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
  int _sentAt;
  Offset _sent;

  static int _time(PointerEvent event) => event.timeStamp.inMicroseconds;

  bool get ended => rest.isNotEmpty;

  /// 還沒走到最新的位置，下一格要接著走。
  bool get hasLater => _path.last.$2 != _sent;

  int? _lateAt;

  void add(PointerMoveEvent event, {int? previousFrame}) {
    glide.received();
    final time = _time(event);
    // 一批晚到的觸控即使已經全數送進來，也不能拿它的尾端猜放手。
    if (previousFrame != null && previousFrame - time > _latency) {
      _lateAt = time;
    }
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
      while (_recent.length > _estimated && _recent[1].$1 <= time - _easeSpan) {
        _recent.removeAt(0);
      }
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
        _time(rest.first) - _movedAt <= limit;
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
    if (_lateAt != null && _lateAt! >= _recent[end - 3].$1) return false;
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

  TouchRelease release(Duration lead) {
    if (_time(rest.first) - _recent.last.$1 > _sampleBreak) {
      return TouchRelease._(pointer, Duration.zero, const []);
    }
    return TouchRelease._(pointer, lead, _forSpeed, glide, !canFling);
  }

  /// 扣掉顯示取樣的時間，最後的移動已經走完多久。
  int sinceMove(int time) => math.max(0, time - _latency - _movedAt);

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
