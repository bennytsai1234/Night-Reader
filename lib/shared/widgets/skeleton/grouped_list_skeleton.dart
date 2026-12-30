/// @docImport 'package:flutter/rendering.dart';
/// @docImport 'sliver_skeleton_switcher.dart';
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../theme/app_tokens.dart';
import '../text/drag_overflow_text.dart';
import '../lists/grouped_list.dart';
import '../loading_spinner.dart';
import 'skeleton.dart';
import 'skeleton_text.dart';
import '../hit_slop.dart';
import '../lists/swipe_actions.dart';

/// 分組清單裡自己給骨架樣子的一項：一般的列與組已經認得（[GroupedItemShape.of]），
/// 頁面自己的區塊（風格卡、色票列、分段控制、輸入框）實作這個介面，照元件
/// build 用的同一份版面常數與字樣，在 `width` 裡真的把字排出來。
abstract interface class GroupedSkeletonItem {
  GroupedItemShape skeletonShape(BuildContext context, {required double width});
}

/// 分組清單進場時的骨架（[GroupedListView]、[GroupedSheetContent]，ADR 0029）：
/// 每一行字一條、每個圖示、圖片、開關與色塊（列首圖示方塊、數值膠囊）一塊，
/// 卡片照卡片的範圍鋪底色；整個畫面的骨架只用一個 [SkeletonShapes]。
///
/// 每一項照元件本身算（[of]），不靠上次畫面的紀錄：第一次進一頁、換了字級
/// 或寬度，骨架都和換上的內容一樣。
@immutable
class GroupedItemShape {
  const GroupedItemShape(
    this.height, {
    this.width,
    this.card,
    this.rowHeights,
    this.marks = const [],
  });

  /// 這一項的總高，含組上方的間距與組標題。
  final double height;

  /// 不撐滿可用寬度的元件（列首、右側控件、組標題右側的按鈕）本身的寬；
  /// 撐滿的為 null。
  final double? width;

  /// 分組卡片每一列的高度；骨架底下還沒輪到的列照它佔位。
  final List<double>? rowHeights;

  /// 卡片的範圍（相對這一項）；不是分組卡片時為 null。
  final Rect? card;

  /// 字、圖示與色塊的位置（相對這一項）。
  final List<SkeletonShape> marks;

  /// 形狀與內容共用內距，不能只把骨架撐高而漏掉內容的留白。
  GroupedItemShape padded(EdgeInsets padding) => GroupedItemShape(
    height + padding.vertical,
    width: switch (width) {
      final width? => width + padding.horizontal,
      null => null,
    },
    card: card?.shift(padding.topLeft),
    rowHeights: rowHeights,
    marks: marksAt(padding.topLeft),
  );

  /// 每個形狀平移 [offset] 後的位置。
  List<SkeletonShape> marksAt(Offset offset) => [
    for (final mark in marks) mark.shift(offset),
  ];

  /// 放在 [width] 寬、置中排的 [Column] 裡：照自己的寬度擺在中間。
  GroupedItemShape centeredIn(double width) => GroupedItemShape(
    height,
    width: width,
    marks: marksAt(Offset((width - this.width!) / 2, 0)),
  );

  /// [text] 以 [style] 排在最寬 [width] 裡的樣子：和 [Text] 一樣先合併
  /// [context] 的預設字樣，照系統字級、行高規則（與 [strutStyle]）和語系排；
  /// 高度是那段字的高度，[GroupedItemShape.width] 是排出來的寬（照字的
  /// 寬度，[fill] 時撐滿 [width]，和父層給了固定寬度的 [Text] 一樣，
  /// [textAlign] 在這個寬度裡對齊）。每一行一條，和那一行字一樣寬、字號
  /// 一樣高，對著那一行字的中線。放不下時照 [DragOverflowText] 的排法
  /// （最後一行可拖、撐滿 [width]）；[ellipsized] 給輸入框裡的字、提示字與
  /// 一般的 [Text]，它們照原本的規則截斷。
  static GroupedItemShape text(
    BuildContext context,
    String text, {
    required TextStyle style,
    required double width,
    int? maxLines,
    TextAlign textAlign = TextAlign.start,
    StrutStyle? strutStyle,
    bool fill = false,
    bool ellipsized = false,
  }) => _paragraph(
    context,
    skeletonTextSpan(context, text: text, style: style),
    width: width,
    maxLines: maxLines,
    textAlign: textAlign,
    strutStyle: strutStyle,
    fill: fill,
    ellipsized: ellipsized,
  );

  /// 同 [text]，給 [Text.rich] 這種一段裡有幾種字樣的字。
  static GroupedItemShape rich(
    BuildContext context,
    InlineSpan span, {
    required double width,
    int? maxLines,
  }) => _paragraph(
    context,
    skeletonTextSpan(context, child: span),
    width: width,
    maxLines: maxLines,
  );

  /// [text] 照 [Text] 的方式排在最寬 [maxWidth] 裡的大小（見 [text]）。
  static Size textSize(
    BuildContext context,
    String text, {
    required TextStyle style,
    required double maxWidth,
    int? maxLines,
  }) {
    // 只要大小：不找每一行的筆畫範圍，少掉三成的時間。
    final shape = _paragraph(
      context,
      skeletonTextSpan(context, text: text, style: style),
      width: maxWidth,
      maxLines: maxLines,
      marked: false,
    );
    return Size(shape.width!, shape.height);
  }

  /// 正在 [sizesOnly] 裡。
  static bool get onlySizes => _onlySizes;
  static bool _onlySizes = false;

  /// [measure] 裡只要大小：字照樣排，不逐行找筆畫的範圍（[marks] 是空的）。替晚建
  /// 的列佔位、列自己擺字時用；[measure] 要當場算完。
  static T sizesOnly<T>(T Function() measure) {
    final outer = _onlySizes;
    _onlySizes = true;
    try {
      return measure();
    } finally {
      _onlySizes = outer;
    }
  }

  /// 輸入框裡的 [text] 多高：每一行一樣高，照輸入框的方式只看 [style]，不併
  /// 預設字樣。量過的記著，同字級的框共用。
  static double strutHeight(
    BuildContext context,
    String text, {
    required TextStyle style,
    double width = double.infinity,
  }) {
    final root = _withoutColor(TextSpan(text: text, style: style));
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final key = ('strut', root, width, scaler, direction);
    final shapes = _ParagraphShapes.instance;
    if (shapes.get(key) case final shape?) return shape.height;
    final painter = TextPainter(
      text: root,
      strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
      textScaler: scaler,
      textDirection: direction,
    )..layout(maxWidth: width);
    final height = painter.height;
    painter.dispose();
    return shapes.put(key, GroupedItemShape(height)).height;
  }

  /// 執行 [measure]，新排的字到 [paragraphs] 段就停（null 是不限）：清單裡剩下的列先記 0。
  /// 排過的都記著，下一格再量一次就從停下的地方接著排。
  static ({T value, bool complete, int measured}) measureSome<T>(
    int? paragraphs,
    T Function() measure,
  ) {
    final shapes = _ParagraphShapes.instance;
    final before = shapes.laidOut;
    shapes.room = paragraphs;
    try {
      final value = measure();
      return (
        value: value,
        complete: !shapes.isFull,
        measured: shapes.laidOut - before,
      );
    } finally {
      shapes.room = null;
    }
  }

  /// [measureSome] 的段數用完了。
  static bool get isFull => _ParagraphShapes.instance.isFull;

  @visibleForTesting
  static int get paragraphsLaidOut => _ParagraphShapes.instance.laidOut;

  @visibleForTesting
  static void forgetParagraphs() => _ParagraphShapes.instance._shapes.clear();

  /// [root] 是 [Text] 交給 [RenderParagraph] 的那一層（已合併預設字樣）。
  static GroupedItemShape _paragraph(
    BuildContext context,
    TextSpan root, {
    required double width,
    int? maxLines,
    TextAlign textAlign = TextAlign.start,
    StrutStyle? strutStyle,
    bool fill = false,
    bool ellipsized = false,
    bool marked = true,
  }) {
    final defaults = DefaultTextStyle.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final maxWidth = math.max(0.0, width);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final key = (
      _withoutColor(root),
      maxWidth,
      maxLines,
      textAlign,
      strutStyle,
      fill,
      ellipsized,
      scaler,
      direction,
      defaults.textHeightBehavior,
      locale,
    );
    final shapes = _ParagraphShapes.instance;
    final marks = marked && !_onlySizes;
    // 量過每一行的也有大小。
    if (shapes.get((key, true)) case final shape?) return shape;
    if (!marks) {
      if (shapes.get((key, false)) case final shape?) return shape;
    }
    return shapes.put(
      (key, marks),
      _layoutParagraph(
        root,
        maxWidth: maxWidth,
        maxLines: maxLines,
        textAlign: textAlign,
        strutStyle: strutStyle,
        fill: fill,
        ellipsized: ellipsized,
        scaler: scaler,
        direction: direction,
        textHeightBehavior: defaults.textHeightBehavior,
        locale: locale,
        marked: marks,
      ),
    );
  }

  /// 顏色不影響排版：換配色時沿用量過的，不必整頁重量一次。
  static TextSpan _withoutColor(TextSpan root) {
    final style = root.style;
    if (style == null || style.foreground != null) return root;
    return TextSpan(
      text: root.text,
      children: root.children,
      style: style.copyWith(color: const Color(0xFF000000)),
    );
  }

  static GroupedItemShape _layoutParagraph(
    TextSpan root, {
    required double maxWidth,
    required int? maxLines,
    required TextAlign textAlign,
    required StrutStyle? strutStyle,
    required bool fill,
    required bool ellipsized,
    required TextScaler scaler,
    required TextDirection direction,
    required TextHeightBehavior? textHeightBehavior,
    required Locale? locale,
    required bool marked,
  }) {
    final painter =
        TextPainter(
          text: root,
          textAlign: textAlign,
          strutStyle: strutStyle,
          textScaler: scaler,
          textDirection: direction,
          textHeightBehavior: textHeightBehavior,
          locale: locale,
          maxLines: maxLines,
          ellipsis: maxLines == null ? null : '…',
        )..layout(
          minWidth: fill && maxWidth.isFinite ? maxWidth : 0,
          maxWidth: maxWidth,
        );
    // 放不下時換上來的字撐滿這一欄（[DragOverflowText]）。
    final dragged = !ellipsized && maxWidth.isFinite;
    final shownWidth = painter.didExceedMaxLines && dragged
        ? maxWidth
        : painter.width;
    final shape = GroupedItemShape(
      painter.height,
      width: shownWidth,
      marks: marked
          ? List.unmodifiable(
              _lineMarks(
                painter,
                scaler.scale(root.style?.fontSize ?? 14),
                maxWidth: dragged ? maxWidth : null,
              ),
            )
          : const [],
    );
    painter.dispose();
    return shape;
  }

  /// [item] 在 [width] 寬的清單（或卡片）裡的樣子：自己給樣子的元件
  /// （[GroupedSkeletonItem]：一般的列、步進列、頁面自己的區塊）照它給的，
  /// 組照組標題、每一列與附註排，常見的外框（內距、[Builder]、
  /// [ValueListenableBuilder]、[Selector]、[FutureBuilder]、滑動動作、點擊範圍）穿過去找裡面的
  /// 元件。組的上緣往下超過 [until] 的列不算（高度記 0）。
  static GroupedItemShape of(
    Widget item, {
    required BuildContext context,
    required double width,
    double until = double.infinity,
  }) {
    final shape = item is GroupedSection
        ? _section(item, context, width, until: until)
        : maybeOf(item, context: context, width: width);
    assert(
      shape != null,
      '${item.runtimeType} 算不出骨架：讓它實作 GroupedSkeletonItem（ADR 0029）',
    );
    return shape ?? const GroupedItemShape(0);
  }

  /// 同 [of]；認不出的元件傳回 null。
  static GroupedItemShape? maybeOf(
    Widget item, {
    required BuildContext context,
    required double width,
  }) {
    GroupedItemShape? inner(
      Widget child, [
      EdgeInsets inset = EdgeInsets.zero,
    ]) => maybeOf(
      child,
      context: context,
      width: width - inset.horizontal,
    )?.padded(inset);
    return switch (item) {
      final GroupedSkeletonItem shaped => shaped.skeletonShape(
        context,
        width: width,
      ),
      GroupedSection() => _section(item, context, width),
      GroupedContent(:final padding, :final child) => inner(
        child,
        padding.resolve(Directionality.of(context)),
      ),
      Padding(:final padding, :final child?) => inner(
        child,
        padding.resolve(Directionality.of(context)),
      ),
      SizedBox(:final height?, child: null) => GroupedItemShape(height),
      DragOverflowText(
        child: Text(
          :final data?,
          :final style,
          :final maxLines,
          :final textAlign,
        ),
      ) =>
        GroupedItemShape.text(
          context,
          data,
          style: style ?? const TextStyle(),
          width: width,
          maxLines: maxLines,
          textAlign: textAlign ?? TextAlign.start,
          fill: true,
        ),
      // 一般的字放不下時照 [Text] 的截斷畫。
      Text(:final data?, :final style, :final maxLines, :final textAlign) ||
      SelectableText(
        :final data?,
        :final style,
        :final maxLines,
        :final textAlign,
      ) => GroupedItemShape.text(
        context,
        data,
        style: style ?? const TextStyle(),
        width: width,
        maxLines: maxLines,
        textAlign: textAlign ?? TextAlign.start,
        fill: true,
        ellipsized: true,
      ),
      // 置中的小元件（轉圈）照它本身的大小放在中間。
      Center(:final child?) => switch (groupedPartShape(child, context)) {
        final part => GroupedItemShape(
          part.height,
          marks: part.marksAt(Offset((width - part.width!) / 2, 0)),
        ),
      },
      Builder(:final builder) => inner(builder(context)),
      // 骨架和 FutureBuilder 第一次建時一樣，都還在等。
      FutureBuilder(initialData: null) => inner(_buildFuture(item, context)),
      // builder 的參數型別是 T，從 ValueListenableBuilder<Object?> 取用會被
      // 型別檢查擋下，改成動態呼叫。
      ValueListenableBuilder() => inner(_buildListenable(item, context)),
      Selector0() => inner(_buildSelector(item, context)),
      KeyedSubtree(:final child) ||
      HitSlop(child: final child?) ||
      SwipeActions(:final child) ||
      Semantics(child: final child?) ||
      MergeSemantics(child: final child?) ||
      RepaintBoundary(child: final child?) => inner(child),
      _ => null,
    };
  }

  static Widget _buildListenable(Widget builder, BuildContext context) {
    final dynamic widget = builder;
    return widget.builder(context, widget.valueListenable.value, widget.child)
        as Widget;
  }

  /// [Selector] 的 `child` 不公開，拿不到；清單裡的列都沒有用。
  static Widget _buildSelector(Widget builder, BuildContext context) {
    final dynamic widget = builder;
    return widget.builder(context, widget.selector(context), null) as Widget;
  }

  /// 沒有資料的等待狀態用 `AsyncSnapshot<Never>`，任何 T 的 builder 都收。
  static Widget _buildFuture(Widget builder, BuildContext context) {
    final dynamic widget = builder;
    return widget.builder(context, const AsyncSnapshot<Never>.waiting())
        as Widget;
  }

  /// 段落標題與卡片裡的每一列（列與列之間一條髮絲線），和
  /// [GroupedSection.build] 排的一樣。
  static GroupedItemShape _section(
    GroupedSection section,
    BuildContext context,
    double width, {
    double until = double.infinity,
  }) {
    final margin = section
        .marginOf(context)
        .resolve(Directionality.of(context));
    final left = margin.left;
    final right = width - margin.right;
    final marks = <SkeletonShape>[];

    var top = section.topGap;
    if (section.header case final text?) {
      final header = GroupedItemShape.text(
        context,
        text,
        style: GroupedSectionHeader.textStyle(context),
        width: right - left - AppGrouped.rowPadding * 2,
      );
      marks.addAll(header.marksAt(Offset(left + AppGrouped.rowPadding, top)));
      top += header.height + AppGrouped.sectionGap;
    }
    final cardTop = top;
    final rowHeights = <double>[];
    for (final (index, child) in section.children.indexed) {
      // 畫面底以下的列骨架畫不到，也不排隊等（和組一起建），不必算。
      if (top >= until || isFull) {
        rowHeights.add(0);
        continue;
      }
      if (index > 0) top += AppGlass.hairline;
      final row = of(child, context: context, width: right - left);
      rowHeights.add(row.height);
      marks.addAll(row.marksAt(Offset(left, top)));
      top += row.height;
    }
    final card = Rect.fromLTRB(left, cardTop, right, top);
    return GroupedItemShape(
      top,
      card: card,
      rowHeights: rowHeights,
      marks: marks,
    );
  }
}

/// 列首、右側控件與組標題右側按鈕這類不撐滿的小元件的骨架，
/// [GroupedItemShape.width] 是它佔的寬：圖示方塊、開關整塊，圖示是和字形
/// 一樣大的方塊，定了大小的 [SizedBox] 照它的大小、裡面的圖示或色塊置中；
/// 其他的元件實作 [GroupedSkeletonItem] 並給出寬度。
GroupedItemShape groupedPartShape(Widget widget, BuildContext context) {
  GroupedItemShape box(Size size, BorderRadius radius) => GroupedItemShape(
    size.height,
    width: size.width,
    marks: [SkeletonShape(Offset.zero & size, radius: radius)],
  );
  switch (widget) {
    case final GroupedSkeletonItem shaped:
      final shape = shaped.skeletonShape(context, width: double.infinity);
      if (shape.width != null) return shape;
    case GroupedIconTile():
      return box(
        const Size.square(AppGrouped.iconTile),
        BorderRadius.circular(AppGrouped.iconTileRadius),
      );
    case GroupedSwitch():
      return box(
        const Size(GroupedSwitch.trackWidth, GroupedSwitch.trackHeight),
        AppRadius.pillShape,
      );
    case Icon(:final size):
      return groupedGlyphShape(size ?? IconTheme.of(context).size ?? 24);
    case Text(:final data?, :final style, :final maxLines):
      return GroupedItemShape.text(
        context,
        data,
        style: style ?? const TextStyle(),
        width: double.infinity,
        maxLines: maxLines,
      );
    // 限寬的字（右側的狀態文字）照最寬的寬度排。
    case ConstrainedBox(
      :final constraints,
      child: Text(:final data?, :final style, :final maxLines),
    ):
      return GroupedItemShape.text(
        context,
        data,
        style: style ?? const TextStyle(),
        width: constraints.maxWidth,
        maxLines: maxLines,
      );
    // 轉圈沒給大小時照直徑畫；給了大小時外框是給的大小、轉圈照直徑置中。
    case LoadingSpinner(:final size):
      final spinner = box(
        const Size.square(_spinnerSize),
        BorderRadius.circular(_spinnerSize / 2),
      );
      if (size == null) return spinner;
      final inset = (size - _spinnerSize) / 2;
      return GroupedItemShape(
        size,
        width: size,
        marks: spinner.marksAt(Offset(inset, inset)),
      );
    case SizedBox(:final width?, :final height, :final child):
      final inner = switch (child) {
        null => null,
        DecoratedBox(:final BoxDecoration decoration)
            when decoration.color != null =>
          box(
            Size(width, height ?? 0),
            decoration.shape == BoxShape.circle
                ? BorderRadius.circular(math.min(width, height ?? 0) / 2)
                : decoration.borderRadius?.resolve(
                        Directionality.of(context),
                      ) ??
                      BorderRadius.zero,
          ),
        _ => groupedPartShape(child, context),
      };
      final size = Size(width, height ?? inner?.height ?? 0);
      return GroupedItemShape(
        size.height,
        width: size.width,
        marks: [
          ...?inner?.marksAt(
            Offset(
              (size.width - inner.width!) / 2,
              (size.height - inner.height) / 2,
            ),
          ),
        ],
      );
    default:
  }
  assert(
    false,
    '${widget.runtimeType} 算不出骨架：讓它實作 GroupedSkeletonItem 並給出寬度'
    '（ADR 0029）',
  );
  return const GroupedItemShape(0, width: 0);
}

/// [LoadingSpinner] 沒給大小時的直徑。
const double _spinnerSize = LoadingSpinner.defaultSize;

/// [Icon] 的骨架：字形撐滿 [size] 見方（[Icon] 的行高是 1），畫成和字條
/// 一樣圓角的方塊。
GroupedItemShape groupedGlyphShape(double size) => GroupedItemShape(
  size,
  width: size,
  marks: [
    SkeletonShape(
      Rect.fromLTWH(0, 0, size, size),
      radius: BorderRadius.circular(size / 4),
    ),
  ],
);

/// 整個清單的骨架：從 [top] 起依序畫 [shapes]，畫到畫面底就停。
class GroupedListSkeleton extends StatelessWidget {
  const GroupedListSkeleton({
    super.key,
    required this.shapes,
    required this.top,
    required this.cardFill,
  });

  final List<GroupedItemShape> shapes;
  final double top;
  final Color cardFill;

  @override
  Widget build(BuildContext context) {
    return SkeletonShapes(
      height: 0,
      shapes: (size) {
        final out = <SkeletonShape>[];
        var y = top;
        for (final shape in shapes) {
          if (y >= size.height) break;
          final offset = Offset(0, y);
          if (shape.card case final card?) {
            out.add(
              SkeletonShape(
                card.shift(offset),
                radius: AppGrouped.cardRadius,
                fill: cardFill,
              ),
            );
          }
          out.addAll(shape.marksAt(offset));
          y += shape.height;
        }
        return out;
      },
    );
  }
}

/// 排過的字的樣子（[GroupedItemShape._paragraph]），照排的條件記住最近用過的
/// 幾百段：同一段字在同一頁的骨架、佔位高度裡常排好幾次，資料到之前先排好
/// （[SliverSkeletonSwitcher.prepare]）的那一次也在這裡等著被用。系統字型換了
/// （裝好下載的字型）全部作廢。
class _ParagraphShapes {
  _ParagraphShapes._() {
    PaintingBinding.instance.systemFonts.addListener(_shapes.clear);
  }

  static final _ParagraphShapes instance = _ParagraphShapes._();

  static const int _capacity = 256;

  /// 還能新排幾段（[GroupedItemShape.measureSome]）；null 是不限。
  int? room;
  bool get isFull => (room ?? 1) <= 0;

  /// 一共排過幾段。
  int laidOut = 0;

  final Map<Object, GroupedItemShape> _shapes = {};

  GroupedItemShape? get(Object key) {
    final shape = _shapes.remove(key);
    if (shape != null) _shapes[key] = shape;
    return shape;
  }

  GroupedItemShape put(Object key, GroupedItemShape shape) {
    laidOut++;
    final left = room;
    if (left != null) room = left - 1;
    _shapes[key] = shape;
    if (_shapes.length > _capacity) _shapes.remove(_shapes.keys.first);
    return shape;
  }
}

/// 一段字每一行的佔位條：照排出來的筆畫範圍（[skeletonTextLines]），高度是
/// 字號，對齊那一行的中線。圖示也是一個字，畫成和字形一樣大的圓角方塊。
/// [fontSize] 是這段字根層縮放後的字號。
List<SkeletonShape> _lineMarks(
  TextPainter painter,
  double fontSize, {
  double? maxWidth,
}) => [
  for (final line in skeletonTextLines(painter, maxWidth: maxWidth))
    _lineMark(line, fontSize, math.max(painter.width, line.right)),
];

SkeletonShape _lineMark(Rect line, double fontSize, double maxWidth) {
  final height = math.min(fontSize, line.height);
  // 至少畫成方塊（單一個字或圖示），但不超出這段字的寬。
  final width = math.min(math.max(line.width, height), maxWidth);
  return SkeletonShape(
    Rect.fromLTWH(line.left, line.center.dy - height / 2, width, height),
    radius: BorderRadius.circular(height / 4),
  );
}
