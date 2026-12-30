import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import '../../theme/app_chrome.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import 'glass.dart';
import '../popups/popup_routes.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 情境選單的一個項目。
sealed class GlassMenuEntry<T> {
  const GlassMenuEntry();
}

class GlassMenuItem<T> extends GlassMenuEntry<T> {
  const GlassMenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.swatch,
    this.subtitle,
    this.destructive = false,
    this.checked,
    this.enabled = true,
    this.submenu = false,
    this.shortcuts,
    this.translate = true,
    this.toggle = false,
  }) : assert(!submenu || (icon == null && swatch == null)),
       assert(shortcuts == null || submenu),
       assert(!toggle || checked != null);

  final T value;
  final String label;

  /// [label]、[subtitle] 是分組名稱這類資料時給 false，不跟介面語言轉換
  /// （ADR 0066）。
  final bool translate;

  /// Telegram 把圖示放在右側。
  final IconData? icon;

  /// 放在圖示位置的色點（選顏色的選單），照選單裡當下的主題取色；與
  /// [icon] 擇一。
  final Color Function(BuildContext context)? swatch;
  final String? subtitle;
  final bool destructive;

  /// 切換類選項給 true 或 false，一般項目不給（null）。勾號接在字後面；
  /// 單選（不是 [toggle]）選中的那一項字同時加粗。
  final bool? checked;
  final bool enabled;

  /// 這一項是獨立的開關（可以和別項同時勾），不是單選裡的一個選項：讀屏
  /// 照核取方塊念，不當成單選群組。
  final bool toggle;

  /// 點了在同一處開出第二層：右側畫「›」，不另給圖示（使用者 2026-11-11
  /// 選的，會展開的一眼分得出來）。
  final bool submenu;

  /// 子選單標題下可直接點選的一排選項，與標題分開接收點擊。
  final Widget? shortcuts;
}

/// 群組之間的粗分隔。
class GlassMenuDivider<T> extends GlassMenuEntry<T> {
  const GlassMenuDivider();
}

/// 清單第 [index] 項（共 [count] 項）的「上移」「下移」，值是 `up`、`down`；
/// 已經在頭尾的那一個不能按。
List<GlassMenuItem<String>> moveMenuItems(int index, int count) => [
  GlassMenuItem(
    value: 'up',
    label: '上移',
    icon: Icons.arrow_upward_rounded,
    enabled: index > 0,
  ),
  GlassMenuItem(
    value: 'down',
    label: '下移',
    icon: Icons.arrow_downward_rounded,
    enabled: index < count - 1,
  ),
];

/// 從 [anchor]（全域座標）旁邊彈出玻璃選單，取代 [PopupMenuButton]。
Future<T?> showGlassMenu<T>({
  required BuildContext context,
  required Rect anchor,
  required List<GlassMenuEntry<T>> entries,
}) {
  final origin = PopupOrigin.of(context);
  return Navigator.of(origin.context, rootNavigator: true).push<T>(
    _GlassMenuRoute<T>(anchor: anchor, entries: entries, origin: origin),
  );
}

/// 在 [buttonContext] 那顆鈕的位置接著開出第二層（第一層那一項給
/// `submenu: true`），同一處換一個選單，不疊兩層。
Future<T?> showGlassSubmenu<T>(
  BuildContext buttonContext,
  List<GlassMenuEntry<T>> entries,
) => showGlassMenu<T>(
  context: buttonContext,
  anchor: menuAnchorOf(buttonContext),
  entries: entries,
);

/// 長按預覽選單：[preview] 從 [sourceRect] 浮起，旁邊列出動作
/// （Telegram 長按聊天的 context preview）。
Future<T?> showContextPreviewMenu<T>({
  required BuildContext context,
  required Rect sourceRect,
  required Widget preview,
  required List<GlassMenuEntry<T>> entries,
  BorderRadius previewRadius = AppRadius.cardLg,
  // 自訂排序時長按放開會接著開選單，拿起那一刻已經震過。
  bool alreadyLifted = false,
}) {
  if (!alreadyLifted) AppHaptics.lift();
  final origin = PopupOrigin.of(context);
  return Navigator.of(origin.context, rootNavigator: true).push<T>(
    _GlassMenuRoute<T>(
      anchor: sourceRect,
      entries: entries,
      // 選單從頁面外面打開，拿不到頁面給文字的預設樣式；沒有自己包一層的
      // 預覽，字會變成紅字黃底線。
      preview: Material(type: MaterialType.transparency, child: preview),
      previewRadius: previewRadius,
      origin: origin,
    ),
  );
}

/// 取得 widget 在螢幕上的範圍，供 [showGlassMenu] 當錨點。
Rect globalRectOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// 按鈕開選單時的錨點：平常是按鈕自己；按鈕在底部浮動工具列
/// （[FloatingGlassToolbar]）裡時，上下照整條工具列、靠哪一側就照工具列那一側
/// 的邊，選單才和看得到的那一塊隔一段、邊緣切齊，不照裡面沒畫出來的按鈕框算。
Rect menuAnchorOf(BuildContext buttonContext) {
  final button = globalRectOf(buttonContext);
  Rect? toolbar;
  buttonContext.visitAncestorElements((element) {
    if (element.widget is FloatingGlassToolbar) toolbar = globalRectOf(element);
    return toolbar == null;
  });
  final bar = toolbar;
  if (bar == null) return button;
  final onRight = button.center.dx > bar.center.dx;
  return Rect.fromLTRB(
    onRight ? button.left : bar.left,
    bar.top,
    onRight ? bar.right : button.right,
    bar.bottom,
  );
}

/// 圓形玻璃按鈕＋選單，取代 [PopupMenuButton]。
class GlassMenuButton<T> extends StatelessWidget {
  const GlassMenuButton({
    super.key,
    required this.entriesBuilder,
    required this.onSelected,
    this.icon = Icons.more_horiz_rounded,
    this.tooltip = '更多',
    this.child,
    this.enabled = true,
    this.color,
  });

  final List<GlassMenuEntry<T>> Function(BuildContext context) entriesBuilder;
  final ValueChanged<T> onSelected;
  final IconData icon;
  final String tooltip;

  /// 圖示顏色；例如選單裡有開著的篩選時用強調色。
  final Color? color;

  /// 覆寫按鈕外觀；為 null 時使用 [GlassIconButton]。
  final Widget? child;

  /// 停用時按鈕變淡、點擊不開選單。
  final bool enabled;

  Future<void> _open(BuildContext context) async {
    final value = await showGlassMenu<T>(
      context: context,
      anchor: menuAnchorOf(context),
      entries: entriesBuilder(context),
    );
    if (value != null) onSelected(value);
  }

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (buttonContext) {
        final onTap = enabled ? () => _open(buttonContext) : null;
        if (child != null) {
          return Semantics(
            button: true,
            enabled: enabled,
            label: UiLanguageText.convertNullable(context, tooltip),
            child: PressScale(
              onTap: onTap,
              // 停用時同 [GlassIconButton]（[AppDisabled]）。
              child: DisabledDim(disabled: !enabled, child: child!),
            ),
          );
        }
        return GlassIconButton(
          icon: icon,
          tooltip: tooltip,
          color: color,
          onPressed: onTap,
        );
      },
    );
  }
}

class _GlassMenuRoute<T> extends PopupRoute<T> {
  _GlassMenuRoute({
    required this.anchor,
    required this.entries,
    required PopupOrigin origin,
    this.preview,
    this.previewRadius = AppRadius.cardLg,
  }) : barrierLabel = UiLanguageText.convert(origin.context, '關閉選單'),
       _origin = origin,
       capturedThemes = InheritedTheme.capture(
         from: origin.context,
         to: Navigator.of(origin.context, rootNavigator: true).context,
       );

  final Rect anchor;
  final List<GlassMenuEntry<T>> entries;

  /// 打開處複製的主題（從 [DerivedTheme] 底下打開時是那一層外面的，
  /// [PopupOrigin]）。
  final CapturedThemes capturedThemes;
  final PopupOrigin _origin;
  final Widget? preview;
  final BorderRadius previewRadius;

  late final SnapshotController? _still = switch (pageRouteOf(
    _origin.context,
  )) {
    final route? when preview != null => pageStillOf(route),
    _ => null,
  };

  void _hold(AnimationStatus status) =>
      _still?.allowSnapshotting = status.isAnimating;

  @override
  TickerFuture didPush() {
    animation!.addStatusListener(_hold);
    _still?.allowSnapshotting = true;
    return super.didPush();
  }

  @override
  void dispose() {
    _still?.allowSnapshotting = false;
    super.dispose();
  }

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  final String barrierLabel;

  @override
  Duration get transitionDuration => AppMotion.menu;

  @override
  Duration get reverseTransitionDuration => AppMotion.glassMenuExit;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final overlay = _GlassMenuOverlay<T>(route: this, animation: animation);
    return capturedThemes.wrap(_origin.wrap(overlay));
  }
}

/// 選單放在錨點的上面或下面，隔著一段。那一側放不下、整張放得進螢幕時移到看得
/// 完的位置，蓋住錨點也可以；比螢幕還高、一定得捲的留在那一側，不蓋住錨點。
/// 一律照排好的高度判斷，字放大後標籤換行也算在內。
class _MenuPlacement extends SingleChildRenderObjectWidget {
  const _MenuPlacement({
    required this.left,
    required this.width,
    required this.minTop,
    required this.maxBottom,
    required this.above,
    required this.below,
    required this.opensBelow,
    required this.keepClear,
    required this.atLeast,
    required super.child,
  });

  final double left;
  final double width;

  /// 選單最高、最低能到哪裡（安全區與邊距以內）。
  final double minTop;
  final double maxBottom;

  /// 開在上面時的下緣、開在下面時的上緣。
  final double above;
  final double below;
  final bool opensBelow;

  /// 錨點是長按浮起的預覽：放得進螢幕也不蓋上去，放不下就捲。
  final bool keepClear;

  /// 選單至少這麼高（每一項都照最矮的算）。
  final double atLeast;

  @override
  _RenderMenuPlacement createRenderObject(BuildContext context) =>
      _RenderMenuPlacement(this);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMenuPlacement renderObject,
  ) => renderObject.spec = this;
}

class _RenderMenuPlacement extends RenderShiftedBox {
  _RenderMenuPlacement(this._spec) : super(null);

  /// 上次排版時整張放不進螢幕、要捲。
  bool _scrolls = false;
  double _side = 0;
  double _screen = 0;

  _MenuPlacement _spec;
  set spec(_MenuPlacement value) {
    _spec = value;
    markNeedsLayout();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    final child = this.child!;
    final spec = _spec;
    // 至少留一列的高度。
    Size fit(double height) {
      child.layout(
        BoxConstraints.tightFor(width: spec.width)
            .copyWith(maxHeight: math.max(height, AppGlass.menuRowHeight)),
        parentUsesSize: true,
      );
      return child.size;
    }

    final side = spec.opensBelow
        ? spec.maxBottom - spec.below
        : spec.above - spec.minTop;
    final screen = spec.maxBottom - spec.minTop;
    // 旋轉、分割畫面後可用的高度變了，重新判斷。
    if (side != _side || screen != _screen) _scrolls = false;
    _side = side;
    _screen = screen;
    // 上次就得捲的先只照那一側排：捲動時每一幀都會重排，先撐到整個螢幕高再
    // 縮回來，可捲的範圍跟著來回跳，放手後的慣性會被打斷。項目多到照最矮的
    // 算都放不進螢幕，也只排一次：不建那一側放不下的項目。
    double? height;
    if (spec.keepClear || _scrolls || spec.atLeast >= screen) {
      height = fit(side).height;
      _scrolls = height >= side;
    }
    if (!spec.keepClear && !_scrolls) {
      height = fit(screen).height;
      _scrolls = height >= screen;
      if (_scrolls) height = fit(side).height;
    }
    final top = spec.opensBelow ? spec.below : spec.above - height!;
    (child.parentData! as BoxParentData).offset = Offset(
      spec.left,
      spec.keepClear || _scrolls
          ? top
          : top.clamp(
              spec.minTop,
              math.max(spec.minTop, spec.maxBottom - height!),
            ),
    );
  }
}

class _GlassMenuOverlay<T> extends StatelessWidget {
  const _GlassMenuOverlay({required this.route, required this.animation});

  final _GlassMenuRoute<T> route;
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final media = MediaQuery.of(context);
    final screen = media.size;
    final safe = media.padding;
    const edge = AppGrouped.margin;
    final hasPreview = route.preview != null;

    final menuHeight = _estimateMenuHeight(route.entries);
    final maxMenuHeight = screen.height - safe.vertical - edge * 2;
    final clampedMenuHeight = math.min(menuHeight, maxMenuHeight);
    final menuWidth = math.min(AppGlass.menuWidth, screen.width - edge * 2);

    // 選單水平位置：靠錨點同側對齊。
    final anchor = route.anchor;
    final alignRight = anchor.center.dx > screen.width / 2;
    // 選單和可用寬高一樣大時，上下限理論上相等，但浮點誤差可能讓上限
    // 略小於下限，clamp 會丟例外；上限一律不小於下限。
    final double maxLeft = math.max(edge, screen.width - edge - menuWidth);
    final menuLeft = (alignRight ? anchor.right - menuWidth : anchor.left)
        .clamp(edge, maxLeft);

    // 估的高度只用來決定往哪邊開；放在哪裡照實際的高度（[_MenuPlacement]）。
    final spaceBelow = screen.height - safe.bottom - edge - anchor.bottom;
    final menuBelow =
        hasPreview ||
        spaceBelow >= clampedMenuHeight ||
        spaceBelow >= anchor.top - safe.top - edge;

    // 預覽：必要時往上推，讓預覽＋選單都放得下。
    Rect previewRect = anchor;
    if (hasPreview) {
      final needed = anchor.height + AppSpacing.md + clampedMenuHeight;
      final double top = anchor.top.clamp(
        safe.top + edge,
        math.max(safe.top + edge, screen.height - safe.bottom - edge - needed),
      );
      previewRect = Rect.fromLTWH(
        anchor.left,
        top,
        anchor.width,
        anchor.height,
      );
    }

    final curved = CurvedAnimation(
      parent: animation,
      curve: AppMotion.menuCurve,
      reverseCurve: AppMotion.exitReverseCurve,
    );
    final fade = CurvedAnimation(parent: animation, curve: AppMotion.fadeCurve);

    final menu = GlassSurface(
      borderRadius: AppRadius.cardXl,
      grouped: false,
      tint: chrome.popupTint(0.9),
      child: Material(
        type: MaterialType.transparency,
        child: _MenuList(
          // 往上開的選單從最後一項露出來，不分格建。
          reveal: menuBelow ? curved : null,
          rows: _buildEntries(context, chrome, menuWidth),
        ),
      ),
    );

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(context).pop(),
            child: hasPreview
                // 模糊強度與底色一起淡入，不包 FadeTransition：透明度不到 1
                // 時模糊取不到底下的畫面，最後一幀才突然糊上（ADR 0022）。
                ? AnimatedBuilder(
                    animation: fade,
                    builder: (context, _) => BackdropFilter(
                      filter: ImageFilter.blur(
                        sigmaX: 8 * fade.value,
                        sigmaY: 8 * fade.value,
                      ),
                      child: ColoredBox(
                        color: chrome.barrier.withValues(
                          alpha: chrome.barrier.a * fade.value,
                        ),
                      ),
                    ),
                  )
                : FadeTransition(
                    opacity: fade,
                    child: ColoredBox(color: chrome.menuBarrier),
                  ),
          ),
        ),
        if (hasPreview)
          AnimatedBuilder(
            animation: curved,
            builder: (context, child) {
              // 預覽只移位、不縮放，位置對齊整數實體像素：縮放或落在像素
              // 之間時，字每一幀都要重建貼圖（2026-11-05 手機上量到）。
              final rect = _snapToPixels(
                Rect.lerp(anchor, previewRect, curved.value)!,
                MediaQuery.devicePixelRatioOf(context),
              );
              // 陰影跟著浮起的進度長出、收回：濃淡、模糊與位移都從 0 開始，
              // 第一幀不會整塊冒出陰影，收起的最後一幀也不會突然消失。
              final lift = curved.value.clamp(0.0, 1.0);
              final shadow = AppChrome.liftShadowOf(context);
              return Positioned.fromRect(
                rect: rect,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: route.previewRadius,
                    boxShadow: [
                      BoxShadow(
                        color: shadow.withValues(alpha: shadow.a * lift),
                        blurRadius: 30 * lift,
                        offset: Offset(0, 10 * lift),
                      ),
                    ],
                  ),
                  child: child,
                ),
              );
            },
            child: ClipRRect(
              borderRadius: route.previewRadius,
              child: IgnorePointer(child: route.preview),
            ),
          ),
        Positioned.fill(
          child: _MenuPlacement(
            left: menuLeft,
            width: menuWidth,
            minTop: safe.top + edge,
            maxBottom: screen.height - safe.bottom - edge,
            above: anchor.top - AppSpacing.sm,
            below: hasPreview
                ? previewRect.bottom + AppSpacing.md
                : anchor.bottom + AppSpacing.sm,
            opensBelow: menuBelow,
            keepClear: hasPreview,
            atLeast: menuHeight,
            // 從靠錨點的那個角展開，不淡（ADR 0022）：選單是玻璃，淡入時模糊
            // 到最後一幀才突然糊上去。選單一開始就是最終大小，只有圓角的
            // 裁切框由小長大，字不縮放，不必每一幀重建字的貼圖。
            child: AnimatedBuilder(
              animation: curved,
              builder: (context, child) {
                final progress = curved.value.clamp(0.0, 1.0);
                final clipper = _MenuRevealClipper(
                  progress: progress,
                  alignment: Alignment(alignRight ? 1 : -1, menuBelow ? -1 : 1),
                  radius: AppRadius.cardXl.topLeft,
                );
                return ClipRRect(clipper: clipper, child: child);
              },
              child: menu,
            ),
          ),
        ),
      ],
    );
  }

  /// 「›」右側的空白比一般圖示多出的量。
  static const double _chevronShift = 5;

  static Rect _snapToPixels(Rect rect, double devicePixelRatio) {
    double snap(double v) =>
        (v * devicePixelRatio).roundToDouble() / devicePixelRatio;
    return Rect.fromLTWH(
      snap(rect.left),
      snap(rect.top),
      rect.width,
      rect.height,
    );
  }

  double _estimateMenuHeight(List<GlassMenuEntry<T>> entries) {
    var height = 0.0;
    for (final entry in entries) {
      switch (entry) {
        case GlassMenuDivider<T>():
          height += AppSpacing.sm;
        case GlassMenuItem<T>(:final subtitle, :final shortcuts):
          height += subtitle == null
              ? AppGlass.menuRowHeight
              : AppGrouped.rowTallMinHeight;
          if (shortcuts != null) height += AppGlass.menuShortcutHeight;
      }
    }
    return height;
  }

  /// 這一項的高度；字放大後可能折成更多行、算不準時是 null。
  double? _heightOf(
    GlassMenuItem<T> entry,
    TextScaler scaler,
    double menuWidth,
  ) {
    double lineOf(TextStyle style) => scaler.scale(style.fontSize!) * 1.25;
    // 扣掉勾號與右側圖示；一個字寧可算寬一點。
    final room =
        menuWidth -
        AppGrouped.rowPadding * 2 -
        (AppSpacing.sm + 18) -
        (AppSpacing.md + 20);
    final glyph = scaler.scale(AppTextStyles.bodyBase.fontSize!) * 1.5;
    final lines = entry.label.length * glyph <= room ? 1 : 2;
    final subtitle = entry.subtitle == null
        ? 0.0
        : lineOf(AppTextStyles.bodySm);
    final height = entry.subtitle == null
        ? AppGlass.menuRowHeight
        : AppGrouped.rowTallMinHeight;
    final text = lineOf(AppTextStyles.bodyBase) * lines + subtitle;
    return text <= height ? height : null;
  }

  List<_MenuRow> _buildEntries(
    BuildContext context,
    AppChrome chrome,
    double menuWidth,
  ) {
    final scaler = MediaQuery.textScalerOf(context);
    final scheme = Theme.of(context).colorScheme;
    final danger = Theme.of(context).brightness == Brightness.dark
        ? AppPalette.rustDark
        : AppPalette.rust;
    final rows = <_MenuRow>[];
    GlassMenuEntry<T>? previous;
    for (final entry in route.entries) {
      switch (entry) {
        case GlassMenuDivider<T>():
          rows.add((
            height: null,
            child: Container(
              height: AppSpacing.sm,
              color: chrome.popupSeparator.withValues(
                alpha: chrome.popupSeparator.a * 0.5,
              ),
            ),
          ));
        case GlassMenuItem<T>():
          if (previous is GlassMenuItem<T>) {
            rows.add((
              height: null,
              child: Container(
                height: AppGlass.hairline,
                color: chrome.popupSeparator,
              ),
            ));
          }
          // 不能用的項目一律中性灰，危險色不留（[AppDisabled]）。
          final color = entry.destructive && entry.enabled
              ? danger
              : scheme.onSurface;
          final chosen = entry.checked == true && !entry.toggle;
          final label = DragOverflowText(
            child: UiText(
              entry.label,
              translate: entry.translate,
              maxLines: 2,
              style: AppTextStyles.bodyBase.copyWith(
                height: 1.25,
                color: color,
                // 和捷徑列選中的那一個同一種粗。
                fontWeight: chosen ? FontWeight.w700 : null,
              ),
            ),
          );
          final title = entry.checked == true
              ? Row(
                  children: [
                    Flexible(child: label),
                    const SizedBox(width: AppSpacing.sm),
                    Icon(Icons.check_rounded, size: 18, color: color),
                  ],
                )
              : label;
          rows.add((
            height: _heightOf(entry, scaler, menuWidth),
            // 讀屏要知道哪一項已勾選（單選群組或獨立的開關）、哪一項停用；
            // 畫面上只靠勾號與透明度表示。沒有勾號的一般動作照按鈕念。
            child: Semantics(
              button: true,
              enabled: entry.enabled,
              checked: entry.checked,
              inMutuallyExclusiveGroup: entry.checked != null && !entry.toggle,
              child: PressInk(
                onTap: entry.enabled
                    ? () => Navigator.of(context).pop(entry.value)
                    : null,
                child: DisabledDim(
                  disabled: !entry.enabled,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: entry.subtitle == null
                          ? AppGlass.menuRowHeight
                          : AppGrouped.rowTallMinHeight,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppGrouped.rowPadding,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                title,
                                if (entry.subtitle != null)
                                  DragOverflowText(
                                    child: UiText(
                                      entry.subtitle!,
                                      translate: entry.translate,
                                      maxLines: 1,
                                      style: AppTextStyles.bodySm.copyWith(
                                        height: 1.25,
                                        color: chrome.sectionText,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (entry.submenu) ...[
                            const SizedBox(width: AppSpacing.md),
                            // 「›」在框裡比其他圖示內縮，往右挪到同一條線。
                            Transform.translate(
                              offset: const Offset(_chevronShift, 0),
                              child: Icon(
                                Icons.chevron_right_rounded,
                                size: 20,
                                color: color,
                              ),
                            ),
                          ] else if (entry.icon != null) ...[
                            const SizedBox(width: AppSpacing.md),
                            Icon(entry.icon, size: 20, color: color),
                          ] else if (entry.swatch != null) ...[
                            const SizedBox(width: AppSpacing.md),
                            SizedBox.square(
                              dimension: 20,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: entry.swatch!(context),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ));
          if (entry.shortcuts case final shortcuts?) {
            // 捷徑列平常就是這麼高，字放大到撐高時馬上建。
            final line =
                scaler.scale(AppTextStyles.bodyBase.fontSize!) * 1.25 +
                AppSpacing.sm;
            rows.add((
              height: line <= AppGlass.menuShortcutHeight
                  ? AppGlass.menuShortcutHeight
                  : null,
              child: shortcuts,
            ));
          }
      }
      previous = entry;
    }
    return rows;
  }
}

/// 選單展開時的裁切框：貼著 [alignment] 那個角，寬從四成、高從 0 長到
/// 整個選單，[progress] 為 1 時就是選單本身的圓角外框。
class _MenuRevealClipper extends CustomClipper<RRect> {
  const _MenuRevealClipper({
    required this.progress,
    required this.alignment,
    required this.radius,
  });

  final double progress;
  final Alignment alignment;
  final Radius radius;

  @override
  RRect getClip(Size size) {
    final width = size.width * (0.4 + 0.6 * progress);
    final height = size.height * progress;
    final rect = alignment.inscribe(Size(width, height), Offset.zero & size);
    final r = math.min(radius.x, math.min(width, height) / 2);
    return RRect.fromRectAndRadius(rect, Radius.circular(r));
  }

  /// 讀屏的範圍跟畫面上露出的一樣：還沒露出的列不能被巡覽到。
  @override
  Rect getApproximateClipRect(Size size) => getClip(size).outerRect;

  @override
  bool shouldReclip(_MenuRevealClipper old) =>
      old.progress != progress ||
      old.alignment != alignment ||
      old.radius != radius;
}

/// 選單的一列；[height] 是打開時還沒輪到、先佔的高度，null 是馬上建。
typedef _MenuRow = ({double? height, Widget child});

/// 選單的項目。打開的第一格還沒展開、什麼都看不到，工作全擠在那裡會慢一拍
/// 才跳出來：前三項先建，其餘由上往下兩格內補完（[RowBatch]，一格至少三項；
/// 一格 33 毫秒的慢手機開長選單，展開到之前也補得完）；長選單畫面外預留的也留到下一格。選單的大小第一格就定下。
class _MenuList extends StatefulWidget {
  const _MenuList({required this.reveal, required this.rows});

  /// 由上往下露出的進度；null 是往上開，不分格建。
  final Animation<double>? reveal;
  final List<_MenuRow> rows;

  @override
  State<_MenuList> createState() => _MenuListState();
}

class _MenuListState extends State<_MenuList> {
  bool _opened = false;
  RowBatch? _batch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _opened = true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_batch != null) return;
    final batch = _batch = RowBatch(first: 3, perFrame: 3, withinFrames: 2);
    final reveal = widget.reveal;
    if (reveal == null || MediaQuery.disableAnimationsOf(context)) return;
    _reveal = reveal..addListener(_showExposed);
    batch.begin();
  }

  Animation<double>? _reveal;

  /// 這一格會露到的項目當下建完，不等排到（[RowBatch.showExposed]）。
  void _showExposed() {
    final list = context.findRenderObject();
    if (list is! RenderBox || !list.hasSize) return;
    _batch!.showExposed(
      top: (row) => row.localToGlobal(Offset.zero, ancestor: list).dy,
      shown: list.size.height * _reveal!.value,
    );
  }

  @override
  void dispose() {
    _reveal?.removeListener(_showExposed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: EdgeInsets.zero,
    shrinkWrap: true,
    physics: const ReleaseFlingPhysics(parent: ClampingScrollPhysics()),
    scrollCacheExtent: _opened ? null : const ScrollCacheExtent.pixels(0),
    children: [
      for (final (:height, :child) in widget.rows)
        height == null
            ? child
            : LaterRow(batch: _batch!, height: height, child: child),
    ],
  );
}
