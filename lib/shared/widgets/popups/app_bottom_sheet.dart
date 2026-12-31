import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/paced_rows.dart';
import 'package:night_reader/shared/widgets/popups/discard_changes_scope.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

/// Telegram 式底部面板：分組底色、拖曳把手、置中標題與右側圓形關閉鈕，
/// 下方為可捲動內容。
class AppBottomSheet extends StatelessWidget {
  final String title;
  final bool translateTitle;

  /// 面板的內容。左右外距由面板留（[GroupedMarginScope]），分組卡片直接放、
  /// 不另外給外距。
  final List<Widget> children;

  /// 自己捲動的內容（上百列的清單），取代 [children]；左右外距自己留。
  final Widget? scrollableContent;

  /// 滑入時內容先畫骨架，滑到位才在骨架底下逐列建立、再換成內容
  /// （[GroupedSheetContent]，ADR 0029）。骨架照分組卡片的樣子畫，只放
  /// 分組卡片的面板才開。
  ///
  /// 剛打開時先用 [scrollableContent] 頂著、之後才換成 [children] 的，換上時
  /// 滑入已經播完也照樣先畫骨架；面板開著途中才掛上的整個面板直接畫內容。
  final bool skeletonEntrance;

  /// 自訂左側的取消或返回，取代預設關閉鈕。
  final Widget? leading;

  /// 頁首右邊的動作。有它時預設關閉鈕移到左邊。
  final Widget? trailing;

  /// 有確認動作的表單才傳入。改回開啟時的值就不再詢問，儲存中暫停離開。
  final bool? dirty;
  final bool saving;

  /// 底欄最大高度佔螢幕高度的比例；需要同時看到正文的面板使用較小值。
  final double maxHeightFactor;

  const AppBottomSheet({
    super.key,
    required this.title,
    this.translateTitle = true,
    required this.children,
    this.scrollableContent,
    this.skeletonEntrance = false,
    this.leading,
    this.trailing,
    this.maxHeightFactor = 0.9,
    this.dirty,
    this.saving = false,
  });

  /// 內容左右對齊分組卡片的外距；第一張卡接在頁首列下面，最後一張卡到
  /// 面板底部和卡與卡之間一樣（[AppGrouped.sectionGap]）。
  static const EdgeInsets _contentPadding = EdgeInsets.fromLTRB(
    AppGrouped.margin,
    0,
    AppGrouped.margin,
    AppGrouped.sectionGap,
  );

  /// 自己排版的面板（換源、換封面）固定的頁首資訊放不放得下：放不下時和
  /// 結果一起捲，只留輸入框。
  ///
  /// 矮的畫面（手機橫拿）不論鍵盤開沒開都算，拖結果收起鍵盤時版面不會在
  /// 手指下換掉；直拿只有面板的高度不到 [needed]（固定部分加一點結果）時
  /// 才算。[maxHeightFactor] 是面板最高佔螢幕的比例。
  static bool isCompact(
    MediaQueryData media, {
    double needed = 320,
    double maxHeightFactor = 1,
  }) =>
      media.size.height < 480 ||
      math.min(
            media.size.height * maxHeightFactor,
            media.size.height - media.viewInsets.bottom,
          ) <
          needed;

  /// 放不下的面板最高到哪裡：鍵盤上方、狀態列下面，輸入框才不會被系統列
  /// 蓋住。面板路由把上方的系統區從 [MediaQuery] 拿掉了，直接問畫面。剛轉成
  /// 橫拿的那一格鍵盤還是直拿的高度，可能比整個畫面剩下的還高，最低是 0。
  static double compactMaxHeight(BuildContext context) {
    final media = MediaQuery.of(context);
    final view = View.of(context);
    return math.max(
      0,
      media.size.height -
          media.viewInsets.bottom -
          view.viewPadding.top / view.devicePixelRatio,
    );
  }

  /// 沒給寬度限制時面板最寬多少（Material 3 的預設），置中。
  static const double _defaultMaxWidth = 640;

  /// 從 [context] 打開的面板裡，卡片會有多寬：還沒打開就先量內容時用。只是
  /// 先量，和實際不同時打開那一刻照實際的寬度重量。
  static double contentWidthOf(BuildContext context) {
    final sheet =
        SheetWidth._of(context) ??
        const BoxConstraints(maxWidth: _defaultMaxWidth);
    return sheet.constrainWidth(MediaQuery.sizeOf(context).width) -
        MediaQuery.paddingOf(context).horizontal -
        _contentPadding.horizontal;
  }

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final maxHeight =
        (MediaQuery.sizeOf(context).height - keyboard) * maxHeightFactor;
    final body = _WhenOpened(
      builder: (context, opening) => _buildBody(chrome, maxHeight, opening),
    );
    if (dirty == null) return body;
    return DiscardChangesScope(dirty: dirty!, blocked: saving, child: body);
  }

  Widget _buildBody(AppChrome chrome, double maxHeight, bool opening) {
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 把手與標題列固定不捲動。
            SheetHeader(
              title: title,
              translateTitle: translateTitle,
              leading: leading,
              trailing: trailing,
            ),

            // 可捲動的內容區域
            Flexible(
              // 內容緊接在頁首列下面：第一排不到 44 高的控件，往頁首鈕底下
              // 的空白補。
              child: HitSlop(
                inflate: const EdgeInsets.only(
                  top: (AppGlass.sheetHeaderHeight - AppGlass.buttonSize) / 2,
                ),
                child:
                    scrollableContent ??
                    GroupedMarginScope(
                      child: skeletonEntrance
                          ? GroupedSheetContent(
                              padding: _contentPadding,
                              background: chrome.groupedBackground,
                              entrance: opening,
                              children: children,
                            )
                          : PacedRows(
                              builder: (context, pace) => SingleChildScrollView(
                                padding: _contentPadding,
                                child: LayoutBuilder(
                                  builder: (context, constraints) => Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: pace.items(
                                      context,
                                      GroupedListView.itemsOf(children),
                                      constraints.maxWidth,
                                      maxHeight: maxHeight,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 靜態便捷方法：顯示標準底欄
  static Future<T?> show<T>({
    required BuildContext context,
    required String title,
    required List<Widget> children,
    Widget? trailing,
  }) {
    return showCustom<T>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) =>
          AppBottomSheet(title: title, trailing: trailing, children: children),
    );
  }

  /// 顯示需要自訂內容與狀態管理的底部工作表，同時統一外層底色、形狀與裁切。
  ///
  /// 未指定 [backgroundColor] 時使用分組清單底色，讓面板內的分組卡片浮在
  /// 底色之上。底色與遮罩照當下的主題畫，面板開著時系統切換深淺也
  /// 跟著換；指定 [backgroundColor] 的面板在裡面自己照主題畫底色。
  ///
  /// [noticeTheme]：面板自己算一層主題（閱讀選單配色）時給，浮在面板上的
  /// 底部提示照它的底色分層；不給時照打開處那一層。
  ///
  /// 沒給 [constraints] 時，從另一張面板裡打開的沿用那一張的寬度
  /// （[SheetWidth]），不會疊出一張比底下寬的；從頁面打開的照預設。
  static Future<T?> showCustom<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool isScrollControlled = false,
    bool useSafeArea = false,
    bool isDismissible = true,
    Color? backgroundColor,
    Color? barrierColor,
    ShapeBorder? shape,
    Clip? clipBehavior,
    BoxConstraints? constraints,
    bool raised = true,
    ThemeDerivation? noticeTheme,
  }) {
    // 面板裡的底色照面板的主題（深色往上一階，`sheetThemeOf`）；閱讀器面板
    // 用選單主題自己分層，給 raised: false。
    final origin = PopupOrigin.of(context);
    // 外殼不畫底色：外殼的顏色在打開時就定住，底色由裡面的 Material 照
    // 當下的主題畫。
    final paintsSurface = backgroundColor == null;
    final limits = constraints ?? SheetWidth._of(context);
    return pushAppSheet<T>(
      origin: origin,
      builder: (context) {
        Widget sheet = Builder(builder: builder);
        if (raised) sheet = DerivedTheme(derive: sheetThemeOf, child: sheet);
        if (paintsSurface) {
          sheet = _SheetSurface(raised: raised, child: sheet);
        }
        if (limits != null && limits.hasBoundedWidth) {
          sheet = SheetWidth(maxWidth: limits.maxWidth, child: sheet);
        }
        return origin.wrap(sheet);
      },
      // 不給時照 Material 3 預設：最寬 640、置中。
      constraints: limits,
      barrierColor: barrierColor,
      noticeTheme: noticeTheme,
      // 讀螢幕軟體念遮罩的名字；不給時是 Material 的英文「Scrim」。
      barrierLabel: UiLanguageText.convert(context, '關閉'),
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      isDismissible: isDismissible,
      backgroundColor: backgroundColor ?? Colors.transparent,
      elevation: 0,
      shape:
          shape ??
          const RoundedRectangleBorder(borderRadius: AppRadius.topSheetXl),
      clipBehavior: clipBehavior ?? Clip.antiAlias,
    );
  }
}

/// 這張面板限制的寬度，裡面再打開的面板照它（[AppBottomSheet.showCustom]）。
class SheetWidth extends InheritedWidget {
  const SheetWidth({super.key, required this.maxWidth, required super.child});

  final double maxWidth;

  static BoxConstraints? _of(BuildContext context) {
    final sheet = context.getInheritedWidgetOfExactType<SheetWidth>();
    return sheet == null ? null : BoxConstraints(maxWidth: sheet.maxWidth);
  }

  @override
  bool updateShouldNotify(SheetWidth oldWidget) =>
      maxWidth != oldWidget.maxWidth;
}

/// 底部面板的底色（分組清單底色），照當下的主題畫。
///
/// 放在墊高一階的面板主題外面，和原本畫在外殼的 Material 同一個主題：
/// 預設字樣照外面的主題，只有底色取墊高後的那一階。
class _SheetSurface extends StatelessWidget {
  const _SheetSurface({required this.raised, required this.child});

  final bool raised;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final chrome = raised
        ? sheetThemeOf(Theme.of(context)).extension<AppChrome>()
        : null;
    return Material(
      color: (chrome ?? AppChrome.of(context)).groupedBackground,
      child: child,
    );
  }
}

/// 頁首右側的鈕：最多佔頁首的三分之一（左側由 [NavigationToolbar] 限在同樣
/// 寬），字放大後「儲存 2 條」這種長的縮到放得下，標題才不會整個不見。
class _HeaderTrailing extends StatelessWidget {
  const _HeaderTrailing({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => HitSlop.toMinSize(
    const Size(0, AppGlass.buttonSize),
    child: LayoutBuilder(
      builder: (context, box) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: box.maxWidth / 3),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: _TrimTapMargin(child: child),
        ),
      ),
    ),
  );
}

/// 右緣量到看得到的地方為止，不算按鈕四周的點擊範圍：縮小時那一圈跟著縮，
/// 算進去右緣就對不上卡片。點擊範圍由外面補回來。
class _TrimTapMargin extends SingleChildRenderObjectWidget {
  const _TrimTapMargin({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTrimTapMargin();
}

class _RenderTrimTapMargin extends RenderShiftedBox {
  _RenderTrimTapMargin() : super(null);

  Size _sizeFor(Size child, BoxConstraints constraints) => constraints
      .constrain(Size(child.width - SheetHeader._tapMargin, child.height));

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _sizeFor(child!.getDryLayout(constraints), constraints);

  @override
  void performLayout() {
    child!.layout(constraints, parentUsesSize: true);
    size = _sizeFor(child!.size, constraints);
  }
}

/// 底部面板的頁首：把手、置中標題、兩側各一顆鈕，全部的面板共用。
/// [AppBottomSheet] 用它；內容自己排的面板（換源、換封面）直接放它。
class SheetHeader extends StatelessWidget {
  const SheetHeader({
    super.key,
    required this.title,
    this.translateTitle = true,
    this.leading,
    this.trailing,
  });

  final String title;
  final bool translateTitle;

  /// 左右的鈕：兩邊都沒給時關閉在右邊，只給 [trailing] 時關閉在左邊，只給
  /// [leading]（返回）時右邊空著。
  final Widget? leading;
  final Widget? trailing;

  static const double _handleWidth = 36;
  static const double _handleHeight = 5;

  /// 按鈕的觸控範圍是 44、看得到的圓是 32，四周各多出來的那一圈。
  static const double _tapMargin =
      (AppGlass.buttonSize - PanelButtons.size) / 2;

  /// 頁首左邊的留白：扣掉那一圈，看得到的邊才和底下的卡片切齊。右邊的鈕可能
  /// 縮小，另外量（[_HeaderTrailing]）。
  static const double _inset = AppGrouped.margin - _tapMargin;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final close = GlassIconButton(
      icon: Icons.close_rounded,
      tooltip: '關閉',
      color: chrome.sectionText,
      onPressed: () => Navigator.maybePop(context),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            margin: const EdgeInsets.only(top: AppSpacing.sm),
            width: _handleWidth,
            height: _handleHeight,
            decoration: BoxDecoration(
              color: chrome.sectionText.withValues(alpha: 0.35),
              borderRadius: AppRadius.pillShape,
            ),
          ),
        ),
        PanelButtons(
          child: SizedBox(
            height: AppGlass.sheetHeaderHeight,
            child: NavigationToolbar(
              centerMiddle: true,
              middleSpacing: AppSpacing.md,
              // 只有關閉鈕時左邊空出和它一樣寬，長標題也留在正中。兩側照
              // 按鈕自己的大小置中，不被撐高。
              leading: leading == null && trailing == null
                  ? const SizedBox(width: _inset + AppGlass.buttonSize)
                  : Padding(
                      padding: const EdgeInsets.only(left: _inset),
                      child: Center(widthFactor: 1, child: leading ?? close),
                    ),
              middle: Semantics(
                header: true,
                // 字大到比頁首高時縮到放得下；太長的照樣左右拖著看。
                child: LayoutBuilder(
                  builder: (context, box) => FittedBox(
                    fit: BoxFit.scaleDown,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth),
                      child: DragOverflowText(
                        child: UiText(
                          title,
                          translate: translateTitle,
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          style: AppTextStyles.titleSm.copyWith(
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              trailing: leading != null && trailing == null
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(right: AppGrouped.margin),
                      child: HitSlop(
                        inflate: const EdgeInsets.only(right: _tapMargin),
                        child: Center(
                          widthFactor: 1,
                          child: _HeaderTrailing(child: trailing ?? close),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 記住掛上時面板是不是正要滑入（[isBeforeFirstShown]）。
class _WhenOpened extends StatefulWidget {
  const _WhenOpened({required this.builder});

  final Widget Function(BuildContext context, bool opening) builder;

  @override
  State<_WhenOpened> createState() => _WhenOpenedState();
}

class _WhenOpenedState extends State<_WhenOpened> {
  late final bool _opening = isBeforeFirstShown(context);

  @override
  Widget build(BuildContext context) => widget.builder(context, _opening);
}
