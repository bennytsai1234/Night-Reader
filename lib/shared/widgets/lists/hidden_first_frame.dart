import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';

import 'later_row.dart';

/// 剛打開的頁面、底部面板第一格還看不到：頁面在 offstage 給 Hero 量位置，
/// 面板整個在畫面下緣之外。這一格只建一部分內容（[firstFrameHidden]），看得到
/// 的下一格補齊；全部擠在第一格，點下去會慢一拍才動。
///
/// 不是剛打開時掛上的（頁面已經在畫面上）一律當作看得到。
mixin HiddenFirstFrame<T extends StatefulWidget> on State<T> {
  bool? _hidden;

  /// 這一格讀者還看不到，內容可以先建一部分。
  bool get firstFrameHidden => _hidden!;

  /// 看得到的第一格補齊剩下的列時分幾格建（[LaterRow]）：頁面、面板這時
  /// 才滑進來一點點。
  final RowBatch openingRows = RowBatch(first: 3, perFrame: 3);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hidden != null) return;
    final sheet = context.findAncestorWidgetOfExactType<BottomSheet>();
    _hidden = sheet == null
        ? pageRouteOf(context)?.offstage ?? false
        : sheet.animationController?.value == 0;
    if (!firstFrameHidden) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      openingRows.begin();
      setState(() => _hidden = false);
    });
  }
}

/// 剛打開的頁面、面板裡的一塊：還看不到的第一格先不建，下一格才建
/// （[HiddenFirstFrame]）。只換這一塊，頁面其他部分不跟著重建。
class AfterHiddenFrame extends StatefulWidget {
  const AfterHiddenFrame({
    super.key,
    this.placeholder = const SizedBox.shrink(),
    required this.child,
  });

  /// 還沒建時佔的位置；[child] 出來時旁邊的東西會跟著移的話給它。
  final Widget placeholder;
  final Widget child;

  @override
  State<AfterHiddenFrame> createState() => _AfterHiddenFrameState();
}

class _AfterHiddenFrameState extends State<AfterHiddenFrame>
    with HiddenFirstFrame {
  @override
  Widget build(BuildContext context) =>
      firstFrameHidden ? widget.placeholder : widget.child;
}
