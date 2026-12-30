import 'package:flutter/material.dart';

import '../../theme/app_tokens.dart';
import '../hit_slop.dart';
import 'grouped_row.dart';

/// 列尾的內容互換：兩者交叉淡換，佔的寬度跟著同一段時間與曲線連續變化。
/// 原本 [AnimatedSwitcher] 淡換期間佔兩者中較寬的那個，淡完那一幀才縮成新的
/// 寬度，文字區（例如長網址的「…」）會跳一下。
class TrailingSwap extends StatelessWidget {
  const TrailingSwap({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return _reach(child);
    // 淡出中的那個比新寬度寬時往左伸出，只在左右方向裁掉，不蓋到文字；
    // 上下照原樣（開關比列尾的空位高也不裁）。
    return _reach(
      ClipRect(
        clipper: const _HorizontalClipper(),
        child: AnimatedSize(
          duration: AppMotion.fade,
          curve: AppMotion.fadeCurve,
          alignment: Alignment.centerRight,
          clipBehavior: Clip.none,
          child: AnimatedSwitcher(
            duration: AppMotion.fade,
            switchInCurve: AppMotion.fadeCurve,
            switchOutCurve: AppMotion.fadeCurve,
            layoutBuilder: fadeLayers,
            child: child,
          ),
        ),
      ),
    );
  }

  /// 列尾的開關、排序把手比一列矮：上下補到 44 的點擊範圍，列的高度接得住。
  static Widget _reach(Widget child) =>
      HitSlop.toMinSize(const Size(0, AppGlass.buttonSize), child: child);

  /// 開關（[GroupedSwitch]，40 寬）左右各補到 44 的點擊範圍時，右邊那一截在
  /// 列尾外面。
  static const double _rowEndSlop =
      (AppGlass.buttonSize - GroupedSwitch.trackWidth) / 2;

  /// 包住列尾放 [TrailingSwap] 的那一排（[Row]）：點在這一排右緣外面一點
  /// （列的右內距裡）等於點在右緣，貼著右緣的開關左右都補到 44。[HitSlop]
  /// 收不到上層範圍外的點擊，這一截要由整排接；整列可點時，旁邊沒有開關的
  /// 地方照舊是整列的點擊。
  /// 一排只有一兩行小字、不到 44 高時，上下不足的也由整排接。
  static Widget rowEnd({required Widget child}) => HitSlop(
    minSize: const Size(0, AppGlass.buttonSize),
    inflate: const EdgeInsets.only(right: _rowEndSlop),
    child: child,
  );

  /// 大小只取新的那個（寬度變了由外層 [AnimatedSize] 從舊寬度接續）；淡出中的
  /// 靠右對齊疊在上面，不撐大版面。新舊包同一種外層、用同一個 key：開始淡出
  /// 的那一格沿用原本那個，不重建一份。
  static Widget fadeLayers(Widget? current, List<Widget> previous) => Stack(
    alignment: Alignment.centerRight,
    clipBehavior: Clip.none,
    children: [
      for (final child in previous)
        Positioned(key: child.key, right: 0, child: child),
      if (current != null) Positioned(key: current.key, child: current),
    ],
  );
}

class _HorizontalClipper extends CustomClipper<Rect> {
  const _HorizontalClipper();

  /// 淡出中的那個以新的那個的中線為準上下置中，最高是排序把手的
  /// 點擊範圍，上下各留這麼多就不會被裁到。
  static const double _overhang = AppGlass.buttonSize;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, -_overhang, size.width, size.height + _overhang);

  @override
  bool shouldReclip(_HorizontalClipper oldClipper) => false;
}
