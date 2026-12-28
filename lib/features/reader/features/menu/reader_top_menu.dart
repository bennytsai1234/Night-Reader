import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';

import 'reader_bottom_menu.dart' show ReaderChapterNavigationState;
import 'reader_menu_entrance.dart';
import 'reader_menu_style.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 閱讀器左上角的返回：上方選單與失敗畫面（`ReaderFailureLayer`）同一顆。
class ReaderBackButton extends StatelessWidget {
  const ReaderBackButton({
    super.key,
    required this.onPressed,
    this.blur = true,
  });

  final VoidCallback onPressed;

  /// 見 [GlassIconButton.blur]。
  final bool blur;

  @override
  Widget build(BuildContext context) {
    final style = ReaderMenuStyle.of(context);
    return GlassIconButton(
      icon: Icons.arrow_back_ios_new_rounded,
      iconSize: 20,
      tooltip: '返回',
      tint: style.glassTintOf(context),
      color: style.foreground,
      blur: blur,
      onPressed: onPressed,
    );
  }
}

/// 閱讀器上方選單：浮在頁首或狀態列下方的玻璃列——兩側圓形玻璃按鈕、中間書名膠囊，
/// 開啟「標題附加資訊」時下方再浮一張章節資訊卡。
class ReaderTopMenu extends StatelessWidget {
  const ReaderTopMenu({
    super.key,
    required this.controlsVisible,
    required this.bookName,
    required this.navigation,
    required this.originName,
    required this.onBack,
    required this.onAction,
    this.actionIcon = Icons.more_horiz_rounded,
    this.actionLabel = '更多',
    this.onOpenOrigin,
    this.horizontalInset = AppGrouped.margin,
    this.topInset,
  });

  /// 左右離畫面邊的距離；正文欄照每行字數收窄時對齊正文的左右邊。
  final double horizontalInset;

  /// 螢幕頂端到按鈕上緣的距離，未指定時沿用系統狀態列下方的間距。
  final double? topInset;

  /// 選單開著；只有滑動那一層聽它（見 [ReaderMenuEntrance]）。
  final ValueListenable<bool> controlsVisible;
  final String bookName;

  /// 章節卡的章名照它的目前章。
  final ReaderChapterNavigationState navigation;
  final String originName;
  final VoidCallback onBack;

  /// 小說直接加書籤，漫畫保留「更多」。
  final VoidCallback? onAction;
  final IconData actionIcon;
  final String actionLabel;

  /// 點書源膠囊：用瀏覽器開這一章的網頁；null（本地書）時膠囊不能點。
  final VoidCallback? onOpenOrigin;

  /// 沒有指定 [topInset] 時按鈕上緣離螢幕頂端多遠。
  static double defaultTopInset(BuildContext context) =>
      MediaQuery.paddingOf(context).top + AppSpacing.xs;

  @override
  Widget build(BuildContext context) {
    final menuStyle = ReaderMenuStyle.of(context);
    return ReaderMenuEntrance(
      visible: controlsVisible,
      edge: AxisDirection.up,
      // 玻璃元件的亮邊與陰影取自選單配色推導的主題，而非 App 主題。
      child: DerivedTheme(
        derive: ReaderMenuStyle.menuThemeOf,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalInset,
            topInset ?? defaultTopInset(context),
            horizontalInset,
            0,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildAppBar(context, menuStyle),
              const SizedBox(height: AppSpacing.sm),
              _buildAdditionInfo(context, menuStyle),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAppBar(BuildContext context, ReaderMenuStyle menuStyle) {
    final tint = menuStyle.glassTintOf(context);
    return Row(
      children: [
        ReaderBackButton(onPressed: onBack),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: SizedBox(
            height: AppGlass.buttonSize,
            child: GlassSurface(
              borderRadius: AppRadius.pillShape,
              tint: tint,
              grouped: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: Center(
                  child: DragOverflowText(
                    child: UiText(
                      bookName,
                      translate: false,
                      style:
                          AppTextStyles.fitLine(
                            context,
                            AppTextStyles.titleSm,
                            height: AppGlass.buttonSize,
                          ).copyWith(
                            fontWeight: FontWeight.w600,
                            color: menuStyle.foreground,
                          ),
                      maxLines: 1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        GlassIconButton(
          icon: actionIcon,
          tooltip: actionLabel,
          tint: tint,
          color: menuStyle.foreground,
          onPressed: onAction,
        ),
      ],
    );
  }

  Widget _buildAdditionInfo(BuildContext context, ReaderMenuStyle menuStyle) {
    // 卡片只有 35 高、書源膠囊更矮：卡片上緣補到 44 的點擊範圍，卡片裡
    // 上下的內距（[_additionPadding]）也算膠囊的。
    return HitSlop.toMinSize(
      const Size(0, AppGlass.buttonSize),
      child: _additionCard(context, menuStyle),
    );
  }

  static const EdgeInsets _additionPadding = EdgeInsets.symmetric(
    horizontal: AppSpacing.lg,
    vertical: AppSpacing.md,
  );

  Widget _additionCard(BuildContext context, ReaderMenuStyle menuStyle) {
    return GlassSurface(
      borderRadius: AppRadius.cardXl,
      tint: menuStyle.glassTintOf(context),
      grouped: false,
      child: Padding(
        padding: _additionPadding,
        child: HitSlop(
          inflate: EdgeInsets.symmetric(
            vertical: _additionPadding.vertical / 2,
          ),
          child: Row(
            children: [
              Expanded(
                // 只有章名聽換章（捲動途中換章不重建選單）。
                child: ListenableBuilder(
                  listenable: navigation.currentTitleChanges,
                  builder: (context, _) => DragOverflowText(
                    child: UiText(
                      navigation.currentTitle,
                      translate: false,
                      style: AppTextStyles.labelSm.copyWith(
                        color: menuStyle.foreground,
                      ),
                      maxLines: 1,
                    ),
                  ),
                ),
              ),
              if (originName.isNotEmpty) ...[
                const SizedBox(width: AppSpacing.md),
                // 書源名稱可能很長；膠囊限寬（360 寬的畫面約四成），章節名稱
                // 才不會被擠掉。字放大時跟著放寬，最多不到一半。
                // 字放大後膠囊比旁邊的章名矮，差的那一截也算點到膠囊。
                HitSlop.toMinSize(
                  const Size(0, AppGlass.buttonSize),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(
                        140,
                        math.min(
                          140 * MediaQuery.textScalerOf(context).scale(1),
                          MediaQuery.widthOf(context) * 0.45,
                        ),
                      ),
                    ),
                    child: _originTap(
                      context,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                          vertical: AppSpacing.xs / 2,
                        ),
                        decoration: BoxDecoration(
                          color: menuStyle.accentMuted,
                          borderRadius: AppRadius.pillShape,
                        ),
                        child: DragOverflowText(
                          // 放寬後仍放不下的長名稱：收到最後一個完整的字，
                          // 不把它切掉一截（同 [GlassCapsule]）。
                          wholeGlyphEdge:
                              MediaQuery.textScalerOf(context).scale(1) > 1,
                          child: UiText(
                            originName,
                            translate: false,
                            maxLines: 1,
                            style: AppTextStyles.micro.copyWith(
                              color: menuStyle.foreground,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _originTap(BuildContext context, {required Widget child}) {
    final onTap = onOpenOrigin;
    if (onTap == null) return child;
    return Semantics(
      button: true,
      hint: context.ui('用瀏覽器開這一章'),
      child: PressScale(onTap: onTap, child: child),
    );
  }
}
