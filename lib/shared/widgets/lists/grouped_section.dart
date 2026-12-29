/// @docImport 'grouped_row.dart';
library;

import 'package:flutter/material.dart';

import '../../theme/app_chrome.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import '../text/ui_text.dart';
import 'swipe_actions.dart';

/// 換配色時卡片裡的字直接換成新的顏色。[Material] 預設把預設字樣漸變 0.2 秒，
/// 卡片裡每一段字跟著逐幀重建；卡片底色本來就是一次換好，字慢慢變反而半新
/// 半舊。
const Duration _textStyleChange = Duration.zero;

/// 分組清單的一組：圓角卡片，可在上方帶一行段落標題。
///
/// 卡片外不放小字（ADR 0076）：只給一組卡片取名的標籤不寫；本身是資料的
/// （書名、版本號、結果分類）放進卡片當第一列（[GroupedRow.heading]）；
/// 說明收成一列（`GroupedHelpRow`），點了開面板；動作是卡片的最後一列。
/// [header] 只給說明文件（隱私說明、權限）的段落標題用，夾在兩張卡中間，
/// 上下空白一樣。
///
/// 卡片裡有帶控制元件的列（[GroupedControlRow]）時，整張卡的列都至少
/// [AppGrouped.controlRowHeight] 高。
///
/// 列與列之間自動插入髮絲分隔線；有任一列（[GroupedRowLike]，可包在
/// [SwipeActions]、[KeyedSubtree] 或單子元件的外框內）帶列首圖示時，分隔線
/// 從文字起點開始。分組本身帶上方間距，連續排列即可。
class GroupedSection extends StatelessWidget {
  const GroupedSection({
    super.key,
    this.header,
    required this.children,
    this.separatorIndent,
    this.margin,
    this.topGap = AppGrouped.sectionGap,
    this.sliced = false,
    this.controls,
  }) : assert(!sliced || margin == null, '逐列建的組，左右外距固定是 AppGrouped.margin');

  static const _defaultMargin = EdgeInsets.symmetric(
    horizontal: AppGrouped.margin,
  );

  /// 段落標題在卡片左右外距之內的留白。
  static const _headerInset = EdgeInsets.fromLTRB(
    AppGrouped.rowPadding,
    0,
    AppGrouped.rowPadding,
    AppGrouped.sectionGap,
  );

  /// 說明文件的段落標題（只在隱私說明、權限這類點進去讀的文件頁用）。
  final String? header;
  final List<Widget> children;

  /// 覆寫分隔線左縮排（列首不是 [GroupedIconTile] 寬度時使用）。
  final double? separatorIndent;

  /// 覆寫卡片外距；預設左右 [AppGrouped.margin]，外層已經留好左右外距的地方
  /// （底部面板，[GroupedMarginScope]）是 0。
  final EdgeInsetsGeometry? margin;

  /// 這一組實際的外距；骨架照同一個算。
  EdgeInsetsGeometry marginOf(BuildContext context) =>
      margin ??
      (GroupedMarginScope.covers(context) ? EdgeInsets.zero : _defaultMargin);

  /// 組上方間距；清單第一組可傳較小值。
  final double topGap;

  /// 上百列也可能有的組：[GroupedListView] 把每一列攤成清單的一項
  /// （[slices]），只建畫面附近的列，樣子和整組一張卡片一樣。一個頁面固定
  /// 用一種，不看列數切換：換一種整組要重建，捲動位置與滑開的列都會丟。
  /// 能拖的列要配 `DragReorderLook.slices`，而且這一組就是全部能拖的列。
  final bool sliced;

  /// 這張卡片帶不帶控制元件；null 時看 [children]（[groupedRowHasControl]）。
  /// 控制元件包在頁面自己的外框裡、認不出來時由頁面指定（[withControls]）。
  final bool? controls;

  bool get _hasControls => controls ?? children.any(groupedRowHasControl);

  /// 分隔線的左縮排：沒有覆寫時，有任一列帶列首圖示就從文字起點開始。
  double get _indent =>
      separatorIndent ??
      (children.any(groupedRowHasLeading)
          ? AppGrouped.separatorIndentWithIcon
          : AppGrouped.rowPadding);

  /// 同一組換上 [children]（進場把列各包一層排隊時用），其他設定照舊。包了
  /// 一層的列看不出有沒有列首圖示，分隔線縮排先照原本的列算好。
  GroupedSection withRows(List<Widget> children) => GroupedSection(
    key: key,
    header: header,
    separatorIndent: _indent,
    margin: margin,
    topGap: topGap,
    sliced: sliced,
    controls: _hasControls,
    children: children,
  );

  /// 同一組當成帶控制元件的卡片排（見 [controls]）。
  GroupedSection withControls() => GroupedSection(
    key: key,
    header: header,
    separatorIndent: separatorIndent,
    margin: margin,
    topGap: topGap,
    sliced: sliced,
    controls: true,
    children: children,
  );

  /// 同一組換上 [gap] 當上方間距：清單把第一組換成 0，頁首到第一組的距離
  /// 只由清單給（[GroupedListView.topOf]）。
  GroupedSection withTopGap(double gap) => GroupedSection(
    key: key,
    header: header,
    separatorIndent: separatorIndent,
    margin: margin,
    topGap: gap,
    sliced: sliced,
    controls: controls,
    children: children,
  );

  /// 攤開成清單的項目：上方間距與段落標題一項（都沒有就不佔一項），接著一列
  /// 一項的 [GroupedSliceItem]。每一項的 key 帶著組的 key，同一份清單裡幾組
  /// 的列不會撞在一起；組沒有 key 時，列的 key 要在整份清單裡唯一。
  ({Widget? lead, List<Widget> rows}) slices() {
    final indent = _indent;
    final floor = _hasControls;
    Key? keyOf(Object? part) =>
        part == null ? null : ValueKey<(Key?, Object)>((key, part));
    final header = this.header;
    return (
      lead: topGap == 0 && header == null
          ? null
          : Padding(
              key: key == null ? null : keyOf('lead'),
              padding: EdgeInsets.only(top: topGap),
              child: header == null
                  ? null
                  : Padding(
                      padding: _defaultMargin.add(_headerInset),
                      child: GroupedSectionHeader(header),
                    ),
            ),
      rows: [
        for (final (index, child) in children.indexed)
          KeyedSubtree(
            key: keyOf(child.key),
            child: _wrapRow(
              child,
              (row) => GroupedSliceItem(
                index: index,
                count: children.length,
                separatorIndent: indent,
                tail: index == children.length - 2
                    ? GroupedTail.of(children.last)
                    : null,
                child: floor ? _floorRow(row) : row,
              ),
            ),
          ),
      ],
    );
  }

  /// 帶控制元件的卡片裡的一列：至少 [AppGrouped.controlRowHeight] 高。
  /// 正在拉開收起的那一段高度照它自己。
  static Widget _floorRow(Widget row) => row is GroupedTailRow
      ? row
      : ConstrainedBox(
          // 列數會變的卡片靠 key 對回原來那一列；外層照列自己的 key 另給一把。
          key: row.key == null ? null : ValueKey<Key>(row.key!),
          constraints: const BoxConstraints(
            minHeight: AppGrouped.controlRowHeight,
          ),
          child: row,
        );

  static Widget _wrapRow(Widget row, Widget Function(Widget row) wrap) =>
      row is GroupedRowHost ? (row as GroupedRowHost).wrapRow(wrap) : wrap(row);

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final indent = _indent;
    final floor = _hasControls;
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0 && children[i] is! GroupedTailRow) {
        rows.add(InsetSeparator(indent: indent));
      }
      rows.add(floor ? _floorRow(children[i]) : children[i]);
    }
    final effectiveMargin = marginOf(context);

    return Padding(
      padding: EdgeInsets.only(top: topGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 段落標題夾在兩張卡中間，上下一樣：上面是這一組的 [topGap]，
          // 下面同一段。
          if (header case final header?)
            Padding(
              padding: effectiveMargin.add(_headerInset),
              child: GroupedSectionHeader(header),
            ),
          Padding(
            padding: effectiveMargin,
            child: ClipRRect(
              borderRadius: AppGrouped.cardRadius,
              child: Material(
                color: chrome.groupedSurface,
                animationDuration: _textStyleChange,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: rows,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 這底下的左右外距由外層留好了，[GroupedSection] 不再自己加一次：底部面板的
/// 卡片才會和頁首的鈕切齊，不靠每一組各自記得給 0。
class GroupedMarginScope extends InheritedWidget {
  const GroupedMarginScope({super.key, required super.child});

  static bool covers(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GroupedMarginScope>() != null;

  @override
  bool updateShouldNotify(GroupedMarginScope oldWidget) => false;
}

/// 卡片最後一段正在拉開或收起（`ExpandableRows`）：排版後記下它現在多高，上面
/// 那一段畫的時候照著把圓角接完整。
class GroupedTail {
  GroupedTail(this.moving);

  final Listenable moving;
  double height = 0;

  static GroupedTail? of(Widget row) =>
      row is GroupedTailRow ? (row as GroupedTailRow).tail : null;
}

/// 會拉開、收起的那一段；停著時 [tail] 是 null。上面的分隔線自己畫，跟著一起
/// 拉開，第一格與最後一格才和收起時一樣高。
abstract interface class GroupedTailRow {
  GroupedTail? get tail;
}

/// 惰性清單中的一列分組卡片切片。
///
/// [GroupedSection] 一次建出所有列；書源、章節這類可能上百列的清單改由
/// builder 逐列建立，每列自己畫出卡片的對應段落：第一列帶上圓角、最後一列
/// 帶下圓角，其餘列上方畫髮絲分隔線；連起來與 [GroupedSection] 的卡片一致。
/// 一段長內容切成好幾片（崩潰日誌）時 [separated] 是 false，片與片之間
/// 不畫線，看起來是同一列。
class GroupedSliceItem extends StatelessWidget {
  const GroupedSliceItem({
    super.key,
    required this.index,
    required this.count,
    required this.child,
    this.separatorIndent = AppGrouped.rowPadding,
    this.separated = true,
    this.tail,
  });

  final int index;
  final int count;

  /// 下面那段（整張卡的最後一段）正在拉開或收起。
  final GroupedTail? tail;
  final Widget child;
  final double separatorIndent;
  final bool separated;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final first = index == 0;
    final last = index == count - 1;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
      child: ClipRRect(
        clipper: _SliceClip(first: first, last: last, tail: tail),
        child: CustomPaint(
          painter: _SliceSurface(
            color: chrome.groupedSurface,
            bleed: last ? 0 : _sliceBleed,
          ),
          child: Material(
            type: MaterialType.transparency,
            animationDuration: _textStyleChange,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!first && separated && child is! GroupedTailRow)
                  InsetSeparator(indent: separatorIndent),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 一段的底色多往下畫的高度，由下一段蓋住：列常停在半個像素上，兩段各自
/// 收在邊上的話，接縫會透出頁面底色，變成一條淡淡的線。
const double _sliceBleed = 1;

/// 頭、尾裁圓角；和別段相接的那一邊往外放，不裁到接縫。
class _SliceClip extends CustomClipper<RRect> {
  _SliceClip({required this.first, required this.last, this.tail})
    : super(reclip: tail?.moving);

  final bool first;
  final bool last;
  final GroupedTail? tail;

  @override
  RRect getClip(Size size) {
    const corner = Radius.circular(AppGrouped.radius);
    // 尾巴比圓角還矮時，圓角有一截落在這一段上：照整張卡的下緣裁，拉開的第
    // 一格與收完的最後一格都不會變成直角。
    final below = tail?.height;
    final rounded = last || below != null;
    return RRect.fromLTRBAndCorners(
      0,
      // 尾巴還沒拉開、比圓角還矮時，圓角照樣是完整的弧，不被壓扁。
      first ? 0 : (last ? -AppGrouped.radius : -_sliceBleed),
      size.width,
      size.height + (last ? 0 : below ?? _sliceBleed),
      topLeft: first ? corner : Radius.zero,
      topRight: first ? corner : Radius.zero,
      bottomLeft: rounded ? corner : Radius.zero,
      bottomRight: rounded ? corner : Radius.zero,
    );
  }

  @override
  bool shouldReclip(_SliceClip oldClipper) =>
      oldClipper.first != first ||
      oldClipper.last != last ||
      oldClipper.tail != tail;
}

class _SliceSurface extends CustomPainter {
  const _SliceSurface({required this.color, required this.bleed});

  final Color color;
  final double bleed;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(
    Rect.fromLTRB(0, 0, size.width, size.height + bleed),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(_SliceSurface oldDelegate) =>
      oldDelegate.color != color || oldDelegate.bleed != bleed;
}

/// 從 [indent] 起畫的髮絲分隔線；分組卡片與平鋪清單（搜尋結果、發現書籍）
/// 的列間共用。
class InsetSeparator extends StatelessWidget {
  const InsetSeparator({super.key, required this.indent});

  final double indent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsetsDirectional.only(start: indent),
      child: SizedBox(
        width: double.infinity,
        height: AppGlass.hairline,
        child: ColoredBox(color: AppChrome.of(context).separator),
      ),
    );
  }
}

/// 分組卡片內的一列；[GroupedSection] 依 [hasLeading] 決定分隔線縮排。
/// 包裝 [GroupedRow] 的元件（開關列、勾選列、頁面私有的列）實作此介面。
abstract interface class GroupedRowLike {
  /// 是否帶列首圖示。
  bool get hasLeading;
}

/// 帶控制元件的列：開關、打勾、分段、步進。
abstract interface class GroupedControlRow {}

/// 穿過常見外框找出列本身，判斷是不是帶控制元件的列。
bool groupedRowHasControl(Widget widget) => switch (widget) {
  GroupedControlRow() => true,
  GroupedContent(:final child) => groupedRowHasControl(child),
  SwipeActions(:final child) => groupedRowHasControl(child),
  KeyedSubtree(:final child) => groupedRowHasControl(child),
  ProxyWidget(:final child) => groupedRowHasControl(child),
  SingleChildRenderObjectWidget(:final child?) => groupedRowHasControl(child),
  _ => false,
};

/// 一定要在最外層的列外框（能拖的列）：攤成一列一項時（[GroupedSection.sliced]）
/// 卡片的那一段包在它裡面，拿起、讓位時整段卡片跟著列走。
abstract interface class GroupedRowHost {
  /// 同一個外框，裡面的列換成 [wrap] 包過的。
  Widget wrapRow(Widget Function(Widget row) wrap);
}

/// 穿過常見外框（滑動動作、key、單子元件）找出列本身，判斷是否帶列首圖示。
bool groupedRowHasLeading(Widget widget) => switch (widget) {
  GroupedRowLike row => row.hasLeading,
  SwipeActions(:final child) => groupedRowHasLeading(child),
  KeyedSubtree(:final child) => groupedRowHasLeading(child),
  ProxyWidget(:final child) => groupedRowHasLeading(child),
  SingleChildRenderObjectWidget(:final child?) => groupedRowHasLeading(child),
  _ => false,
};

/// 說明文件的段落標題文字（[GroupedSection.header]）。
class GroupedSectionHeader extends StatelessWidget {
  const GroupedSectionHeader(this.text, {super.key});

  final String text;

  /// 組標題的字樣；骨架照同一份字樣量組標題的高度。
  static TextStyle textStyle(BuildContext context) =>
      AppTextStyles.uiSm.copyWith(
        color: AppChrome.of(context).sectionText,
        fontWeight: FontWeight.w400,
      );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: UiText(text, style: textStyle(context)),
    );
  }
}

/// 卡片內的自由內容（數值步進器、色票、預覽等），套用列的內距。
class GroupedContent extends StatelessWidget {
  const GroupedContent({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(
      horizontal: AppGrouped.rowPadding,
      vertical: AppSpacing.md,
    ),
  });

  /// 數值步進列自己有上下高度，只補左右。
  static const EdgeInsets stepperPadding = EdgeInsets.symmetric(
    horizontal: AppGrouped.rowPadding,
  );

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Padding(padding: padding, child: child);
  }
}
