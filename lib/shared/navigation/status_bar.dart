import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 掛在根 Navigator 的狀態列策略；見 [StatusBarPolicy]。
final StatusBarPolicy statusBarPolicy = StatusBarPolicy();

/// 系統列的顯示狀態。
enum _SystemBars {
  shown,

  /// 收起狀態列，保留導覽列。
  statusHidden,

  /// 兩條都收起：Android 的沉浸模式，從邊緣滑動叫出、幾秒後自己收回。
  allHidden,
}

/// 狀態列可見性跟著最前面的整頁頁面走。
///
/// 最前面的不透明路由以 [StatusBarHidden] 要求隱藏時收起狀態列（要求一起
/// 隱藏導覽列時兩條都收），其餘頁面一律顯示。底部面板、對話框與選單是透明
/// 路由，蓋在頁面上時沿用底下頁面的決定。頁面推入或彈出的當下就重新決定，
/// 因此從閱讀頁返回時，狀態列在返回動畫進行中就回來。
///
/// 頁面排版由 [StatusBarStableInset] 固定在狀態列原本的高度，狀態列收起或
/// 出現都不會推動頁面。
class StatusBarPolicy extends NavigatorObserver {
  final List<Route<dynamic>> _routes = <Route<dynamic>>[];

  /// 要求隱藏的路由，以及它要的隱藏方式。
  final Map<Route<dynamic>, _SystemBars> _hidingRoutes =
      <Route<dynamic>, _SystemBars>{};

  /// App 啟動時系統列是顯示的。
  _SystemBars _applied = _SystemBars.shown;
  bool _syncScheduled = false;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
    _scheduleSync();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _forget(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _forget(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (oldRoute != null) _hidingRoutes.remove(oldRoute);
    if (newRoute == null) {
      if (index >= 0) _routes.removeAt(index);
    } else if (index >= 0) {
      _routes[index] = newRoute;
    } else {
      _routes.add(newRoute);
    }
    _scheduleSync();
  }

  void _forget(Route<dynamic> route) {
    _routes.remove(route);
    _hidingRoutes.remove(route);
    _scheduleSync();
  }

  void _setHiding(Route<dynamic> route, _SystemBars bars) {
    final previous = bars == _SystemBars.shown
        ? _hidingRoutes.remove(route)
        : _hidingRoutes[route];
    if (bars != _SystemBars.shown) _hidingRoutes[route] = bars;
    if ((previous ?? _SystemBars.shown) != bars) _scheduleSync();
  }

  _SystemBars get _frontPageBars {
    for (final route in _routes.reversed) {
      if (route is TransitionRoute && route.opaque) {
        return _hidingRoutes[route] ?? _SystemBars.shown;
      }
    }
    return _SystemBars.shown;
  }

  void _scheduleSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    // 新頁面推入後，下一幀才建出它的 [StatusBarHidden]；等這一幀結束再決定，
    // 換源改開另一個閱讀頁時才不會在兩頁之間閃出狀態列。
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _syncScheduled = false;
        _apply(_frontPageBars);
      })
      ..ensureVisualUpdate();
  }

  void _apply(_SystemBars bars) {
    if (_applied == bars) return;
    _applied = bars;
    if (bars == _SystemBars.shown) {
      SystemChrome.setSystemUIChangeCallback(null);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } else {
      _hide(bars);
      SystemChrome.setSystemUIChangeCallback(_rehideAfterReveal);
    }
  }

  /// 兩條都收時用沉浸模式：從邊緣滑動叫出的系統列疊在畫面上、幾秒後自己
  /// 收回，點正文照常交給閱讀器。`manual` 兩條都不留等於 `leanBack`，點一
  /// 下畫面就叫出系統列、那一下也不交給 App，翻頁會少一下。
  static Future<void> _hide(_SystemBars bars) => bars == _SystemBars.allHidden
      ? SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky)
      : SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: const [SystemUiOverlay.bottom],
        );

  /// 使用者從頂端下滑叫出狀態列後，稍候再收回。
  Future<void> _rehideAfterReveal(bool systemOverlaysAreVisible) async {
    if (!systemOverlaysAreVisible) return;
    await Future<void>.delayed(const Duration(seconds: 3));
    if (_applied != _SystemBars.shown) await _hide(_applied);
  }
}

/// 所在頁面位於最前面時要求隱藏狀態列；[hidden] 為 false 時不提出要求。
/// [hideNavigationBar] 時連導覽列一起收（只在 [hidden] 時起作用）。
///
/// 要求交給所在 Navigator 掛著的 [StatusBarPolicy]；Navigator 沒掛策略時
/// 不起作用。
class StatusBarHidden extends StatefulWidget {
  const StatusBarHidden({
    super.key,
    required this.hidden,
    this.hideNavigationBar = false,
    required this.child,
  });

  final bool hidden;
  final bool hideNavigationBar;
  final Widget child;

  _SystemBars get _bars => !hidden
      ? _SystemBars.shown
      : hideNavigationBar
      ? _SystemBars.allHidden
      : _SystemBars.statusHidden;

  @override
  State<StatusBarHidden> createState() => _StatusBarHiddenState();
}

class _StatusBarHiddenState extends State<StatusBarHidden> {
  Route<dynamic>? _route;
  StatusBarPolicy? _policy;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (identical(route, _route)) return;
    _withdraw();
    _route = route;
    _policy = route?.navigator?.widget.observers
        .whereType<StatusBarPolicy>()
        .firstOrNull;
    _submit();
  }

  @override
  void didUpdateWidget(StatusBarHidden oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget._bars != widget._bars) _submit();
  }

  @override
  void dispose() {
    _withdraw();
    super.dispose();
  }

  void _submit() {
    final route = _route;
    if (route != null) _policy?._setHiding(route, widget._bars);
  }

  void _withdraw() {
    final route = _route;
    if (route != null) _policy?._setHiding(route, _SystemBars.shown);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 讓底下所有頁面的上緣內距至少保留狀態列原本的高度，不論狀態列是否顯示。
///
/// Flutter 在狀態列隱藏時把上緣內距降成只剩挖孔高度；頁面若照這個值排版，
/// 狀態列收起或出現時整頁會上下跳。掛在 MaterialApp.builder，對所有路由
/// 生效；閱讀正文的頁首另依挖孔高度排版，不受影響。
class StatusBarStableInset extends StatefulWidget {
  const StatusBarStableInset({super.key, required this.child});

  final Widget child;

  /// 閱讀器隱藏狀態列時使用，在書架上就先量好。
  static double? topCutoutExtentOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TopCutoutExtent>()?.extent;

  @override
  State<StatusBarStableInset> createState() => _StatusBarStableInsetState();
}

class _StatusBarStableInsetState extends State<StatusBarStableInset>
    with WidgetsBindingObserver {
  static const MethodChannel _systemBars = MethodChannel(
    'night_reader/system_bars',
  );

  FlutterView? _view;
  ({Size size, double ratio, double? statusBar, double? cutout})? _measured;
  int _measurement = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final view = View.of(context);
    if (identical(view, _view)) return;
    _view = view;
    _measured = null;
    unawaited(_refresh(view));
  }

  @override
  void didChangeMetrics() {
    if (_view case final view?) unawaited(_refresh(view));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<double?> _measure(String method) async {
    try {
      return await _systemBars.invokeMethod<double>(method);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> _refresh(FlutterView view) async {
    final measurement = ++_measurement;
    final ratio = view.devicePixelRatio;
    final size = view.physicalSize / ratio;
    final [statusBar, cutout] = await Future.wait([
      _measure('statusBarExtent'),
      _measure('topCutoutExtent'),
    ]);
    if (!mounted || measurement != _measurement) return;
    final previous = _measured;
    final sameWindow = previous?.size == size && previous?.ratio == ratio;
    final measured = (
      size: size,
      ratio: ratio,
      statusBar: statusBar ?? (sameWindow ? previous?.statusBar : null),
      cutout: cutout ?? (sameWindow ? previous?.cutout : null),
    );
    if (measured == _measured) return;
    setState(() => _measured = measured);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final snapshot = _measured;
    final measured =
        snapshot?.size == media.size &&
            snapshot?.ratio == media.devicePixelRatio
        ? snapshot
        : null;
    final extent = measured?.statusBar ?? 0.0;
    final top = math.max(media.padding.top, extent);
    // 頁首從狀態列的字下面量起；頁首的高度在沒有 context 的地方也要用到。
    AppGlass.statusBarSlack = AppGlass.statusBarSlackOf(top);
    return MediaQuery(
      data: media.copyWith(
        padding: media.padding.copyWith(top: top),
        viewPadding: media.viewPadding.copyWith(
          top: math.max(media.viewPadding.top, extent),
        ),
      ),
      child: _TopCutoutExtent(extent: measured?.cutout, child: widget.child),
    );
  }
}

class _TopCutoutExtent extends InheritedWidget {
  const _TopCutoutExtent({required this.extent, required super.child});

  final double? extent;

  @override
  bool updateShouldNotify(_TopCutoutExtent oldWidget) =>
      extent != oldWidget.extent;
}
