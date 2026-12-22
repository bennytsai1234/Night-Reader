import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';

import 'reader_menu_style.dart';
import 'reader_top_menu.dart';

/// 書開不起來時蓋在紙上的那一層：中間是原因與動作（[child]），左上角是和
/// 閱讀選單頁首同一個位置、同一個樣子的返回鈕。文字與漫畫閱讀器共用。
///
/// 選單開著時（[menuShown]）返回由選單的那一顆接手，這一顆淡掉，不疊在一起。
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
    return Stack(
      fit: StackFit.expand,
      children: [
        // 讀屏先念左上角的返回，再念原因與動作。
        Positioned(
          top: top,
          left: horizontalInset,
          child: switch (menuShown) {
            final shown? => ValueListenableBuilder<bool>(
              valueListenable: shown,
              child: back,
              builder: (context, shown, back) => IgnorePointer(
                ignoring: shown,
                child: AnimatedOpacity(
                  opacity: shown ? 0 : 1,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : AppMotion.fade,
                  curve: AppMotion.fadeCurve,
                  child: back,
                ),
              ),
            ),
            null => back,
          },
        ),
        Positioned.fill(
          top: top + AppGlass.buttonSize,
          bottom: MediaQuery.paddingOf(context).bottom,
          child: DerivedTheme(
            derive: ReaderMenuStyle.paperThemeOf,
            child: child,
          ),
        ),
      ],
    );
  }
}
