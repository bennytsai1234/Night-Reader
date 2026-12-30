import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/network/device_network.dart';
import 'package:night_reader/core/network/offline_failures.dart';

/// 手機沒有網路時失敗畫面的標題與說明，文字、漫畫閱讀器與有聲書共用。
const String offlineTitle = '手機沒有網路';
const String offlineHint = '連上後會自動重試';

/// 只有一句話的地方（換章分隔、提示）。
const String offlineNotice = '$offlineTitle，$offlineHint';

/// 包住一處失敗的畫面：是手機沒有網路造成的就讓 [builder] 這樣說明，網路
/// 回來後替讀者重試一次（[onRetry]，和按「重試」走同一條路）。
///
/// 只重試讀者正在看的：App 看得見（分割畫面沒有焦點也算）、上面沒有蓋著別的
/// 頁面或面板、這一塊在畫面上，網路也穩了 [settle]。少一樣就等到齊了再試；
/// 這個元件拆掉（離開、跳到別章）就不試。
class OfflineRetry extends StatefulWidget {
  const OfflineRetry({
    super.key,
    required this.failures,
    required this.place,
    required this.onRetry,
    required this.builder,
  });

  /// 沒有給時一律照一般失敗。
  final OfflineFailures? failures;

  /// 哪一處失敗；現在沒有失敗時是 null。
  final Object? place;
  final VoidCallback onRetry;
  final Widget Function(BuildContext context, bool offline) builder;

  /// 剛連上時常常還不能用、或馬上又斷：連著這麼久才用掉那一次重試。
  static const Duration settle = Duration(seconds: 1);

  @override
  State<OfflineRetry> createState() => _OfflineRetryState();
}

class _OfflineRetryState extends State<OfflineRetry> {
  late final AppLifecycleListener _lifecycle;
  ScrollPosition? _position;
  Timer? _settling;
  bool _checkQueued = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _check());
    _listen(widget.failures);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screen = Offset.zero & MediaQuery.sizeOf(context);
    final position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _position)) {
      _position?.removeListener(_check);
      _position = position?..addListener(_check);
    }
    _checkAfterFrame();
  }

  @override
  void didUpdateWidget(OfflineRetry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.failures, widget.failures)) {
      _unlisten(oldWidget.failures);
      _listen(widget.failures);
    }
    _checkAfterFrame();
  }

  @override
  void dispose() {
    _settling?.cancel();
    _position?.removeListener(_check);
    _unlisten(widget.failures);
    _lifecycle.dispose();
    super.dispose();
  }

  void _listen(OfflineFailures? failures) {
    failures?.addListener(_onFailures);
    failures?.network.addListener(_check);
  }

  void _unlisten(OfflineFailures? failures) {
    failures?.removeListener(_onFailures);
    failures?.network.removeListener(_check);
  }

  void _onFailures() {
    if (!mounted) return;
    setState(() {});
    _checkAfterFrame();
  }

  /// 在不在畫面上要排好版才知道。
  void _checkAfterFrame() {
    if (_checkQueued) return;
    _checkQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkQueued = false;
      _check();
    });
  }

  void _check() {
    if (!mounted || !_ready()) {
      _settling?.cancel();
      _settling = null;
      return;
    }
    _settling ??= Timer(OfflineRetry.settle, () {
      _settling = null;
      if (!mounted || !_ready()) return;
      widget.failures!.retrying(widget.place!);
      widget.onRetry();
    });
  }

  bool _routeCurrent = true;
  Rect _screen = Rect.zero;

  bool _ready() {
    final failures = widget.failures;
    return failures != null &&
        failures.isWaiting(widget.place) &&
        failures.network.state == DeviceNetworkState.online &&
        _routeCurrent &&
        _appVisible &&
        _onScreen;
  }

  static bool get _appVisible =>
      switch (WidgetsBinding.instance.lifecycleState) {
        null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
        AppLifecycleState.hidden ||
        AppLifecycleState.paused ||
        AppLifecycleState.detached => false,
      };

  /// 條漫在畫面上下多建了一段：那裡的還沒有人在看。
  bool get _onScreen {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    ).overlaps(_screen);
  }

  void _onRouteCurrent(bool current) {
    _routeCurrent = current;
    _checkAfterFrame();
  }

  @override
  Widget build(BuildContext context) => _RouteWatch(
    onChanged: _onRouteCurrent,
    child: widget.builder(
      context,
      widget.failures?.isOffline(widget.place) ?? false,
    ),
  );
}

/// 上面蓋上或收起別的頁面、面板時通知 [onChanged]。只有這一層跟著重建，
/// [child] 不動：開關面板的動畫不必連底下整頁一起重排。
class _RouteWatch extends StatefulWidget {
  const _RouteWatch({required this.onChanged, required this.child});

  final ValueChanged<bool> onChanged;
  final Widget child;

  @override
  State<_RouteWatch> createState() => _RouteWatchState();
}

class _RouteWatchState extends State<_RouteWatch> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.onChanged(ModalRoute.of(context)?.isCurrent ?? true);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
