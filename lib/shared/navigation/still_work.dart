import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';

import '../theme/app_tokens.dart';

/// 趁畫面靜止先做的工作，一幀做一件（ADR 0037 策略一、四）：先建畫面外的
/// 列、補換看不見的頁面的配色。
///
/// 手指按著、有動畫在播（捲動、換頁）就讓路，停了再等 [AppMotion.stillGap]
/// 接著做。只提早做，不保證輪得到：畫面要用到的當下，自己直接做完並 [remove]。
/// 畫面上有一直在播的動畫時，只有訂了最長等待的工作（[add] 的 `atMost`）會做。
/// 不為了等而多畫一幀。
class StillWork {
  StillWork._();

  static final StillWork instance = StillWork._();

  /// 照排進來的順序做；同一件只排一次。
  final Set<VoidCallback> _jobs = {};

  /// 其中不必先等 [AppMotion.stillGap] 的；一讓路就都要等。
  final Set<VoidCallback> _settled = {};

  /// 訂了最長等待的工作，最多等動畫多久。
  final Map<VoidCallback, Duration> _limits = {};

  /// [_limits] 裡的工作從哪一幀開始等動畫；手指按下就重算。
  final Map<VoidCallback, Duration> _waitingSince = {};

  /// 正在做一件；它接著排的下一段不算新的打擾。
  bool _running = false;

  /// 有工作在排時才聽手指與動畫。
  bool _active = false;

  /// 按在畫面上的手指。
  final Set<int> _touching = {};

  /// 靜止了，正在等 [AppMotion.stillGap]。
  Timer? _still;

  /// 靜止滿 [AppMotion.stillGap] 了，之後沒有再動過。
  bool _rested = false;

  /// 已經登記在下一幀畫完時再看一次。
  bool _watching = false;

  /// [job] 做的事要排下一幀（通常是一次 `setState`）；做的那一刻已經從隊伍
  /// 拿掉，還有下一段就再排一次。
  ///
  /// [settled]：呼叫端知道這一刻畫面已經停住（例如換場剛播完），不先等
  /// [AppMotion.stillGap]。平常要等：動畫可能下一幀才開始。
  ///
  /// [atMost]：動畫播了這麼久還沒停就不再等，一樣一幀做一件，手指按著時照樣
  /// 讓路。畫面上有一直在播的動畫（轉圈、呼吸的骨架）時才輪得到。
  void add(VoidCallback job, {bool settled = false, Duration? atMost}) {
    _jobs.add(job);
    if (atMost != null) _limits[job] = atMost;
    if (settled) {
      _settled.add(job);
    } else if (!_running) {
      _rested = false;
    }
    if (!_active) {
      _active = true;
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    } else if (_running || !settled || _watching) {
      // 下一次輪到已經排好（[_watching]），照順序等它：這一格剛做完的事可能登記了
      // 只叫一次的回呼，搶著看會當成有動畫在播，又要重等一段靜止。
      return;
    }
    switch (SchedulerBinding.instance.schedulerPhase) {
      case SchedulerPhase.idle || SchedulerPhase.postFrameCallbacks:
        _advance();
      case _:
        _afterFrame();
    }
  }

  void remove(VoidCallback job) {
    if (_take(job) && _jobs.isEmpty) _rest();
  }

  /// 從隊伍拿掉；本來就沒在排時是 false。
  bool _take(VoidCallback job) {
    _settled.remove(job);
    _limits.remove(job);
    _waitingSince.remove(job);
    return _jobs.remove(job);
  }

  void _rest() {
    _active = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _touching.clear();
    _disturbed();
  }

  /// 畫面在動：之後要再靜止一段才接著做。
  void _disturbed() {
    _settled.clear();
    _rested = false;
    _still?.cancel();
    _still = null;
  }

  void _onPointer(PointerEvent event) {
    switch (event) {
      case PointerDownEvent() || PointerMoveEvent():
        _touching.add(event.pointer);
      case PointerUpEvent() || PointerCancelEvent():
        _touching.remove(event.pointer);
      case _:
        return;
    }
    _disturbed();
    _waitingSince.clear();
    if (_touching.isEmpty) _waitStill();
  }

  void _waitStill() => _still ??= Timer(AppMotion.stillGap, () {
    _still = null;
    _rested = true;
    _advance();
  });

  void _afterFrame() {
    if (_watching) return;
    _watching = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _watching = false;
      _advance();
    });
  }

  /// 等動畫等到期的第一件；[now] 是這一幀的時間。
  VoidCallback? _overdue(Duration now) {
    for (final MapEntry(key: job, value: limit) in _limits.entries) {
      if (now - (_waitingSince[job] ??= now) >= limit) return job;
    }
    return null;
  }

  void _advance() {
    if (_jobs.isEmpty || _touching.isNotEmpty) return;
    final scheduler = SchedulerBinding.instance;
    final moving = scheduler.transientCallbackCount > 0;
    if (moving) _disturbed();
    final busy = moving || scheduler.hasScheduledFrame;
    final job = moving
        ? _overdue(scheduler.currentSystemFrameTimeStamp)
        : busy
        ? null
        : _rested
        ? _jobs.first
        : _settled.firstOrNull;
    if (job == null) {
      busy ? _afterFrame() : _waitStill();
      return;
    }
    _take(job);
    _running = true;
    job();
    _running = false;
    if (_jobs.isEmpty) {
      _rest();
    } else {
      scheduler.ensureVisualUpdate();
      _afterFrame();
    }
  }
}
