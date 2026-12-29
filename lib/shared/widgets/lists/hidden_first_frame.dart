import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';

/// 推入頁面的第一格還看不到：新頁在 offstage 給 Hero 量位置。這一格只建一部分
/// 內容（[firstFrameHidden]），下一格新頁就露出來了，要一次補齊；全部擠在第一格，
/// 點下去會慢一拍才動。
///
/// 底部面板、藏著的分頁這種之後幾格也還看不到內容的，用 `PacedRows` 分幾格建。
/// 不是剛推入時掛上的（頁面已經在畫面上）一律當作看得到。
mixin HiddenFirstFrame<T extends StatefulWidget> on State<T> {
  bool? _hidden;

  /// 這一格讀者還看不到，內容可以先建一部分。
  bool get firstFrameHidden => _hidden!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hidden != null) return;
    _hidden = pageRouteOf(context)?.offstage ?? false;
    if (!firstFrameHidden) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _hidden = false);
    });
  }
}
