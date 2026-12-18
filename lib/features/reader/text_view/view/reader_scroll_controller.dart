import 'dart:async';

import 'package:flutter/gestures.dart' show Drag;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 正文的捲動控制器，位置物件換成 [ReaderScrollPosition]。
final class ReaderScrollController extends ScrollController {
  ReaderScrollController({super.initialScrollOffset, super.keepScrollOffset});

  @override
  ReaderScrollPosition get position => super.position as ReaderScrollPosition;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return ReaderScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

/// 翻頁動畫期間，手指按下不會停住動畫。
///
/// 原生 Scrollable 在按下的瞬間就會 hold 住進行中的捲動，這時還分不出
/// 是點擊還是拖動。翻頁的連點每一下都要接著前一下繼續捲，所以翻頁動畫
/// 不讓按下停住；手指真的拖動時，拖動照常取代動畫、由使用者接手。
final class ReaderScrollPosition extends ScrollPositionWithSingleContext {
  ReaderScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  ScrollActivity? _pageTurn;
  _Retarget? _retarget;
  double _pageTurnTarget = 0;

  /// 目前是否正在跑 [animatePageTo] 開始的動畫。
  bool get isPageTurning => activity != null && identical(activity, _pageTurn);

  /// 翻頁動畫；動畫進行中再呼叫一次會從目前位置改捲到新的目標。
  ///
  /// 進行中改目標時不在點下去的當下換，留到下一幀開頭、原本的動畫走完這一幀
  /// 才換：當下就換的話新動畫的第一幀還沒有時間差，正文停住一幀才又起步
  /// （`docs/research/motion-audit.md`「連點翻頁」）。換之前又點的只留最後
  /// 一個目標。
  Future<void> animatePageTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    if (!isPageTurning) return _startPageTurn(to, duration, curve);
    final pending = _retarget;
    if (pending != null) {
      pending
        ..to = to
        ..duration = duration
        ..curve = curve;
      return pending.done.future;
    }
    final retarget = _Retarget(
      from: activity!,
      to: to,
      duration: duration,
      curve: curve,
    );
    _retarget = retarget;
    retarget.callbackId = SchedulerBinding.instance.scheduleFrameCallback(
      (_) => _startRetarget(retarget),
    );
    return retarget.done.future;
  }

  Future<void> _startPageTurn(double to, Duration duration, Curve curve) {
    final done = animateTo(to, duration: duration, curve: curve);
    _pageTurn = activity is DrivenScrollActivity ? activity : null;
    _pageTurnTarget = to;
    return done;
  }

  void _startRetarget(_Retarget retarget) {
    if (!identical(_retarget, retarget)) return;
    _retarget = null;
    final current = activity;
    // 原本的翻頁還在跑，或剛好在這一幀走到目標停下：接著翻。其他情況（手指
    // 拖動接手、程式跳到別處）位置歸新的那一方，不再捲。
    final continues =
        identical(current, retarget.from) ||
        (current is IdleScrollActivity &&
            (pixels - _pageTurnTarget).abs() < 0.5);
    if (!continues) {
      retarget.done.complete();
      return;
    }
    retarget.done.complete(
      _startPageTurn(retarget.to, retarget.duration, retarget.curve),
    );
  }

  @override
  void dispose() {
    final retarget = _retarget;
    _retarget = null;
    if (retarget != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(retarget.callbackId);
      retarget.done.complete();
    }
    super.dispose();
  }

  @override
  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    if (!isPageTurning) return super.hold(holdCancelCallback);
    return _PassiveHold(holdCancelCallback);
  }

  /// 正文上只有捲動手勢時，單純的點擊也會在放開時贏得手勢競技場，發出
  /// 零位移的拖動開始。翻頁動畫期間先不讓拖動接手，等手指真的移動了才
  /// 開始拖動。
  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    if (!isPageTurning) return super.drag(details, dragCancelCallback);
    return _DeferredDrag(
      begin: () => super.drag(details, dragCancelCallback),
      onCanceled: dragCancelCallback,
    );
  }
}

/// 翻頁中改目標、等下一幀開頭才換的那一筆。
final class _Retarget {
  _Retarget({
    required this.from,
    required this.to,
    required this.duration,
    required this.curve,
  });

  final ScrollActivity from;
  double to;
  Duration duration;
  Curve curve;
  int callbackId = 0;
  final Completer<void> done = Completer<void>();
}

/// 不停住動畫的 hold：手勢結束（點擊、長按）時只通知 Scrollable 放掉它。
final class _PassiveHold implements ScrollHoldController {
  _PassiveHold(this._onCanceled);

  final VoidCallback _onCanceled;

  @override
  void cancel() => _onCanceled();
}

/// 第一次有位移時才開始的拖動；沒移動就結束的手勢只放掉它。
final class _DeferredDrag implements Drag {
  _DeferredDrag({required this.begin, required this.onCanceled});

  final Drag Function() begin;
  final VoidCallback onCanceled;
  Drag? _drag;

  @override
  void update(DragUpdateDetails details) {
    if (_drag == null && details.delta == Offset.zero) return;
    (_drag ??= begin()).update(details);
  }

  @override
  void end(DragEndDetails details) {
    final drag = _drag;
    if (drag == null) {
      onCanceled();
    } else {
      drag.end(details);
    }
  }

  @override
  void cancel() {
    final drag = _drag;
    if (drag == null) {
      onCanceled();
    } else {
      drag.cancel();
    }
  }
}
