import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 書籍詳情底部的浮動玻璃膠囊：「開始閱讀／繼續閱讀」，有聲書是「開始
/// 收聽／繼續收聽」。目錄捲到哪都按得到。底色照閱讀選單：閱讀選單的
/// 色調，淺色比頁面暗、深色比頁面亮（[AppLayers.readerMenuGap]），和底下的
/// 卡片分得開；字與圖示用強調色的色調，和底色至少差
/// [AppLayers.minTextGap]（同閱讀選單上的字，[capsuleForeground]）。
/// 牛皮、紙墨淺色改用共用的定色（[FixedMenuColors]）：胡桃棕填滿、象牙白字，
/// 不跟強調色。
///
/// 放在 [Scaffold.bottomNavigationBar] 並搭配 `extendBody: true`：位置照
/// 浮動分頁列（[FloatingTabBar.slotOf]：左右和卡片切齊、避開底部系統區），
/// 清單底部讓出的 `MediaQuery.paddingOf(context).bottom` 就包含它的高度，
/// 浮動提示也會停在它上方。
class BookReadCapsule extends StatelessWidget {
  const BookReadCapsule({
    super.key,
    required this.started,
    this.listen = false,
    required this.visible,
    required this.onPressed,
  });

  /// 和分頁列分開：分頁列 2026-11-19 降到 52 高，這顆膠囊維持原本的 56。
  static const double height = 56;

  /// 讀過的書顯示「繼續閱讀」。
  final bool started;

  /// 有聲書：說「收聽」。
  final bool listen;

  /// 載入完成才從底部滑上來；隱藏時仍佔著位置，清單底部不會跟著跳動。
  final bool visible;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fixed = StylePalette.of(context).fixedMenu;
    final tint =
        fixed?.capsuleFill ??
        capsuleTint(
          AppChrome.of(context),
          StylePalette.of(context),
          theme.brightness,
        );
    final primary =
        fixed?.capsuleText ??
        capsuleForeground(theme.colorScheme.primary, tint, theme.brightness);
    final slot = FloatingTabBar.slotOf(context);
    final verb = listen ? '收聽' : '閱讀';
    final label = started ? '繼續$verb' : '開始$verb';
    return Padding(
      padding: slot,
      // 跟分頁列一樣從畫面外滑上來，不淡（ADR 0022）。
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: visible ? 1 : 0),
        duration: AppMotion.menu,
        curve: visible ? AppMotion.menuCurve : AppMotion.exitCurve,
        builder: (context, shown, child) => GlassSlide(
          shown: shown,
          edge: AxisDirection.down,
          gap: slot.bottom,
          child: child!,
        ),
        child: IgnorePointer(
          ignoring: !visible,
          child: Center(
            heightFactor: 1,
            child: Semantics(
              button: true,
              label: context.ui(label),
              excludeSemantics: true,
              // 排除子語意也排除了 PressScale 的點擊：讀屏的點擊接在這裡。
              onTap: onPressed,
              child: PressScale(
                scale: 0.97,
                onTap: onPressed,
                child: SizedBox(
                  height: height,
                  child: GlassSurface(
                    borderRadius: AppRadius.pillShape,
                    tint: tint,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.menu_book_rounded, size: 22, color: primary),
                        const SizedBox(width: AppSpacing.sm),
                        UiText(
                          label,
                          style: AppTextStyles.uiMd.copyWith(
                            fontWeight: FontWeight.w600,
                            color: primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 膠囊的底色：閱讀選單的色調（[StylePalette.readerMenu]），明度是頁面
  /// 加減 [AppLayers.readerMenuGap]，乘上「對比」設定的倍數（從頁面到卡片的
  /// 實際差距算回來）。
  static Color capsuleTint(
    AppChrome chrome,
    StylePalette palette,
    Brightness brightness,
  ) {
    final page = AppLayers.lightness(chrome.groupedBackground);
    final card = AppLayers.lightness(chrome.groupedSurface);
    final contrast = (card - page).abs() / AppLayers.cardGap(brightness);
    final gap = AppLayers.readerMenuGap(brightness) * contrast;
    return AppLayers.withLightness(
      palette.readerMenu,
      brightness == Brightness.dark ? page + gap : page - gap,
    );
  }

  /// 膠囊的字與圖示：強調色 [accent]，和底色 [tint] 的明度差不到
  /// [AppLayers.minTextGap] 時，色調不變、淺色往暗推、深色往亮推到這個差距
  /// （閱讀選單上的字的規則）。淺色的強調色多半和膠囊一樣是中間調，不推就
  /// 糊在一起。
  static Color capsuleForeground(
    Color accent,
    Color tint,
    Brightness brightness,
  ) {
    final base = AppLayers.lightness(tint);
    final l = AppLayers.lightness(accent);
    if (brightness == Brightness.dark) {
      final floor = base + AppLayers.minTextGap;
      return l >= floor ? accent : AppLayers.withLightness(accent, floor);
    }
    final ceiling = base - AppLayers.minTextGap;
    return l <= ceiling ? accent : AppLayers.withLightness(accent, ceiling);
  }
}
