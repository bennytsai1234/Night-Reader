import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoTheme, CupertinoThemeData;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'app_tokens.dart';

/// 換配色時，看不見的頁面先留著舊配色，等畫面靜止再一頁一幀補換。
///
/// 換配色會讓每個讀主題的元件重建。被別的頁面蓋住的頁、沒在畫面上的分頁也
/// 一起重建的話，全擠在點下去的那一幀（ADR 0037 策略一：重的工作放在靜止時）。
///
/// 看不看得見只問 [TickerMode]：被不透明頁面完全蓋住的頁，Overlay 會關掉它；
/// 沒露出來的分頁由主頁關掉。頁面只要要露出來（返回、右滑返回剛開始、切分頁、
/// 左右滑動分頁），它在同一幀打開，這裡也在同一幀、畫出來之前換上現在的配色，
/// 所以不會有一幀看到舊的。補換只是提早做，沒輪到也不會錯。
class ThemeWhenShown extends StatefulWidget {
  const ThemeWhenShown({super.key, required this.child});

  final Widget child;

  /// [context] 所在頁面留著配色的那幾層的外面；沒有就是 [context] 自己。
  ///
  /// 彈出層會把打開處到 Navigator 之間的主題複製一份定住，複製到這一層的話，
  /// 開著時系統換深淺就不跟著換，所以從這裡打開（`PopupOrigin`）。
  static BuildContext outsideOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_Outside>()?.context ?? context;

  @override
  State<ThemeWhenShown> createState() => _ThemeWhenShownState();
}

/// 記住最外面那一層 [ThemeWhenShown] 的位置。
class _Outside extends InheritedWidget {
  const _Outside({required this.context, required super.child});

  final BuildContext context;

  @override
  bool updateShouldNotify(_Outside oldWidget) => false;
}

class _ThemeWhenShownState extends State<ThemeWhenShown> {
  /// 這一頁現在用的配色與內容。
  ThemeData? _theme;
  late CupertinoThemeData _cupertino;
  late Widget _child;

  /// 輪到這一頁補換（[_Backlog]）。
  bool _due = false;

  void _catchUp() => setState(() => _due = true);

  @override
  void dispose() {
    _Backlog.instance.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // [Theme] 的 Cupertino 配色取自上一層，不一起留著的話，每個讀主題的元件還是
    // 會跟著它重建。
    final cupertino = CupertinoTheme.of(context);
    final shown = TickerMode.valuesOf(context).enabled;
    if (_theme == null || shown || _due) {
      _theme = theme;
      _cupertino = cupertino;
      // 換配色時 Navigator 會叫每一個路由重新產生頁面，不是 const 的頁面整頁
      // 重建，所以連內容一起留著。
      _child = widget.child;
    }
    _due = false;
    final current =
        identical(_child, widget.child) &&
        (identical(_theme, theme) || _theme == theme);
    if (current) {
      _Backlog.instance.remove(this);
    } else {
      _Backlog.instance.add(this);
    }
    return _Outside(
      context: ThemeWhenShown.outsideOf(context),
      child: CupertinoTheme(
        data: _cupertino,
        child: Theme(data: _theme!, child: _child),
      ),
    );
  }
}

/// 等著補換配色的頁面。畫面靜止、手指也沒按著時一幀換一頁；有動畫或手指按著
/// 就讓路，停了再接著換。不為了等而多畫一幀。
class _Backlog {
  _Backlog._();

  static final _Backlog instance = _Backlog._();

  final Set<_ThemeWhenShownState> _waiting = {};

  /// 按在畫面上的手指。
  final Set<int> _touching = {};

  /// 靜止了，再等 [AppMotion.stillGap] 就換下一頁。
  Timer? _still;

  /// 已經登記在下一幀畫完時再看一次。
  bool _watching = false;

  void add(_ThemeWhenShownState page) {
    final first = _waiting.isEmpty;
    _waiting.add(page);
    if (!first) return;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    _checkAfterFrame();
  }

  void remove(_ThemeWhenShownState page) {
    if (!_waiting.remove(page) || _waiting.isNotEmpty) return;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _touching.clear();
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
    _still?.cancel();
    _still = _touching.isEmpty ? Timer(AppMotion.stillGap, _next) : null;
  }

  void _checkAfterFrame() {
    if (_watching) return;
    _watching = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _watching = false;
      if (_waiting.isEmpty || _touching.isNotEmpty) return;
      if (SchedulerBinding.instance.transientCallbackCount > 0) {
        _checkAfterFrame();
      } else {
        _still ??= Timer(AppMotion.stillGap, _next);
      }
    });
  }

  void _next() {
    _still = null;
    if (_waiting.isEmpty) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.transientCallbackCount > 0 || scheduler.hasScheduledFrame) {
      _checkAfterFrame();
      return;
    }
    _waiting.first._catchUp();
    // 換完這一頁，下一頁（或這一頁裡沒露出來的分頁）等這一幀畫完再換。
    scheduler.addPostFrameCallback((_) {
      if (_waiting.isNotEmpty && _touching.isEmpty) {
        _still ??= Timer(Duration.zero, _next);
      }
    });
  }
}
