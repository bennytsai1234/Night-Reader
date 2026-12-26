import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 每一格開始時，照 Android 原生捲動的規則決定手指現在在哪裡。
///
/// Flutter 內建的重採樣固定往回取 38 毫秒，是照 60 Hz 算的，起步、反向與
/// 停下都晚一大段。原生（frameworks/native 的 `Resampler.cpp`）只往回取 5 毫秒，
/// 還沒收到之後的座標時才往前推一小段。這裡收到的是系統一有就送來的觸控，
/// 在畫這一格之前才取，不必等下一格。
///
/// 按下與放開照送達的時間立刻處理，只有移動會等到下一格。Android 與 iOS 共用。
mixin NativeTouchBinding on GestureBinding, SchedulerBinding {
  final Map<int, TouchTrack> _tracks = <int, TouchTrack>{};

  /// 把一格開始畫的時刻換成觸控用的時鐘，單位是微秒。
  @protected
  int touchTime(int start) => start;

  @override
  void handlePointerEvent(PointerEvent event) {
    if (event.kind != PointerDeviceKind.touch) {
      super.handlePointerEvent(event);
      return;
    }
    switch (event) {
      case PointerDownEvent():
        _tracks[event.pointer] = TouchTrack(event);
      case PointerMoveEvent():
        final track = _tracks[event.pointer];
        if (track == null) break;
        track.add(event);
        if (framesEnabled && track.hasLater) {
          scheduleFrame();
        } else if (track.finish() case final move?) {
          // 手指停著，或畫面沒在更新（例如 App 在背景），不必等下一格。
          super.handlePointerEvent(move);
        }
        return;
      case PointerUpEvent() || PointerCancelEvent():
        final rest = _tracks.remove(event.pointer)?.finish();
        if (rest != null) super.handlePointerEvent(rest);
      default:
        break;
    }
    super.handlePointerEvent(event);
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
        waiting |= track.hasLater;
      }
      if (waiting) {
        addPostFrameCallback((_) => scheduleFrame());
      }
    }
    super.handleBeginFrame(rawTimeStamp);
  }
}

/// 一根按著的手指。時間單位是微秒。
final class TouchTrack {
  TouchTrack(PointerDownEvent down)
    : _path = [(_time(down), down.position)],
      _sentAt = _time(down),
      _sent = down.position;

  /// 以下四個數字與 Android 相同。
  static const int _latency = 5000;
  static const int _minGap = 2000;
  static const int _maxGap = 20000;
  static const int _maxPrediction = 8000;

  /// 觸控比畫面新這麼多，就是兩邊的時鐘對不起來，直接用最新的位置。
  static const int _clockLimit = 100000;

  final List<(int, Offset)> _path;
  PointerMoveEvent? _latest;
  int _sentAt;
  Offset _sent;

  /// 從哪一筆往前推過。同一筆只推一次，手指停住後不再要求移動。
  int? _guessedFrom;

  /// 目前顯示的位置是從這一筆往前推的，不是手指真的到過的位置。
  Offset? _guessedAt;

  static int _time(PointerEvent event) => event.timeStamp.inMicroseconds;

  /// 還沒走到最新的位置，下一格要接著走。
  bool get hasLater => _path.last.$2 != (_guessedAt ?? _sent);

  void add(PointerMoveEvent event) {
    final time = _time(event);
    if (time <= _path.last.$1) {
      // 系統只給整毫秒，同一毫秒的兩筆留後面那筆。
      _path.last = (_path.last.$1, event.position);
    } else {
      _path.add((time, event.position));
    }
    _latest = event;
  }

  /// 在 [frame] 開始畫的這一格該送出的移動。沒有新的觸控時不送。
  PointerMoveEvent? sample(int frame) {
    if (_latest == null) return null;
    final newest = _path.last.$1;
    if (newest - frame > _clockLimit) return finish();
    final want = frame - _latency;
    if (want < newest) {
      final next = _path.indexWhere((p) => p.$1 > want);
      if (next == 0) return null;
      final (from, a) = _path[next - 1];
      final (to, b) = _path[next];
      if (next > 1) _path.removeRange(0, next - 1);
      // 兩筆太近時時間不夠準，原生也只用前一筆。
      if (to - from < _minGap) return _move(from, a);
      if (a == b && a == _guessedAt) return _stay(want);
      return _move(want, Offset.lerp(a, b, (want - from) / (to - from))!);
    }
    if (_guessedFrom == newest) return null;
    final last = _path.last.$2;
    if (_path.length < 2) return _move(newest, last);
    final (before, previous) = _path[_path.length - 2];
    final gap = newest - before;
    _path.removeRange(0, _path.length - 2);
    if (last == previous && last == _guessedAt) return _stay(newest);
    if (gap < _minGap || gap > _maxGap) return _move(newest, last);
    _guessedFrom = newest;
    final int time = math.min(
      want,
      newest + math.min(gap ~/ 2, _maxPrediction),
    );
    final guess = _move(
      time,
      last + (last - previous) * ((time - newest) / gap),
    );
    if (guess != null) _guessedAt = last;
    return guess;
  }

  /// 往前推之後手指就停住：停在顯示的位置，不為了一點點推過頭再退回來。
  PointerMoveEvent? _stay(int time) {
    final guessedAt = _guessedAt;
    final event = _move(time, _sent);
    _guessedAt = guessedAt;
    return event;
  }

  /// 剩下的照實際的位置走完，不推算。
  ///
  /// 停住的手指只差推過頭的那一點時不送：放開前多一筆移動，會被當成甩動。
  PointerMoveEvent? finish() {
    if (_latest == null) return null;
    final (time, position) = _path.last;
    if (_path.length > 2) _path.removeRange(0, _path.length - 2);
    return position == _guessedAt ? _stay(time) : _move(time, position);
  }

  PointerMoveEvent? _move(int time, Offset position) {
    if (time <= _sentAt) return null;
    final event = _latest!.copyWith(
      timeStamp: Duration(microseconds: time),
      position: position,
      delta: position - _sent,
    );
    _sentAt = time;
    _sent = position;
    _guessedAt = null;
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
