import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness_bar.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_entrance.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/features/reader/screen/frame_pieces.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/text/steady_text_style.dart';

/// 閱讀選單的擺放：上下選單貼齊
/// 畫面上下緣，亮度條夾在兩者之間、從左滑入。文字閱讀器與漫畫閱讀器共用。
///
/// [top]、[bottom] 自己帶進出場；亮度條的進出場與選單配色在這裡包上，
/// 比上下選單晚一點出發，三塊錯開。
///
/// 從選單切換日夜時，舊畫面還整張蓋著的那幾格一格換一塊的配色
/// （[ThemeWhenShown.batch]），不和頁面擠在點下去的那一格。
class ReaderMenuLayout extends StatelessWidget {
  const ReaderMenuLayout({
    super.key,
    required this.controlsVisible,
    required this.top,
    required this.bottom,
    this.brightness,
    required this.brightnessSide,
    this.built,
  });

  /// 上選單、下選單、下選單上方那排圓鈕、亮度條共四塊（[built]）。
  static const int pieces = 4;

  /// 下選單上方那排圓鈕是第幾塊；由下選單自己包 [FramePiece]。
  static const int buttonsPiece = 3;

  final ValueListenable<bool> controlsVisible;
  final Widget top;
  final Widget bottom;

  /// 亮度條；null 時不畫。
  final Widget? brightness;

  /// 亮度條離畫面左邊多遠。
  final double brightnessSide;

  /// 已經建到第幾塊（[FramePiece]）；null 時一起建。
  final ValueListenable<int>? built;

  @override
  Widget build(BuildContext context) => CustomMultiChildLayout(
    delegate: _MenuLayoutDelegate(brightnessSide: brightnessSide),
    children: [
      LayoutId(
        id: _MenuSlot.top,
        child: recoloured(1, FramePiece(index: 1, built: built, child: top)),
      ),
      LayoutId(
        id: _MenuSlot.bottom,
        child: recoloured(2, FramePiece(index: 2, built: built, child: bottom)),
      ),
      if (brightness case final control?)
        LayoutId(
          id: _MenuSlot.brightness,
          child: recoloured(
            lastBatch,
            FramePiece(
              index: pieces,
              built: built,
              child: ReaderMenuEntrance(
                visible: controlsVisible,
                edge: AxisDirection.left,
                // 滑出畫面的距離照它離左邊多遠。
                gap: brightnessSide,
                delay: AppMotion.readerMenuStagger,
                child: DerivedTheme(
                  derive: ReaderMenuStyle.menuThemeOf,
                  child: control,
                ),
              ),
            ),
          ),
        ),
    ],
  );

  /// 換配色時最後一批：亮度條，和下選單上方那排圓鈕（由下選單自己包
  /// [recoloured]）。兩塊都輕，下選單剩下的膠囊自己佔一格。
  static const int lastBatch = 3;

  /// 換配色時第 [batch] 批才換的一塊；沒指定顏色的字照外面的預設字樣，也要
  /// 跟著這一塊一起換。
  static Widget recoloured(int batch, Widget piece) =>
      ThemeWhenShown.batch(batch, child: SteadyTextStyle(child: piece));
}

enum _MenuSlot { top, bottom, brightness }

/// 上下選單貼齊畫面上下緣；亮度條離左邊 [brightnessSide]，撐滿兩者之間的
/// 空間、上下各留 [AppSpacing.xl]，在上下選單之間置中。空間不夠時亮度條
/// 自己不畫（[ReaderBrightnessBar.minHeight]）。
class _MenuLayoutDelegate extends MultiChildLayoutDelegate {
  _MenuLayoutDelegate({required this.brightnessSide});

  final double brightnessSide;

  @override
  void performLayout(Size size) {
    final loose = BoxConstraints.loose(size).copyWith(minWidth: size.width);
    final top = layoutChild(_MenuSlot.top, loose);
    positionChild(_MenuSlot.top, Offset.zero);
    final bottom = layoutChild(_MenuSlot.bottom, loose);
    positionChild(_MenuSlot.bottom, Offset(0, size.height - bottom.height));
    if (!hasChild(_MenuSlot.brightness)) return;
    final available =
        size.height - top.height - bottom.height - AppSpacing.xl * 2;
    layoutChild(
      _MenuSlot.brightness,
      BoxConstraints.tightFor(
        width: AppGlass.buttonSize,
        height: available < 0 ? 0 : available,
      ),
    );
    positionChild(
      _MenuSlot.brightness,
      Offset(brightnessSide, top.height + AppSpacing.xl),
    );
  }

  @override
  bool shouldRelayout(_MenuLayoutDelegate oldDelegate) =>
      oldDelegate.brightnessSide != brightnessSide;
}
