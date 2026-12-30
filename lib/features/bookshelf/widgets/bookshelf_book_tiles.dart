import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/lists/selection_circle.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/download/book_update_service.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/features/bookshelf/bookshelf_read_progress.dart';
import 'package:night_reader/shared/navigation/transition_origin.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';

/// 書卡上選取（勾號、圓圈、讓位、卡片底色）與角標的動畫時長：系統關閉動畫
/// 時一律為 0，這組同步的動畫一起直接到位。
Duration _motion(BuildContext context, Duration duration) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

/// 系統關閉動畫的設定一改，整張書卡重新建立：正在播的選取與角標動畫直接
/// 停在終點，不播完剩下那段。
Widget _landOnMotionChange(BuildContext context, Widget child) => KeyedSubtree(
  key: ValueKey(('motion', MediaQuery.disableAnimationsOf(context))),
  child: child,
);

/// 書卡裡不跟著選取變的一塊（封面、書名與進度線）：[look] 沒變就沿用上次建好
/// 的那一份。進出選取模式時整頁的書卡都在同一格換，只換勾選圈、角標與底色
/// （ADR 0037 策略二）。
///
/// [builder] 用到的外面的值都要放進 [look]；配色與字級從它自己的 `context` 讀，
/// 換了會重建。
class _SteadyPart extends StatefulWidget {
  const _SteadyPart({required this.look, required this.builder});

  final Object look;
  final WidgetBuilder builder;

  @override
  State<_SteadyPart> createState() => _SteadyPartState();
}

class _SteadyPartState extends State<_SteadyPart> {
  Widget? _child;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _child = null;
  }

  @override
  void didUpdateWidget(_SteadyPart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.look != widget.look) _child = null;
  }

  @override
  Widget build(BuildContext context) => _child ??= widget.builder(context);
}

/// 書卡的封面照哪些值畫（[_SteadyPart.look]）。同一個 [book] 的內容可能原地
/// 改掉，所以列出實際畫到的值；書架上的位置由 [DefaultBookCover] 自己跟。
Object _coverLook(Book book, String name) => (
  book,
  name,
  book.bookUrl,
  book.bookKind,
  book.author,
  UnifiedCovers.coverOf(book),
);

/// 書卡上顯示的書名：書名裡的換行當空白，照欄寬換行，放不下時收在「…」。
/// 匯入的書名可能帶換行，照原樣排時換行後的字被丟掉卻沒有「…」。骨架照同一份
/// 書名畫。
String bookshelfTitleText(BuildContext context, String name) =>
    context.zh(name).replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ');

/// 編輯模式的圓形勾選記號（Telegram 編輯清單左側的圓圈）。
///
/// 選取時填色與勾號一起淡入（同書源管理的勾選圈）：畫在獨立繪製層裡的
/// 填色只換圖層透明度，一幀同時有好幾張書卡在動時每一幀不重建、不重畫圓
/// （ADR 0037 策略二）。
class BookshelfCheckMark extends StatelessWidget {
  const BookshelfCheckMark({
    super.key,
    required this.selected,
    this.onCover = false,
  });

  static const double size = 22;

  final bool selected;

  /// 疊在封面上時，未選取的圓圈用紙白描邊加淡墨底，在任何封面上都看得見。
  final bool onCover;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 未選取的圓圈一直在，選取的填色與勾號疊在上面淡入。
          DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: onCover
                  ? AppPalette.ink700.withValues(alpha: 0.22)
                  : Colors.transparent,
              border: Border.all(
                color: onCover
                    ? AppPalette.paper50
                    : chrome.sectionText.withValues(alpha: 0.55),
                width: 1.5,
              ),
            ),
          ),
          SelectionFill(
            selected: selected,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.primary,
                    border: Border.all(
                      color: onCover ? AppPalette.paper50 : scheme.primary,
                      width: 1.5,
                    ),
                  ),
                ),
                Icon(Icons.check_rounded, size: 16, color: scheme.onPrimary),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 書架檢查後封面右上角的結果：有新章節是淺綠小膠囊「+N」，檢查失敗是
/// 淺紅小圓「!」。結果清掉時淡出。
///
/// 兩色取現有色票裡的淺綠 [AppPalette.mossDark] 與淺紅
/// [AppPalette.rustDark]，淺色與深色模式共用，配墨色字（8.6:1、7.3:1）。
/// 封面可能很淺，所以加一圈淡墨髮絲線分出邊緣。
class BookshelfUpdateBadge extends StatelessWidget {
  const BookshelfUpdateBadge({super.key, required this.result});

  static const double height = 16;
  static const Color newChaptersColor = AppPalette.mossDark;
  static const Color failedColor = AppPalette.rustDark;
  static const Color _textColor = AppPalette.ink700;

  final BookUpdateCheckResult? result;

  static final Border _edge = Border.all(
    color: AppPalette.ink700.withValues(alpha: 0.25),
    width: 0.5,
  );

  @override
  Widget build(BuildContext context) {
    final result = this.result;
    // 角標出現與清掉時整塊淡入淡出；換成另一個結果（「+12」→「+3」、
    // 「+3」→「!」）時同一塊膠囊留著，寬度與底色跟著淡換連續變化。
    return AnimatedSwitcher(
      duration: _motion(context, AppMotion.fade),
      switchInCurve: AppMotion.fadeCurve,
      switchOutCurve: AppMotion.fadeCurve,
      child: result == null
          ? const SizedBox.shrink(key: ValueKey('no-badge'))
          : _BadgePill(key: const ValueKey('badge'), result: result),
    );
  }
}

/// 角標膠囊：失敗的「!」是同高的正圓，也就是最窄的膠囊，所以兩種結果
/// 共用一塊，換結果時寬度、底色與字都在 [AppMotion.fade] 內連續換過去，
/// 淡換結束時不會再縮一下、整塊往右跳。
class _BadgePill extends StatelessWidget {
  const _BadgePill({super.key, required this.result});

  final BookUpdateCheckResult result;

  @override
  Widget build(BuildContext context) {
    final failed = result.failed;
    final count = result.newChapterCount;
    final style = AppTextStyles.micro.copyWith(
      height: 1,
      fontWeight: failed ? FontWeight.w700 : FontWeight.w600,
      color: BookshelfUpdateBadge._textColor,
    );
    final label = UiText(
      failed ? '!' : '+$count',
      key: ValueKey(failed ? 'failed' : 'new-$count'),
      style: style,
    );
    // 系統關閉動畫時字、大小與底色一起直接換好。AnimatedSize 時長為 0 時
    // 會在排版中途重設自己，不能只把時長設成 0，直接拿掉。
    final animate = !MediaQuery.disableAnimationsOf(context);
    return Semantics(
      label: context.ui(failed ? '檢查更新失敗' : '有 $count 個新章節'),
      child: ExcludeSemantics(
        child: AnimatedContainer(
          duration: animate ? AppMotion.fade : Duration.zero,
          curve: AppMotion.fadeCurve,
          height: BookshelfUpdateBadge.height,
          constraints: const BoxConstraints(
            minWidth: BookshelfUpdateBadge.height,
          ),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: failed
                ? BookshelfUpdateBadge.failedColor
                : BookshelfUpdateBadge.newChaptersColor,
            borderRadius: AppRadius.pillShape,
            border: BookshelfUpdateBadge._edge,
          ),
          child: !animate
              ? label
              : AnimatedSize(
                  duration: AppMotion.fade,
                  curve: AppMotion.fadeCurve,
                  child: AnimatedSwitcher(
                    duration: AppMotion.fade,
                    switchInCurve: AppMotion.fadeCurve,
                    switchOutCurve: AppMotion.fadeCurve,
                    // 大小只照新的字量：舊字縮成 0×0 的錨點、從中央溢出畫，
                    // 外面的 AnimatedSize 一開始淡換就往新寬度走。預設的排法取
                    // 新舊之中較大者，舊字淡完那一刻才縮，角標會跳一下。
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.center,
                      clipBehavior: Clip.none,
                      children: [
                        for (final child in previous)
                          SizedBox.shrink(
                            child: OverflowBox(
                              maxWidth: double.infinity,
                              maxHeight: double.infinity,
                              child: child,
                            ),
                          ),
                        ?current,
                      ],
                    ),
                    child: label,
                  ),
                ),
        ),
      ),
    );
  }
}

/// 細進度線（網格在封面下方，列表在作者下方）：只畫已讀比例，不顯示數字。
class BookshelfProgressLine extends StatelessWidget {
  const BookshelfProgressLine({super.key, required this.book});

  static const double height = 2;

  final Book book;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    return Container(
      height: height,
      decoration: BoxDecoration(
        color:
            StylePalette.of(context).progressTrack ??
            chrome.separator.withValues(alpha: 0.5),
        borderRadius: AppRadius.pillShape,
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: bookshelfReadProgress(book),
          child: Container(
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: AppRadius.pillShape,
            ),
          ),
        ),
      ),
    );
  }
}

/// 列表視圖的書：一本一張小紙卡，只放封面、書名、作者與細進度線。
/// 編輯模式時封面往右讓出位置、勾選圓圈在讓出的位置淡入（各做一件事，
/// ADR 0022），選取的卡片帶淡主色底。
class BookshelfListCard extends StatelessWidget {
  const BookshelfListCard({
    super.key,
    required this.book,
    this.selecting = false,
    this.selected = false,
    this.onTap,
    this.onLongPress,
    this.updateBadge,
    this.radius,
  });

  /// 書卡的圓角；null 是一般的分組卡片圓角。「列表併成一面」時照
  /// [mergedRadius] 給（ADR 0079）。
  final BorderRadius? radius;

  /// 列表併成一面時第 [index] 本（共 [count] 本）的圓角：只有第一本的上緣、
  /// 最後一本的下緣是圓角，中間的書接成一片。
  static BorderRadius mergedRadius({required int index, required int count}) {
    const round = Radius.circular(AppGrouped.radius);
    final top = index == 0 ? round : Radius.zero;
    final bottom = index == count - 1 ? round : Radius.zero;
    return BorderRadius.only(
      topLeft: top,
      topRight: top,
      bottomLeft: bottom,
      bottomRight: bottom,
    );
  }

  static const double coverWidth = 52;
  static const double coverHeight = 72;

  /// 封面離卡片上、下、左緣一樣遠；字的右邊和封面到字的距離一樣，書名與
  /// 進度線在封面右邊那一塊左右對稱。載入骨架共用。
  static const EdgeInsets padding = EdgeInsets.fromLTRB(
    AppSpacing.sm,
    AppSpacing.sm,
    textGap,
    AppSpacing.sm,
  );

  /// 封面到書名的距離。
  static const double textGap = AppSpacing.lg;

  /// 一般字級下一張卡的高度（由封面撐開）。
  static const double height = coverHeight + AppSpacing.sm * 2;

  /// 卡片與卡片之間；「列表併成一面」時不留縫（ADR 0079）。
  static const double gap = AppSpacing.sm;

  /// 書名與作者的字型；載入骨架照它們量出每一行的寬度。
  static final TextStyle titleStyle = AppTextStyles.uiMd.copyWith(
    height: 1.3,
    fontWeight: FontWeight.w600,
  );
  static final TextStyle authorStyle = AppTextStyles.bodySm.copyWith(
    height: 1.3,
  );

  /// 書名與作者之間。
  static const double authorGap = 2;

  /// 沒有作者時書名上下各留多少：書名自己置中在兩行字的位置，進度線和其他
  /// 書卡同一個高度。載入骨架共用。
  static EdgeInsets loneTitlePadding(BuildContext context) =>
      EdgeInsets.symmetric(
        vertical:
            (authorGap +
                GroupedItemShape.textSize(
                  context,
                  // 空字串照主字型量，字放大後和真的作者那一行會差 1。
                  '作者',
                  style: authorStyle,
                  maxWidth: double.infinity,
                ).height) /
            2,
      );

  final Book book;
  final bool selecting;
  final bool selected;
  final VoidCallback? onTap;

  /// 長按時回傳卡片在螢幕上的範圍，供情境預覽選單浮起。
  final ValueChanged<Rect>? onLongPress;

  /// 書架檢查後暫時顯示在封面右上角的結果。
  final BookUpdateCheckResult? updateBadge;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    final name = bookshelfTitleText(context, book.name);
    final author = context.zh(book.author).trim();

    // 封面另外排一塊：一幀建一塊時（[CoverReveal.paced]）書卡的字和封面
    // 分在不同幀建。
    Widget cover = _SteadyPart(
      look: _coverLook(book, name),
      builder: (_) => CoverRevealSlot(
        placeholder: const SizedBox(width: coverWidth, height: coverHeight),
        child: ValueListenableBuilder<bool>(
          valueListenable: UnifiedCovers.enabled,
          builder: (context, _, _) {
            final image = UnifiedCovers.coverOf(book);
            return BookCoverWidget(
              bookName: name,
              bookUrl: book.bookUrl,
              kind: book.bookKind,
              author: book.author,
              coverUrl: image.url,
              origin: image.origin,
              width: coverWidth,
              height: coverHeight,
              borderRadius: AppRadius.cardXs,
            );
          },
        ),
      ),
    );
    cover = Stack(
      clipBehavior: Clip.none,
      children: [
        cover,
        Positioned(
          top: -AppSpacing.xs,
          right: -AppSpacing.xs,
          child: BookshelfUpdateBadge(result: updateBadge),
        ),
      ],
    );

    final content = _HeldSize(
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            SizedBox(
              height: BookshelfCheckMark.size,
              child: _CheckSlot(
                open: selecting,
                duration: _motion(context, AppMotion.menu),
                curve: AppMotion.menuCurve,
                child: BookshelfCheckMark(selected: selected),
              ),
            ),
            cover,
            const SizedBox(width: textGap),
            Expanded(
              // 書名、作者與進度線另外排一塊：一幀建一塊時（[CoverReveal.paced]）
              // 和書卡外框、封面分在不同幀建。卡片高度由封面撐，
              // 還沒建時不佔高度也不會跳。
              child: _SteadyPart(
                look: (book, name, author, bookshelfReadProgress(book)),
                builder: (context) => CoverRevealSlot(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 書架的書名放不下時收在「…」，不像其他過長文字可以拖
                      //
                      Padding(
                        padding: author.isEmpty
                            ? loneTitlePadding(context)
                            : EdgeInsets.zero,
                        child: UiText(
                          name,
                          translate: false,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle.copyWith(
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ),
                      if (author.isNotEmpty) ...[
                        const SizedBox(height: authorGap),
                        DragOverflowText(
                          child: UiText(
                            author,
                            translate: false,
                            maxLines: 1,
                            style: authorStyle.copyWith(
                              color: AppChrome.of(context).sectionText,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.md),
                      BookshelfProgressLine(book: book),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final surface = chrome.groupedSurface;
    final card = Semantics(
      selected: selecting ? selected : null,
      child: TransitionSource(
        radius: AppGrouped.radius,
        // 選取的淡主色底與勾選圓圈的填色同時、同速漸變。淡的是底色那一層的
        // 透明度，卡片內容與按壓高亮留在另一層：一幀只換圖層透明度，
        // 不重建、不重畫整張卡（ADR 0037 策略二）。換深淺或風格時底色直接
        // 換成新配色，不另外慢慢過渡。
        child: ClipRRect(
          borderRadius: radius ?? AppGrouped.cardRadius,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(child: ColoredBox(color: surface)),
              Positioned.fill(
                child: _SelectTint(
                  key: const ValueKey('bookshelf-select-tint'),
                  shown: selecting && selected,
                  duration: _motion(context, AppMotion.menu),
                  curve: AppMotion.menuCurve,
                  color: scheme.primary.withValues(alpha: 0.06),
                ),
              ),
              Material(
                type: MaterialType.transparency,
                child: PressInk(
                  onTap: onTap,
                  onLongPress: onLongPress == null
                      ? null
                      : () => onLongPress!(globalRectOf(context)),
                  child: content,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return _landOnMotionChange(context, card);
  }
}

/// 列表書卡編輯模式時讓給勾選圓圈的位置，從 0 滑開到 [_width]。每一幀只換
/// 露出的寬度與濃淡，圓圈不重建：進出編輯模式時整個畫面的書卡一起動
/// （ADR 0037 策略二）。
class _CheckSlot extends ImplicitlyAnimatedWidget {
  const _CheckSlot({
    required this.open,
    required super.duration,
    required super.curve,
    required this.child,
  });

  final bool open;
  final Widget child;

  /// 圓圈加上與封面的間距。
  static const double _width = BookshelfCheckMark.size + AppSpacing.md;

  @override
  ImplicitlyAnimatedWidgetState<_CheckSlot> createState() => _CheckSlotState();
}

class _CheckSlotState extends ImplicitlyAnimatedWidgetState<_CheckSlot> {
  Tween<double>? _open;
  late Animation<double> _shown;
  late Animation<double> _opacity;

  @override
  void initState() {
    super.initState();
    controller.addStatusListener(_holdCard);
  }

  void _holdCard(AnimationStatus status) =>
      context.findAncestorRenderObjectOfType<_RenderHeldSize>()?.held =
          status.isAnimating;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _open = visitor(
      _open,
      widget.open ? 1.0 : 0.0,
      (value) => Tween<double>(begin: value as double),
    ) as Tween<double>?;
  }

  @override
  void didUpdateTweens() {
    _shown = _open!.animate(animation);
    // 圓圈的濃淡由此刻讓出的寬度決定：寬度不到圓圈本身時完全透明，讓滿時
    // 不透明，不會被邊緣削一半像在滑動。進場途中退出也從當下的寬度接著收，
    // 不另跑一條淡入淡出。
    _opacity = _shown.drive(
      Animatable.fromCallback((shown) {
        const width = _CheckSlot._width;
        const size = BookshelfCheckMark.size;
        return ((shown * width - size) / (width - size)).clamp(0.0, 1.0);
      }),
    );
  }

  @override
  Widget build(BuildContext context) => SizeTransition(
    axis: Axis.horizontal,
    alignment: Alignment.centerLeft,
    sizeFactor: _shown,
    child: SizedBox(
      width: _CheckSlot._width,
      child: FadeTransition(
        opacity: _opacity,
        child: Align(alignment: Alignment.centerLeft, child: widget.child),
      ),
    ),
  );
}

/// 列表書卡的內容：勾選圈滑開的期間（[held]）大小不會變，照原來的大小固定住，
/// 每一幀只重排卡片裡的封面與字，不連外框、整份清單一起重排（ADR 0037 策略二）。
class _HeldSize extends SingleChildRenderObjectWidget {
  const _HeldSize({required super.child});

  @override
  _RenderHeldSize createRenderObject(BuildContext context) => _RenderHeldSize();
}

class _RenderHeldSize extends RenderProxyBox {
  bool _held = false;
  set held(bool value) {
    if (value == _held) return;
    _held = value;
    markNeedsLayout();
  }

  BoxConstraints? _room;

  @override
  void performLayout() {
    if (_held && constraints == _room) {
      child!.layout(BoxConstraints.tight(size));
      return;
    }
    _room = constraints;
    super.performLayout();
  }
}

/// 列表書卡選取的淡主色底：只換這一層的透明度，卡片內容不跟著重畫
/// （ADR 0037 策略二）。
class _SelectTint extends StatefulWidget {
  const _SelectTint({
    super.key,
    required this.shown,
    required this.duration,
    required this.curve,
    required this.color,
  });

  final bool shown;
  final Duration duration;
  final Curve curve;
  final Color color;

  @override
  State<_SelectTint> createState() => _SelectTintState();
}

class _SelectTintState extends State<_SelectTint>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: widget.shown ? 1 : 0,
  );
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _controller,
    curve: widget.curve,
  );

  @override
  void didUpdateWidget(_SelectTint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.shown == oldWidget.shown) return;
    if (widget.duration == Duration.zero ||
        MediaQuery.disableAnimationsOf(context)) {
      _controller.value = widget.shown ? 1 : 0;
    } else if (widget.shown) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: FadeTransition(
        opacity: _opacity,
        child: RepaintBoundary(child: ColoredBox(color: widget.color)),
      ),
    );
  }
}

/// 選取時封面縮小：動畫只更新這一層的繪製變換，每一幀不重建元件
/// （ADR 0037 策略二）。
class _CoverScale extends StatefulWidget {
  const _CoverScale({
    required this.scale,
    required this.duration,
    required this.curve,
    required this.child,
  });

  final double scale;
  final Duration duration;
  final Curve curve;
  final Widget child;

  @override
  State<_CoverScale> createState() => _CoverScaleState();
}

class _CoverScaleState extends State<_CoverScale>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  late Animation<double> _scale = AlwaysStoppedAnimation(widget.scale);

  @override
  void didUpdateWidget(_CoverScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scale == oldWidget.scale) return;
    _controller.duration = widget.duration;
    if (MediaQuery.disableAnimationsOf(context) ||
        widget.duration == Duration.zero) {
      _controller.stop();
      _scale = AlwaysStoppedAnimation(widget.scale);
      return;
    }
    _scale = Tween<double>(
      begin: _scale.value,
      end: widget.scale,
    ).animate(CurvedAnimation(parent: _controller, curve: widget.curve));
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _CoverScaleBox(animation: _scale, child: widget.child);
}

/// [_CoverScale] 的繪製層：只換畫上去的縮放，不重畫封面。
class _CoverScaleBox extends SingleChildRenderObjectWidget {
  const _CoverScaleBox({required this.animation, super.child});

  final Animation<double> animation;

  @override
  _RenderCoverScale createRenderObject(BuildContext context) =>
      _RenderCoverScale(animation);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCoverScale renderObject,
  ) {
    renderObject.animation = animation;
  }
}

class _RenderCoverScale extends RenderProxyBox {
  _RenderCoverScale(this._animation) {
    _animation.addListener(_tick);
  }

  Animation<double> _animation;

  /// 同一個回呼物件加、移除，動畫換掉時監聽才真的拆得掉。
  late final VoidCallback _tick = markNeedsPaint;

  set animation(Animation<double> value) {
    if (identical(value, _animation)) return;
    _animation.removeListener(_tick);
    _animation = value;
    _animation.addListener(_tick);
    markNeedsPaint();
  }

  @override
  void dispose() {
    _animation.removeListener(_tick);
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final scale = _animation.value;
    if (scale == 1) {
      super.paint(context, offset);
      return;
    }
    final center = size.center(Offset.zero);
    context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.identity()
        ..translateByDouble(center.dx, center.dy, 0, 1)
        ..scaleByDouble(scale, scale, 1, 1)
        ..translateByDouble(-center.dx, -center.dy, 0, 1),
      super.paint,
    );
  }
}

/// 網格視圖的書籍：封面、緊貼封面下緣的細進度線、最多兩行的書名；編輯模式
/// 時封面右上角顯示勾選圓圈，選取的封面微縮。
class BookshelfGridTile extends StatelessWidget {
  const BookshelfGridTile({
    super.key,
    required this.book,
    this.selecting = false,
    this.selected = false,
    this.onTap,
    this.onLongPress,
    this.updateBadge,
  });

  static const double coverAspectRatio = 0.72;

  /// 一格至少這麼寬：畫面放得下幾格就排幾欄，手機上至少 3 欄。
  static const double minWidth = 130;
  static const int minColumns = 3;

  /// 欄與欄之間的距離。
  static const double columnGap = AppSpacing.lg;

  /// 排與排之間的距離，和欄距相同。書名只有一行時，空著的第二行也算在排距
  /// 裡，進度線與書名離自己的封面一定比離下一排近。
  static const double rowGap = columnGap;

  /// 封面到進度線。
  static const double progressGap = AppSpacing.sm;

  /// 進度線到書名。書名那一行的行距上緣本來就空一點，看起來和
  /// [progressGap] 一樣寬。
  static const double titleGap = AppSpacing.xs;

  /// 內容寬 [width]（已扣掉左右外距）排幾欄：手機 3 欄，平板收在 640 寬
  /// 的內容欄裡，直拿橫拿都是 4 欄。書架與它的骨架共用。
  static int columnsFor(double width) => math.max(
    minColumns,
    ((width + columnGap) / (minWidth + columnGap)).floor(),
  );

  /// 內容寬 [width] 排 [columns] 欄時一格的寬度。
  static double cellWidthFor(double width, int columns) =>
      (width - columnGap * (columns - 1)) / columns;

  /// 書名字級與行高，[heightFor] 依此推算兩行書名佔的高度。
  static const double _titleFontSize = 11;
  static const double _titleLineHeight = 1.25;
  static final TextStyle titleStyle = AppTextStyles.labelXs.copyWith(
    fontSize: _titleFontSize,
    fontWeight: FontWeight.w600,
    height: _titleLineHeight,
  );

  /// 一格的實際高度：封面、進度線與兩行書名（跟著系統字級放大），
  /// 網格據此決定列高，字級放大時才不會溢出。
  static double heightFor(double width, TextScaler textScaler) {
    return width / coverAspectRatio +
        progressGap +
        BookshelfProgressLine.height +
        titleGap +
        titleHeightFor(textScaler) +
        1; // 字形度量取整的餘裕。
  }

  /// 書名區固定兩行高：每一排一樣高，一行的書名下方留白。
  static double titleHeightFor(TextScaler textScaler) =>
      textScaler.scale(_titleFontSize) * _titleLineHeight * 2;

  final Book book;
  final bool selecting;
  final bool selected;
  final VoidCallback? onTap;

  /// 長按時回傳封面在螢幕上的範圍。
  final ValueChanged<Rect>? onLongPress;

  /// 書架檢查後暫時顯示在封面右上角的結果；編輯模式時讓位給勾選圓圈。
  final BookUpdateCheckResult? updateBadge;

  /// 整格（封面在上，進度線與書名在下）裡封面的範圍。
  static Rect _coverOf(Rect tile) => Rect.fromLTWH(
    tile.left,
    tile.top,
    tile.width,
    tile.width / coverAspectRatio,
  );

  @override
  Widget build(BuildContext context) {
    final name = bookshelfTitleText(context, book.name);

    final tile = Semantics(
      selected: selecting ? selected : null,
      child: PressScale(
        scale: 0.96,
        onTap: onTap,
        onLongPress: onLongPress == null
            ? null
            : () => onLongPress!(_coverOf(globalRectOf(context))),
        // 點封面或書名都從封面長出來。
        child: TransitionSource(
          radius: AppRadius.xs,
          area: _coverOf,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: coverAspectRatio,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _CoverScale(
                      scale: selected ? 0.92 : 1,
                      duration: _motion(context, AppMotion.spring),
                      curve: AppMotion.springCurve,
                      // 縮放只改這一層的位置，封面自己一塊：選取每一格縮小時
                      // 不重畫封面（ADR 0037 策略二）。
                      child: _SteadyPart(
                        look: _coverLook(book, name),
                        builder: (_) => RepaintBoundary(
                          // 封面另外排一塊：一幀建一塊時（[CoverReveal.paced]）
                          // 書卡的字和封面分在不同幀建。
                          child: CoverRevealSlot(
                            child: ValueListenableBuilder<bool>(
                              valueListenable: UnifiedCovers.enabled,
                              builder: (context, _, _) {
                                final image = UnifiedCovers.coverOf(book);
                                return BookCoverWidget(
                                  bookName: name,
                                  bookUrl: book.bookUrl,
                                  kind: book.bookKind,
                                  author: book.author,
                                  coverUrl: image.url,
                                  origin: image.origin,
                                  width: double.infinity,
                                  height: double.infinity,
                                  borderRadius: AppRadius.cardXs,
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                    // 角標與勾選圈另外排一塊：開 App 時兩個都看不到（還沒
                    // 檢查更新、不在選取中），一幀建一塊時
                    // （[CoverReveal.paced]）和書卡外框分在不同幀建。
                    CoverRevealSlot(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned(
                            top: AppSpacing.xs,
                            right: AppSpacing.xs,
                            child: BookshelfUpdateBadge(
                              result: selecting ? null : updateBadge,
                            ),
                          ),
                          Positioned(
                            top: AppSpacing.sm,
                            right: AppSpacing.sm,
                            child: AnimatedOpacity(
                              duration: _motion(context, AppMotion.menu),
                              opacity: selecting ? 1 : 0,
                              child: BookshelfCheckMark(
                                selected: selected,
                                onCover: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: progressGap),
              // 進度線與書名另外排一塊：一幀建一塊時（[CoverReveal.paced]）
              // 和書卡外框、封面分在不同幀建。還沒建時照樣佔住
              // 同樣的高度。
              _SteadyPart(
                look: (book, name, bookshelfReadProgress(book)),
                builder: (context) => CoverRevealSlot(
                  placeholder: SizedBox(
                    height:
                        BookshelfProgressLine.height +
                        titleGap +
                        titleHeightFor(MediaQuery.textScalerOf(context)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BookshelfProgressLine(book: book),
                      const SizedBox(height: titleGap),
                      SizedBox(
                        height: titleHeightFor(
                          MediaQuery.textScalerOf(context),
                        ),
                        // 放不下時收在「…」。
                        child: UiText(
                          name,
                          translate: false,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle.copyWith(
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return _landOnMotionChange(context, tile);
  }
}

/// 編輯模式的一個工具列動作。
class BookshelfToolbarAction {
  const BookshelfToolbarAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool destructive;
}

/// 編輯模式的玻璃膠囊工具列，與浮動分頁列同高、佔用分頁列的位置；
/// 批次作業進行中時改顯示進度文字。
class BookshelfEditToolbar extends StatelessWidget {
  const BookshelfEditToolbar({
    super.key,
    required this.actions,
    this.progressLabel,
    this.showEnd = false,
    this.onEnd,
  });

  static double get height => TabBarLook.current.value.barHeight;

  final List<BookshelfToolbarAction> actions;

  /// 不為 null 時表示批次作業進行中。
  final String? progressLabel;

  /// 進度右邊有沒有「結束」；[onEnd] 是 null 時（正在結束）灰掉。
  final bool showEnd;
  final VoidCallback? onEnd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final danger = Theme.of(context).brightness == Brightness.dark
        ? AppPalette.rustDark
        : AppPalette.rust;
    final busy = progressLabel != null;

    final buttons = Row(
      key: const ValueKey('buttons'),
      // 每一格和工具列一樣高，圖示與字以外的地方也點得到。
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final action in actions)
          Expanded(
            child: Semantics(
              button: true,
              enabled: action.onPressed != null,
              child: PressScale(
                onTap: action.onPressed,
                // 系統字級很大時圖示加字會比工具列高，整組等比縮小放進去
                // （同分頁列）；寬度先固定成這一格，字照樣能拖著看完。
                child: LayoutBuilder(
                  builder: (context, constraints) => FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SizedBox(
                      width: constraints.maxWidth,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            action.icon,
                            size: 22,
                            color: context.actionColor(
                              action.destructive ? danger : scheme.onSurface,
                              enabled: action.onPressed != null,
                            ),
                          ),
                          const SizedBox(height: 2),
                          DragOverflowText(
                            child: UiText(
                              action.label,
                              maxLines: 1,
                              style: AppTextStyles.uiXs.copyWith(
                                color: context.actionColor(
                                  action.destructive
                                      ? danger
                                      : scheme.onSurface,
                                  enabled: action.onPressed != null,
                                ),
                              ),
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
      ],
    );

    final progressText = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        LoadingSpinner(size: 16, strokeWidth: 2, color: scheme.primary),
        const SizedBox(width: AppSpacing.md),
        Flexible(
          child: DragOverflowText(
            child: UiText(
              progressLabel ?? '',
              maxLines: 1,
              style: AppTextStyles.uiSm.copyWith(color: scheme.onSurface),
            ),
          ),
        ),
      ],
    );
    // 「結束」的樣子同書源校驗狀態列。
    final progress = Row(
      key: const ValueKey('progress'),
      children: [
        Expanded(child: progressText),
        if (showEnd) ...[
          Container(
            width: 0.5,
            height: 16,
            color: AppChrome.of(context).sectionText,
          ),
          Semantics(
            button: true,
            enabled: onEnd != null,
            child: PressScale(
              onTap: onEnd,
              child: Container(
                height: double.infinity,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: UiText(
                  '結束',
                  maxLines: 1,
                  style: AppTextStyles.uiSm.copyWith(
                    color: context.actionColor(danger, enabled: onEnd != null),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );

    return FloatingGlassToolbar(
      height: height,
      child: AnimatedSwitcher(
        duration: _motion(context, AppMotion.fade),
        switchInCurve: AppMotion.fadeCurve,
        switchOutCurve: AppMotion.fadeCurve,
        child: busy ? progress : buttons,
      ),
    );
  }
}
