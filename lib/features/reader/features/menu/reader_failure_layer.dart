import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';

import 'reader_menu_style.dart';
import 'reader_top_menu.dart';

/// 書開不起來時蓋在紙上的那一層：中間是原因與動作（[child]），左上角是和
/// 閱讀選單頁首同一個位置、同一個樣子的返回鈕。文字與漫畫閱讀器共用。
///
/// 選單開著時（[menuShown]）整層淡掉讓位：返回由選單的那一顆接手，矮的畫面上
/// 原因與動作也不會被選單壓住一半。
class ReaderFailureLayer extends StatelessWidget {
  const ReaderFailureLayer({
    super.key,
    required this.onBack,
    required this.child,
    this.menuShown,
    this.horizontalInset = AppGrouped.margin,
    this.topInset,
  });

  final VoidCallback onBack;
  final Widget child;
  final ValueListenable<bool>? menuShown;

  /// 同 [ReaderTopMenu.horizontalInset]、[ReaderTopMenu.topInset]。
  final double horizontalInset;
  final double? topInset;

  @override
  Widget build(BuildContext context) {
    final top = topInset ?? ReaderTopMenu.defaultTopInset(context);
    // 跟著這一層淡入，不取樣背景（ADR 0022）。
    final back = DerivedTheme(
      derive: ReaderMenuStyle.menuThemeOf,
      child: ReaderBackButton(onPressed: onBack, blur: false),
    );
    final layer = Stack(
      fit: StackFit.expand,
      children: [
        // 讀屏先念左上角的返回，再念原因與動作。
        Positioned(top: top, left: horizontalInset, child: back),
        Positioned.fill(
          // 同其他頁：頁首下緣含淡出那一段（[AppGlass.headerBottomOf]）。
          top: top + AppGlass.buttonSize + AppGlass.headerFadeHeight,
          bottom: MediaQuery.paddingOf(context).bottom,
          child: DerivedTheme(
            derive: ReaderMenuStyle.paperThemeOf,
            child: child,
          ),
        ),
      ],
    );
    final menuShown = this.menuShown;
    if (menuShown == null) return layer;
    return ValueListenableBuilder<bool>(
      valueListenable: menuShown,
      child: layer,
      builder: (context, shown, layer) => IgnorePointer(
        ignoring: shown,
        child: AnimatedOpacity(
          opacity: shown ? 0 : 1,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : AppMotion.fade,
          curve: AppMotion.fadeCurve,
          child: layer,
        ),
      ),
    );
  }
}
