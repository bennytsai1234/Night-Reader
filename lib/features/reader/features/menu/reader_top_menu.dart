import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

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

/// 閱讀器上方選單：浮在頁首或狀態列下方的一列玻璃——兩側圓形玻璃按鈕，中間
/// 膠囊兩行字（書名、章名），右端是書源。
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

  /// 書名底下的章名照它的目前章。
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
          child: Row(
            // 膠囊跟著系統字級長高時圓鈕留在上緣：和失敗畫面的返回同一個
            // 位置（`ReaderFailureLayer`），換手時不跳。
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ReaderBackButton(onPressed: onBack),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: _titleCapsule(context, menuStyle)),
              const SizedBox(width: AppSpacing.sm),
              GlassIconButton(
                icon: actionIcon,
                tooltip: actionLabel,
                tint: menuStyle.glassTintOf(context),
                color: menuStyle.foreground,
                onPressed: onAction,
              ),
            ],
          ),
        ),
      ),
    );
  }

  static final TextStyle _nameStyle = AppTextStyles.uiMd.copyWith(
    fontWeight: FontWeight.w600,
  );
  static const TextStyle _chapterStyle = AppTextStyles.labelSm;

  /// 書名與章名之間。
  static const double _lineGap = 2;

  /// 膠囊裡書源最多佔多寬（扣掉左右內距的比例），書名與章名才不會被擠掉。
  static const double _originShare = 0.4;

  /// 膠囊一般和圓鈕一樣高；字放大到兩行放不下時往下長高。
  static double _capsuleHeightOf(BuildContext context) => math.max(
    AppGlass.buttonSize,
    AppTextStyles.lineHeightOf(context, _nameStyle) +
        _lineGap +
        AppTextStyles.lineHeightOf(context, _chapterStyle) +
        AppSpacing.xs * 2,
  );

  Widget _titleCapsule(BuildContext context, ReaderMenuStyle menuStyle) {
    return SizedBox(
      height: _capsuleHeightOf(context),
      child: GlassSurface(
        borderRadius: const BorderRadius.all(
          Radius.circular(AppGlass.buttonSize / 2),
        ),
        tint: menuStyle.glassTintOf(context),
        grouped: false,
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(width: AppSpacing.lg),
              Expanded(child: _titles(context, menuStyle)),
              if (originName.isEmpty)
                const SizedBox(width: AppSpacing.lg)
              else
                _origin(
                  context,
                  menuStyle,
                  maxWidth:
                      (constraints.maxWidth - AppSpacing.lg * 2) * _originShare,
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 書名在上、章名在下；沒有章名時書名自己置中。
  Widget _titles(BuildContext context, ReaderMenuStyle menuStyle) {
    final name = DragOverflowText(
      child: UiText(
        bookName,
        translate: false,
        maxLines: 1,
        style: _nameStyle.copyWith(color: menuStyle.foreground),
      ),
    );
    // 只有章名聽換章（捲動途中換章不重建選單）。
    return ListenableBuilder(
      listenable: navigation.currentTitleChanges,
      child: name,
      builder: (context, name) {
        final chapter = navigation.currentTitle.trim();
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            name!,
            if (chapter.isNotEmpty) ...[
              const SizedBox(height: _lineGap),
              DragOverflowText(
                child: UiText(
                  chapter,
                  translate: false,
                  maxLines: 1,
                  style: _chapterStyle.copyWith(
                    color: menuStyle.mutedForeground,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  /// 膠囊右端的書源小膠囊。點得到的範圍是整個右端：和膠囊一樣高，左右到
  /// 章名與膠囊的邊。
  Widget _origin(
    BuildContext context,
    ReaderMenuStyle menuStyle, {
    required double maxWidth,
  }) {
    final chip = Padding(
      padding: const EdgeInsets.only(left: AppSpacing.md, right: AppSpacing.lg),
      child: Center(
        widthFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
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
              // 放大後放不下的長名稱：收到最後一個完整的字，不把它切掉一截
              // （同 [GlassCapsule]）。
              wholeGlyphEdge: MediaQuery.textScalerOf(context).scale(1) > 1,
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
    );
    final onTap = onOpenOrigin;
    if (onTap == null) return chip;
    return Semantics(
      button: true,
      hint: context.ui('用瀏覽器開這一章'),
      child: PressScale(onTap: onTap, child: chip),
    );
  }
}
