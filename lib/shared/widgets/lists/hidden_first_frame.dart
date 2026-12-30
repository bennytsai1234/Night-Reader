import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';

/// 剛打開的頁面、底部面板第一格還看不到：頁面在 offstage 給 Hero 量位置，
/// 面板整個在畫面下緣之外。這一格只建一部分內容（[firstFrameHidden]），看得到
/// 的下一格補齊；全部擠在第一格，點下去會慢一拍才動。
///
/// 頁面其實有兩格看不到：下一格換頁動畫還停在起點（整頁在畫面外或全透明，
/// `_Trip`）。補齊的東西多時，一部分再等一格（[untilShown]），看得到的那一格
/// 才建。系統關閉動畫時頁面下一格就在畫面上，只等一格；第一格卡得比整段動畫
/// 還久，下一格就已經播完時也是。
///
/// 不是剛打開時掛上的（頁面已經在畫面上）一律當作看得到。
mixin HiddenFirstFrame<T extends StatefulWidget> on State<T> {
  bool? _hidden;

  /// 等到看得到的那一格才補齊；平常下一格就補。
  bool get untilShown => false;

  /// 這一格讀者還看不到，內容可以先建一部分。
  bool get firstFrameHidden => _hidden!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hidden != null) return;
    final sheet = context.findAncestorWidgetOfExactType<BottomSheet>();
    _hidden = sheet == null
        ? pageRouteOf(context)?.offstage ?? false
        : sheet.animationController?.value == 0;
    if (!firstFrameHidden) return;
    final again =
        untilShown && sheet == null && !MediaQuery.disableAnimationsOf(context);
    _wait(again ? 2 : 1);
  }

  void _wait(int frames) => SchedulerBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !firstFrameHidden) return;
    if (frames == 1) return _show();
    // 換頁動畫這一格就播完的話，會在建之前通知。
    _route = pageRouteOf(context);
    _route?.animation?.addStatusListener(_onRouteStatus);
    SchedulerBinding.instance.ensureVisualUpdate();
    _wait(frames - 1);
  });

  /// 正在等它的換頁動畫。
  ModalRoute<Object?>? _route;

  void _onRouteStatus(AnimationStatus status) {
    // 在 offstage 時路由的動畫暫時是「已播完」。
    if (status.isCompleted && !_route!.offstage) _show();
  }

  void _show() {
    _route?.animation?.removeStatusListener(_onRouteStatus);
    _route = null;
    setState(() => _hidden = false);
  }

  @override
  void dispose() {
    _route?.animation?.removeStatusListener(_onRouteStatus);
    super.dispose();
  }
}

/// 剛打開的頁面、面板裡的一塊：還看不到的第一格先不建，下一格才建
/// （[HiddenFirstFrame]）。只換這一塊，頁面其他部分不跟著重建。
class AfterHiddenFrame extends StatefulWidget {
  const AfterHiddenFrame({
    super.key,
    this.placeholder = const SizedBox.shrink(),
    required this.child,
  }) : untilShown = false;

  /// 看得到的那一格才建，把前一格讓給別塊（[HiddenFirstFrame.untilShown]）。
  const AfterHiddenFrame.untilShown({
    super.key,
    this.placeholder = const SizedBox.shrink(),
    required this.child,
  }) : untilShown = true;

  final bool untilShown;

  /// 還沒建時佔的位置；[child] 出來時旁邊的東西會跟著移的話給它。
  final Widget placeholder;
  final Widget child;

  @override
  State<AfterHiddenFrame> createState() => _AfterHiddenFrameState();
}

class _AfterHiddenFrameState extends State<AfterHiddenFrame>
    with HiddenFirstFrame {
  @override
  bool get untilShown => widget.untilShown;

  @override
  Widget build(BuildContext context) =>
      firstFrameHidden ? widget.placeholder : widget.child;
}
