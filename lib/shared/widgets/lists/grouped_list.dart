import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/chinese/ui_language.dart';
import '../../layout/readable_width.dart';
import '../../navigation/app_page_transition.dart';
import '../../navigation/still_work.dart';
import '../../navigation/transition_settled.dart';
import '../../theme/theme_when_shown.dart';
import '../../theme/app_chrome.dart';
import '../../theme/app_tokens.dart';
import '../glass/glass.dart';
import '../skeleton/cover_reveal.dart';
import '../skeleton/grouped_list_skeleton.dart';
import '../skeleton/skeleton.dart';
import '../text/steady_text_style.dart';
import 'drag_reorder.dart';
import 'grouped_section.dart';

export 'grouped_help_row.dart';
export 'grouped_row.dart';
export 'grouped_section.dart';
export 'grouped_text_field_row.dart';

/// 分組清單頁面的捲動容器：分組底色、底部讓出系統區與浮動分頁列。
///
/// 第一項從哪裡開始見 [topOf]，第一組的上方間距見 [itemsOf]；各頁不用替
/// 第一組另給 `topGap`。自己畫骨架的頁面（例如書源登入）也照這兩個排。
///
/// 每個子元件（通常是一組 [GroupedSection]）是清單的一項，捲到才建；可能有
/// 上百列的組給 [GroupedSection.sliced]，一列一項，只建畫面附近的列。
///
/// 掛上時頁面還在進場（推入的頁面），先只畫骨架（[GroupedListSkeleton]，
/// 整個畫面一個元件），換頁的第一格不建任何一列；進場播完的下一格才在骨架
/// 底下建：組標題與卡片外框先建，畫面裡的列一格一列（[CoverRevealSlot]），
/// 都建好再照骨架換場換成內容
/// （ADR 0029）。畫面下面三個畫面以內的列，換場播完後趁畫面靜止一格建一列、
/// 留著（[_Prebuild]），手指捲過去時不必在那一幀整組建出來（ADR 0037
/// 策略四）。不是在進場中掛上的（分頁、已經在畫面上的頁面）直接建內容。
class GroupedListView extends StatelessWidget {
  const GroupedListView({
    super.key,
    required this.children,
    this.controller,
    this.bottomPadding = AppGrouped.sectionGap,
    this.physics,
    this.ready = true,
    this.loadingLabel,
    this.empty,
    this.paintsRowsAhead = false,
  });

  final List<Widget> children;

  /// [children] 是不是讀好的內容。推入時就準備好的，進場骨架照 [children]
  /// 畫；推入時還沒準備好的，不知道會有哪些列，骨架留白，準備好、進場播完直接換場成內容。只影響推入
  /// 頁面的進場，已在畫面上的清單直接顯示內容。資料到了要沿用同一個
  /// [GroupedListView]（只改 ready 與 [children]）：換成別的元件，進場會
  /// 整個重建、不換場。
  final bool ready;

  /// 還沒 [ready] 時螢幕閱讀器讀的話（例如「正在載入更新紀錄」）。給了的話
  /// 這段期間 [children] 不讀出來。
  final String? loadingLabel;

  /// 進場時每一列建好就在骨架底下先畫（[SkeletonSwitcher.paintsUnderSkeleton]）。
  final bool paintsRowsAhead;

  /// 讀完沒有項目時，沿用清單的進場換場。
  final Widget? empty;
  final ScrollController? controller;
  final double bottomPadding;
  final ScrollPhysics? physics;

  /// 清單第一項的上緣，從清單頂端算：系統留的上方內距。頁面的內容延伸到
  /// [GlassNavHeader] 底下時，這段內距已經包含頁首與它下緣的淡出，第一項
  /// 剛好接在淡出的下面。
  static double topOf(BuildContext context) =>
      MediaQuery.paddingOf(context).top;

  /// 清單的項目：第一項是一組時換成上方間距 0 的同一組，頁首到第一組只有
  /// [topOf] 那一段；骨架與內容都照換過的項目排。
  static List<Widget> itemsOf(List<Widget> children) => [
    for (final (i, child) in children.indexed)
      i == 0 && child is GroupedSection ? child.withTopGap(0) : child,
  ];

  @override
  Widget build(BuildContext context) {
    final mediaPadding = MediaQuery.paddingOf(context);
    final padding =
        EdgeInsets.only(
          top: topOf(context),
          bottom: mediaPadding.bottom + bottomPadding,
        ) +
        ReadableWidth.insetOf(context);
    final items = itemsOf(children);
    final placeholder = !ready && loadingLabel != null;
    // 準備好前後都是同一串元件，只改屬性，進場的狀態才留得住。
    return Semantics(
      liveRegion: placeholder,
      label: placeholder
          ? UiLanguageText.convertNullable(context, loadingLabel)
          : null,
      child: ExcludeSemantics(
        excluding: placeholder,
        // 頁面底層的 [Material] 換配色時把預設字樣漸變 0.2 秒；骨架量字讀
        // 預設字樣，不隔開的話整份清單每一幀重建。
        child: SteadyTextStyle(
          child: _GroupedEntrance(
            items: items,
            ready: ready,
            paintsAhead: paintsRowsAhead,
            padding: padding,
            background: AppChrome.of(context).groupedBackground,
            // 包一層重畫邊界：畫面外的列建好時清單重新排版，畫面上的圖層照舊
            // （[_Prebuild]）。
            builder: (context, items) => ready && items.isEmpty && empty != null
                ? empty!
                : RepaintBoundary(
                    child: _PrebuildCacheExtent(
                      builder: (context, cacheExtent) {
                        final list = DragReorder.hasSlices(context)
                            ? _DragListView.new
                            : ListView.new;
                        return list(
                          controller: controller,
                          physics: physics,
                          padding: padding,
                          scrollCacheExtent: cacheExtent,
                          children: items,
                        );
                      },
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _DragListView extends ListView {
  _DragListView({
    super.controller,
    super.physics,
    super.padding,
    super.scrollCacheExtent,
    required super.children,
  });

  @override
  Widget buildChildLayout(BuildContext context) =>
      DragReorderSliverList(delegate: childrenDelegate);
}

/// 頁面與面板共用的進場：先骨架、進場播完才在骨架底下逐列建立，再一次
/// 換成內容。[builder] 照原本的捲動方式與內距排 [items]（還在排隊的項目
/// 換成佔位）；面板以 [StackFit.loose] 照內容的高度收縮。
class _GroupedEntrance extends StatefulWidget {
  const _GroupedEntrance({
    required this.items,
    required this.padding,
    required this.background,
    required this.builder,
    this.ready = true,
    this.paintsAhead = false,
    this.entrance = false,
    this.fit = StackFit.expand,
  });

  final List<Widget> items;
  final bool ready;

  /// 見 [GroupedListView.paintsRowsAhead]。
  final bool paintsAhead;

  /// 見 [GroupedSheetContent.entrance]。
  final bool entrance;
  final EdgeInsets padding;
  final Color background;
  final Widget Function(BuildContext context, List<Widget> items) builder;
  final StackFit fit;

  @override
  State<_GroupedEntrance> createState() => _GroupedEntranceState();
}

/// 閱讀器面板這類照內容收縮的底部面板的捲動內容：和 [GroupedListView]
/// 一樣滑入時先只畫骨架，滑到位才逐列建立；骨架的高度照每一項的樣子算
/// （[GroupedItemShape.of]），換成內容時面板高度不變。
class GroupedSheetContent extends StatelessWidget {
  const GroupedSheetContent({
    super.key,
    required this.children,
    required this.padding,
    required this.background,
    this.entrance = false,
  });

  final List<Widget> children;
  final EdgeInsets padding;
  final Color background;

  /// 這是面板打開時的內容，只是比滑入晚掛上：滑入已經播完也照樣先畫骨架，
  /// 不把整個內容擠在一格建完。面板開著途中才換上的內容不給，直接畫。
  final bool entrance;

  @override
  Widget build(BuildContext context) => _GroupedEntrance(
    items: GroupedListView.itemsOf(children),
    padding: padding,
    background: background,
    entrance: entrance,
    fit: StackFit.loose,
    builder: (context, items) => SingleChildScrollView(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: items,
      ),
    ),
  );
}

/// 分組清單的進場在哪一段。
enum _EntranceStage {
  /// 不是在進場中掛上的：直接畫內容。
  direct,

  /// 掛上時所在的頁面還在進場：只畫骨架，不建任何一列。
  entering,

  /// 進場播完的下一格起：資料好了就在骨架底下建好、換場；沒好骨架照舊。
  entered,

  /// 骨架換成內容了：骨架用不到，樣子不再照寬度、字級重算。
  revealed,
}

bool _isSliced(Widget item) => item is GroupedSection && item.sliced;

/// 換配色的蓋圖蓋著時，一格換幾列、最多分幾格：圓等全部換完才開始暈開，
/// 分太多格會慢一拍才動。
const int _themeBatchRows = 4;

class _GroupedEntranceState extends State<_GroupedEntrance> {
  /// 第一次 [didChangeDependencies] 定下；走過骨架這條路的之後一直走它
  /// （換掉會讓內容重建）。
  _EntranceStage? _stage;

  /// 整組在畫面外的列，換場播完才建。
  late final _Prebuild _prebuild = _Prebuild(paintsAhead: widget.paintsAhead);

  /// 掛上時就準備好了：骨架照當時的項目畫；沒準備好的骨架留白，載入中不
  /// 因為資料到了才長出骨架（[GroupedListView.ready]）。
  List<GroupedItemShape>? _entranceShapes;

  @override
  void dispose() {
    _prebuild.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stage != null) return;
    if (!widget.ready) _entranceShapes = const [];
    final route = pageRouteOf(context);
    final entering =
        widget.entrance ||
        route != null &&
            (route.offstage || !(route.animation?.isCompleted ?? true));
    _stage = entering ? _EntranceStage.entering : _EntranceStage.direct;
    if (!entering) return;
    TransitionSettled.entered(context).then((_) async {
      // 進場最後一格之後再開始建內容，不和換頁擠在同一格。
      await SchedulerBinding.instance.endOfFrame;
      if (mounted) setState(() => _stage = _EntranceStage.entered);
    });
  }

  /// 上一次算好的樣子，以及算的時候的寬度、字級與項目。
  List<GroupedItemShape>? _cached;
  ({double width, double bottom, double scale, List<Widget> items, bool ready})?
  _cachedFor;

  /// 每一項的樣子（[GroupedItemShape.of]）。骨架還在時，寬度、高度、字級或
  /// 項目數變了才重算；換成內容後只有項目數變了（例如多出測試結果）才補算，
  /// 鍵盤升降、頁面重建都不再重排骨架的字：骨架照第一次的樣子畫
  /// （[_entranceShapes]），之後的高度只給還沒建的列佔位。面板的高度就是
  /// 骨架的高度，項目換了就重算，每一項照它本身算，第一次打開就是換上內容
  /// 後的高度。撐滿畫面的頁面只算
  /// 到畫面底（[bottom]，從清單頂端算起）：再下面的骨架畫不到，那些項目也
  /// 不排隊等，和第一個畫面一起建，高度記 0。
  ///
  /// 看不到骨架時分幾幀量（[_paragraphsPerFrame]），沒量完是 null，骨架照舊：
  /// 推入的第一幀新頁還沒畫出來，第二幀停在起點、每一種換頁都看不到它，第三幀
  /// 開始動時已經量完；進場後資料才到的，量完的下一幀才開始建內容。
  List<GroupedItemShape>? _shapes(double width, double top, double bottom) {
    final split = switch (_stage!) {
      _EntranceStage.entering =>
        _measuredFrames > 0 ||
            _cached == null &&
                (_blank || (pageRouteOf(context)?.offstage ?? false)),
      _EntranceStage.entered => widget.ready && !_building,
      _ => false,
    };
    if (!split || widget.fit == StackFit.loose) {
      return _measure(width, top, bottom);
    }
    final (:value, :complete, :measured) = GroupedItemShape.measureSome(
      _paragraphsPerFrame.elementAtOrNull(_measuredFrames),
      () => _measure(width, top, bottom),
    );
    _measuredFrames = complete ? 0 : _measuredFrames + 1;
    if (!complete) _cached = null;
    if (complete &&
        (_stage == _EntranceStage.entering || measured <= _fewParagraphs)) {
      return value;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    return null;
  }

  /// 第一、二幀最多量幾段字，第三幀量完：第一幀還要建頁面本身。字最多的一頁
  /// （閱讀偏好）約 60 段。
  static const List<int> _paragraphsPerFrame = [16, 24];

  /// 已經量了幾幀、還沒量完。
  int _measuredFrames = 0;

  /// 掛上時資料還沒到，骨架一直留白。
  bool get _blank => _entranceShapes?.isEmpty ?? false;

  /// 量這麼少段字，同一幀還能接著建內容。
  static const int _fewParagraphs = 4;

  /// 開始在骨架底下建內容了。
  bool _building = false;

  List<GroupedItemShape> _measure(double width, double top, double bottom) {
    final items = widget.items;
    final scale = MediaQuery.textScalerOf(context).scale(100);
    final cached = _cached;
    final fill = widget.fit != StackFit.loose;
    if (cached != null) {
      final last = _cachedFor!;
      final sameCount = cached.length == items.length;
      final same = _stage == _EntranceStage.revealed
          ? sameCount
          : last.width == width &&
                last.bottom == bottom &&
                last.scale == scale &&
                (identical(last.items, items) ||
                    fill && sameCount && last.ready == widget.ready);
      if (same) return cached;
    }
    _cachedFor = (
      width: width,
      bottom: bottom,
      scale: scale,
      items: items,
      ready: widget.ready,
    );
    final shapes = <GroupedItemShape>[];
    var y = top;
    for (final item in items) {
      if (fill && (y >= bottom || GroupedItemShape.isFull)) {
        shapes.add(const GroupedItemShape(0));
        continue;
      }
      final shape = GroupedItemShape.of(
        item,
        context: context,
        width: width,
        until: fill ? bottom - y : double.infinity,
      );
      shapes.add(shape);
      y += shape.height;
    }
    return _cached = shapes;
  }

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final background = widget.background;
    final stage = _stage!;
    if (stage == _EntranceStage.direct) {
      return ColoredBox(
        color: background,
        child: widget.builder(
          context,
          widget.fit == StackFit.loose
              ? widget.items
              : [
                  for (final item in widget.items)
                    if (item is GroupedSection && item.sliced)
                      ...switch (item.slices()) {
                        (:final lead, :final rows) => [?lead, ...rows],
                      }
                    else
                      item,
                ],
        ),
      );
    }
    final fill = widget.fit != StackFit.loose;
    final entrance = LayoutBuilder(
      builder: (context, constraints) {
        final padding = widget.padding;
        final measured = _shapes(
          constraints.maxWidth - padding.horizontal,
          padding.top,
          constraints.maxHeight,
        );
        final shapes = measured ?? const <GroupedItemShape>[];
        final loading =
            stage == _EntranceStage.entering ||
            !widget.ready ||
            measured == null;
        if (!loading) _building = true;
        // 只有實際視窗裡的列排隊；面板不能借用整個螢幕的高度。
        final visible = <double>[];
        // 每一項的第一列是整份清單的第幾列，先建好的列數照它設上限。
        final firstRow = <int>[];
        // 換配色時每一項第幾批換：一批湊到 [_themeBatchRows] 列。
        final batches = <int>[];
        var batchRows = 0;
        var height = padding.top;
        var rows = 0;
        for (final (i, shape) in shapes.indexed) {
          visible.add(constraints.maxHeight - height);
          height += shape.height;
          firstRow.add(rows);
          final item = widget.items[i];
          final count = item is GroupedSection ? item.children.length : 1;
          rows += count;
          batchRows += count;
          final batch = batches.lastOrNull ?? 1;
          final full = batchRows > count && batchRows > _themeBatchRows;
          if (full) batchRows = count;
          batches.add(
            math.min(batch + (full ? 1 : 0), ThemeWhenShown.pageBatches),
          );
        }
        _prebuild.screens = fill && widget.items.any(_isSliced)
            ? _Prebuild.slicedScreens
            : _Prebuild.sectionScreens;
        final prebuildRows = _prebuild.rowsFor(constraints.maxHeight);
        height += padding.bottom;
        Widget skeleton = Padding(
          padding: EdgeInsets.only(left: padding.left, right: padding.right),
          child: GroupedListSkeleton(
            shapes: measured == null
                ? _entranceShapes ?? const []
                : _entranceShapes ??= shapes,
            top: padding.top,
            cardFill: chrome.groupedSurface,
          ),
        );
        if (widget.fit == StackFit.loose) {
          skeleton = SizedBox(height: height, child: skeleton);
        }
        final content = ColoredBox(
          color: background,
          child: _PrebuildScope(
            prebuild: _prebuild,
            child: NotificationListener<Notification>(
              onNotification: _prebuild.onNotification,
              child: SkeletonSwitcher(
                fit: widget.fit,
                loading: loading,
                waitForCovers: CoverWait.brief,
                backdrop: background,
                paintsUnderSkeleton: widget.paintsAhead,
                // 不重建：換成內容的這一格已經畫好，骨架的樣子下次才用得到。
                // 畫面外的列等換場收掉骨架的那一格畫完、畫面靜止了才建：
                // 和收掉骨架擠在同一格，那一格畫面在變。
                onRevealed: () {
                  _stage = _EntranceStage.revealed;
                  _entranceShapes = null;
                  SchedulerBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _prebuild.start(padding.top);
                  });
                },
                skeleton: skeleton,
                builder: (context) => widget.builder(context, [
                  for (final (i, item) in widget.items.indexed)
                    if (fill && item is GroupedSection && item.sliced)
                      ..._slicedSlots(
                        item,
                        shape: shapes[i],
                        visible: visible[i],
                        prebuildRows: prebuildRows - firstRow[i],
                      )
                    else
                      _GroupedListSlot(
                        key: _slotKey(item),
                        index: i,
                        batch: batches[i],
                        shape: shapes[i],
                        visible: visible[i],
                        // 面板一次排好整個內容，沒有畫面外才建這回事。
                        prebuildRows: fill ? prebuildRows - firstRow[i] : 0,
                        keepAlive: fill,
                        item: item,
                      ),
                ]),
              ),
            ),
          ),
        );
        return fill ? RepaintBoundary(child: content) : content;
      },
    );
    if (!fill) return entrance;
    // 畫面外的列建好時，這裡的 LayoutBuilder 要重新排版（它底下的元件重建
    // 都經過它），一路往上排到頁面、整頁重畫一次：把頁面撐滿的這一塊隔成
    // 自己排版、自己重畫，底色另隔一層，清單之外的畫面一筆都不重畫
    // （[_Prebuild]）。
    return SizedBox.expand(child: RepaintBoundary(child: entrance));
  }
}

/// 一列一項的組（[GroupedSection.sliced]）進場時的項目：骨架照整組畫，這裡
/// 把算好的列高分給每一列佔位。畫面裡的列一樣排隊；再往下的列都等換場播完
/// 才建，不和組裡看得到的列擠在同一格。
List<Widget> _slicedSlots(
  GroupedSection section, {
  required GroupedItemShape shape,
  required double visible,
  required int prebuildRows,
}) {
  final (:lead, :rows) = section.slices();
  final slots = _rowSlots(
    section,
    shape: shape,
    visible: visible,
    offscreen: (index) =>
        index < prebuildRows ? _EntranceKind.deferred : _EntranceKind.direct,
  );
  return [
    if (lead != null) _KeepAlive(key: _slotKey(lead), child: lead),
    for (final (i, row) in rows.indexed)
      _KeepAlive(
        key: _slotKey(row),
        child: _EntranceSlot(
          kind: slots[i].kind,
          // 分隔線跟著下面那一列。畫面底以下的列骨架沒量（記 0），照最矮的
          // 列佔位：佔 0 的話清單以為還放得下，會把幾十列都排進來。
          height:
              math.max(slots[i].height, AppGrouped.rowMinHeight) +
              (i > 0 ? AppGlass.hairline : 0),
          child: row,
        ),
      ),
  ];
}

/// 跨在畫面底邊的組，畫面外還排隊的列數：清單在畫面底下先建好的那一段
/// （[RenderAbstractViewport.defaultCacheExtent]）放得下幾列最矮的列。
final int _queuedBelow =
    (RenderAbstractViewport.defaultCacheExtent / AppGrouped.rowMinHeight)
        .ceil();

/// 一組的每一列怎麼建、還沒建時佔多高：[visible] 是組的上緣到畫面底的距離，
/// 畫面裡與緊接在下面的幾列排隊，其餘照 [offscreen]。
List<({_EntranceKind kind, double height})> _rowSlots(
  GroupedSection section, {
  required GroupedItemShape shape,
  required double visible,
  required _EntranceKind Function(int index) offscreen,
}) {
  final count = section.children.length;
  // 骨架只量到畫面底：再往下的組沒有每一列的高度，先照最矮的列佔位，
  // 反正畫面上看不到。
  final measured = shape.rowHeights;
  final hasRows = measured != null && measured.length == count;
  final heights = hasRows
      ? measured
      : List.filled(count, AppGrouped.rowMinHeight);
  final out = <({_EntranceKind kind, double height})>[];
  var top = shape.card?.top ?? 0;
  var below = 0;
  for (var i = 0; i < count; i++) {
    // 骨架只量到畫面底，再往下的列高度不知道，照列數算；沒量的組畫面上
    // 有它就整組排隊。
    final queued = hasRows
        ? top < visible || below++ < _queuedBelow
        : visible > 0;
    out.add((
      kind: queued ? _EntranceKind.queued : offscreen(i),
      height: heights[i],
    ));
    top += heights[i] + AppGlass.hairline;
  }
  return out;
}

/// 清單的一項：骨架底下輪到才建，之前佔著骨架算好的高度。一組分組卡片
/// 以列為單位排隊（組標題文字與卡片外框先建），一格建一列：像「排版」這樣一組
/// 八列步進的組整組一起建，在電腦的 debug 模式要 50ms 以上。第一個畫面裡
/// 的列，加上畫面底下清單本來就會先建好的那一段放得下的列數（[_queuedBelow]）
/// 排隊：一組跨在畫面底邊時，緊接在下面的幾列不和露出來的那一列擠在同一格。
/// 再往下的列換場不等它們（不然一列一格，兩百列的替換規則要等三秒以上）：
/// 跨在畫面底邊的組和組一起建；整組在畫面外的，從清單頂端數 [prebuildRows]
/// 列以內的換場播完才建（[_Prebuild]），再往下的（上百列的組）和組一起建。
class _GroupedListSlot extends StatelessWidget {
  const _GroupedListSlot({
    super.key,
    required this.index,
    required this.batch,
    required this.shape,
    required this.visible,
    required this.prebuildRows,
    required this.keepAlive,
    required this.item,
  });

  final int index;

  /// 換配色的蓋圖蓋著時，第幾批換（[ThemeWhenShown.batch]）。
  final int batch;

  /// 頁面的清單：換場前掛上的項目捲出畫面也留著（[_KeepAlive]）。
  final bool keepAlive;
  final GroupedItemShape shape;

  /// 這一項上緣到畫面底的距離；不到 0 時整項都在畫面外。
  final double visible;

  /// 這一項從第一列算起，還有幾列換場播完才建（[_Prebuild]）；再往下的列
  /// 和組一起建。
  final int prebuildRows;
  final Widget item;

  @override
  Widget build(BuildContext context) {
    final slot = _slot();
    if (!keepAlive) return slot;
    return _KeepAlive(child: ThemeWhenShown.batch(batch, child: slot));
  }

  Widget _slot() {
    final item = this.item;
    if (item is! GroupedSection) {
      return _EntranceSlot(
        kind: visible > 0
            ? _EntranceKind.queued
            : prebuildRows > 0
            ? _EntranceKind.deferred
            : _EntranceKind.direct,
        height: shape.height,
        child: item,
      );
    }
    final slots = _rowSlots(
      item,
      shape: shape,
      visible: visible,
      offscreen: (index) => visible <= 0 && index < prebuildRows
          ? _EntranceKind.deferred
          : _EntranceKind.direct,
    );
    final out = [
      for (final (i, child) in item.children.indexed)
        _EntranceSlot(
          key: _slotKey(child),
          kind: slots[i].kind,
          height: slots[i].height,
          child: child,
        ),
    ];
    return item.withRows(out);
  }
}

/// 換場前掛上的清單項目捲出畫面也不拆掉：建好的列捲回來不必重建，一般的
/// 設定頁整頁都是這種。換場後才掛上的（捲到三個畫面外才建的）和以前一樣
/// 捲遠了就拆掉，上百項的清單不會整份一直留著。
class _KeepAlive extends StatefulWidget {
  const _KeepAlive({super.key, required this.child});

  final Widget child;

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive>
    with AutomaticKeepAliveClientMixin {
  late final bool _keep = !(_PrebuildScope.maybeOf(context)?.started ?? true);

  @override
  bool get wantKeepAlive => _keep;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// 進場中的一列（或不是分組卡片的一項）怎麼建；第一次建時定下，之後清單
/// 高度變了（鍵盤升降）也不換，列才不會被拆掉重建。
enum _EntranceKind {
  /// 換場前在骨架底下一格建一列（[CoverRevealSlot]）：畫面裡的列。
  queued,

  /// 換場播完、畫面靜止時一格建一列（[_Prebuild]）：整組在畫面外的列。
  deferred,

  /// 直接建：換場後才掛上的，或在先建的列數上限之外的。
  direct,
}

class _EntranceSlot extends StatefulWidget {
  const _EntranceSlot({
    super.key,
    required this.kind,
    required this.height,
    required this.child,
  });

  /// 只看第一次建時的值。
  final _EntranceKind kind;

  /// 還沒建時佔的高度。
  final double height;
  final Widget child;

  @override
  State<_EntranceSlot> createState() => _EntranceSlotState();
}

class _EntranceSlotState extends State<_EntranceSlot> {
  late _EntranceKind _kind = widget.kind;

  /// [_EntranceKind.deferred] 的列走到哪一步。
  _DeferredStage _stage = _DeferredStage.waiting;

  _Prebuild? _waitingOn;

  /// 在骨架底下先畫的列各自一層：下一列建好時，畫過的不重畫。圖層變多但不混色；
  /// 換場後照留著，拿掉的話同一張卡片的列要跟著重畫。
  late final bool _ownPaint =
      _PrebuildScope.maybeOf(context)?.paintsAhead ?? false;

  _RenderHeldRow get _box => context.findRenderObject()! as _RenderHeldRow;

  @override
  void initState() {
    super.initState();
    if (_kind != _EntranceKind.deferred) return;
    final prebuild = _PrebuildScope.maybeOf(context);
    if (prebuild == null || prebuild.started) {
      _kind = _EntranceKind.direct;
      return;
    }
    _waitingOn = prebuild..add(this);
  }

  @override
  void dispose() {
    _waitingOn?.remove(this);
    super.dispose();
  }

  void _advance(_DeferredStage stage) {
    if (stage == _DeferredStage.shown) _waitingOn = null;
    if (mounted) setState(() => _stage = stage);
  }

  /// 在清單內容裡從哪裡到哪裡（照上一次排版）；不在清單上（捲遠了先留著的）
  /// 是 null。
  ({double top, double bottom})? get _extent {
    final box = _box;
    if (!box.attached || !box.hasSize) return null;
    RenderObject item = box;
    while (item.parentData is! SliverMultiBoxAdaptorParentData) {
      final parent = item.parent;
      if (parent == null) return null;
      item = parent;
    }
    final data = item.parentData! as SliverMultiBoxAdaptorParentData;
    final offset = data.layoutOffset;
    if (offset == null || data.keptAlive) return null;
    final top = offset + box.localToGlobal(Offset.zero, ancestor: item).dy;
    return (top: top, bottom: top + box.size.height);
  }

  @override
  Widget build(BuildContext context) => switch (_kind) {
    _EntranceKind.queued => CoverRevealSlot(
      placeholder: SizedBox(height: widget.height),
      child: _ownPaint ? RepaintBoundary(child: widget.child) : widget.child,
    ),
    _EntranceKind.deferred => _HeldRow(
      height: _stage == _DeferredStage.shown ? null : widget.height,
      child: _stage == _DeferredStage.waiting
          ? const SizedBox.shrink()
          : widget.child,
    ),
    _EntranceKind.direct => widget.child,
  };
}

/// 畫面外的列先建時的三步。
enum _DeferredStage {
  /// 還沒輪到，只佔位。
  waiting,

  /// 建好、排好版了，仍只佔原本的高度，不畫。
  held,

  /// 照自己的高度顯示。
  shown,
}

/// 先建好的一列：[height] 不是 null 時只佔這麼高、不畫，[child] 照自己的高度
/// 排好等著；排版在這裡隔開，建一列不會讓整份清單跟著排。讀屏從這時起就拿得到
/// 這一列。
class _HeldRow extends SingleChildRenderObjectWidget {
  const _HeldRow({required this.height, required super.child});

  final double? height;

  @override
  _RenderHeldRow createRenderObject(BuildContext context) =>
      _RenderHeldRow(height);

  @override
  void updateRenderObject(BuildContext context, _RenderHeldRow renderObject) {
    renderObject.held = height;
  }
}

class _RenderHeldRow extends RenderProxyBox {
  _RenderHeldRow(this._held);

  double? _held;
  set held(double? value) {
    if (_held == value) return;
    _held = value;
    markNeedsLayoutForSizedByParentChange();
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  /// 照自己的高度顯示時，比現在佔的多多少。
  double get growth =>
      _held == null || child == null ? 0 : child!.size.height - size.height;

  @override
  bool get sizedByParent => _held != null;

  @override
  Size computeDryLayout(BoxConstraints constraints) => switch (_held) {
    final held? => constraints.constrain(Size(constraints.maxWidth, held)),
    null => super.computeDryLayout(constraints),
  };

  @override
  void performLayout() {
    if (_held == null) return super.performLayout();
    // 清單與卡片給列的高度都不設限，換成照自己的高度時不用再排一次。
    child?.layout(
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
      parentUsesSize: true,
    );
  }

  @override
  bool paintsChild(RenderBox child) => _held == null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_held == null) super.paint(context, offset);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _held == null && super.hitTest(result, position: position);
}

/// 整組在畫面外的列，換場播完後趁畫面靜止一格建一列（[StillWork]，ADR 0037
/// 策略一、四：手指動之前先把會用到的列建好）。手指按下、捲動或換頁時讓路，
/// 停了再接著建；捲到還沒建的列就當場建那一列（[onNotification]）。
///
/// 建好的列先只佔原本的高度，全部建好才在同一格換成自己的高度，途中捲軸的
/// 長度與位置都不動；那一格每一列都排好版了，只剩把高度加起來。
///
/// 開著讀屏照樣分格，不看 `accessibleNavigation`、也不看 `semanticsEnabled`：
/// Android 上任何無障礙服務（自動點擊、隨選朗讀、密碼管理）讀過一次畫面，引擎就
/// 把前者開著（AccessibilityBridge.java:804，`createAccessibilityNodeInfo`），
/// 直到觸控探索的狀態改變；看它的話這些手機整套不分格。讀屏往下走到還沒建的列
/// 會先捲動清單，和手指捲一樣當場建，畫面上有停不下來的動畫時也拿得到。
///
/// 換場前清單在畫面上下多建三個畫面的項目（[_PrebuildCacheExtent]），建好的
/// 留著（[_KeepAlive]），一般的設定頁整頁建好就一直留著，捲過去、捲回來都不再
/// 建。換場後才出現的列（打開開關多出來的、捲到三個畫面外才建的）直接建，和
/// 以前一樣。
class _Prebuild {
  _Prebuild({required this.paintsAhead});

  /// 見 [GroupedListView.paintsRowsAhead]。
  final bool paintsAhead;

  /// 清單在畫面上下各留幾個畫面的列。
  static const double sectionScreens = 3;

  /// 一列一項的清單（[GroupedSection.sliced]）只留一個畫面：上百列的清單
  /// 留再多也捲得出去。
  static const double slicedScreens = 1;

  double screens = sectionScreens;

  /// 換場播完才建的列數上限：畫面加上下面 [screens] 個畫面放得下幾列最矮的
  /// 列，從清單頂端數。
  int rowsFor(double viewport) =>
      ((screens + 1) * viewport / AppGrouped.rowMinHeight).ceil();

  /// 還沒照自己的高度顯示的列，照掛上的順序。
  final Set<_EntranceSlotState> _rows = {};

  /// 第一列的上緣離清單內容的頂端多遠。
  double _top = 0;

  bool _started = false;
  bool _disposed = false;

  /// 列都建好了：清單多建的範圍縮回預設（[_PrebuildCacheExtent]）。
  final ValueNotifier<bool> _settled = ValueNotifier(false);

  void dispose() {
    _disposed = true;
    StillWork.instance.remove(_step);
    _settled.dispose();
  }

  /// 換場播完了：之後掛上的列直接建。
  bool get started => _started;

  void add(_EntranceSlotState row) => _rows.add(row);

  void remove(_EntranceSlotState row) => _rows.remove(row);

  /// 換場播完：開始一格建一列。
  void start(double top) {
    if (_started) return;
    _started = true;
    _top = top;
    StillWork.instance.add(_step, settled: true);
  }

  void _step() {
    for (final row in _rows) {
      if (row._stage != _DeferredStage.waiting) continue;
      row._advance(_DeferredStage.held);
      StillWork.instance.add(_step, settled: true);
      return;
    }
    _showAll();
  }

  /// 全部建好：同一格換成各自的高度。直接跳到下面去的話，畫面上方的列也在
  /// 裡面，捲動位置跟著補，看著的內容不動。
  void _showAll() {
    ScrollPosition? position;
    var above = 0.0;
    for (final row in _rows) {
      position ??= Scrollable.maybeOf(row.context)?.position;
      final extent = row._extent;
      if (position == null || extent == null) continue;
      if (_top + extent.bottom <= position.pixels) above += row._box.growth;
    }
    if (above != 0) position!.correctBy(above);
    for (final row in _rows.toList()) {
      row._advance(_DeferredStage.shown);
    }
    _rows.clear();
    // 列換好高度的下一格，清單多建的範圍才縮回預設：同一格縮的話，捲出範圍的
    // 項目先收起來，裡面的列要等捲回來才建。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!_disposed) _settled.value = true;
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 捲動，或畫面變高（轉向、鍵盤收起）：露出來的列當場照自己的高度顯示。
  bool onNotification(Notification notification) {
    if (!_started || _rows.isEmpty) return false;
    final metrics = switch (notification) {
      ScrollUpdateNotification(depth: 0, :final metrics) => metrics,
      OverscrollNotification(depth: 0, :final metrics) => metrics,
      ScrollMetricsNotification(depth: 0, :final metrics) => metrics,
      _ => null,
    };
    if (metrics == null || metrics.axis != Axis.vertical) return false;
    // 通知在這一格排版之前，只要當格會露出來的：多建幾列又擠在一起了。
    final from = metrics.pixels - _top;
    final to = from + metrics.viewportDimension + AppGrouped.rowMinHeight;
    final near = <_EntranceSlotState>[];
    for (final row in _rows) {
      final extent = row._extent;
      if (extent == null) continue;
      // 後來才插進來的列排在 [_rows] 的最後面，不一定在畫面下方。
      if (extent.top < to && extent.bottom > from) near.add(row);
    }
    for (final row in near) {
      row._advance(_DeferredStage.shown);
      _rows.remove(row);
    }
    return false;
  }
}

/// 清單在畫面上下各建幾個畫面的項目：換場播完前多建三個畫面
/// （[_Prebuild.screens]），換場前掛上的項目才排得進來；列建好之後縮回
/// 預設，留著的項目在畫面外時不排版、不進無障礙樹，捲動每一幀的工作和以前
/// 一樣。縮回時只重建清單本身：從 [_GroupedEntranceState] 重建的話，頁面
/// 的 LayoutBuilder 會整頁重新排版、重畫。
class _PrebuildCacheExtent extends StatelessWidget {
  const _PrebuildCacheExtent({required this.builder});

  final Widget Function(BuildContext context, ScrollCacheExtent? cacheExtent)
  builder;

  @override
  Widget build(BuildContext context) {
    final prebuild = _PrebuildScope.maybeOf(context);
    if (prebuild == null) return builder(context, null);
    return ValueListenableBuilder<bool>(
      valueListenable: prebuild._settled,
      builder: (context, settled, _) => builder(
        context,
        settled ? null : ScrollCacheExtent.viewport(prebuild.screens),
      ),
    );
  }
}

class _PrebuildScope extends InheritedWidget {
  const _PrebuildScope({required this.prebuild, required super.child});

  final _Prebuild prebuild;

  static _Prebuild? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_PrebuildScope>()?.prebuild;

  @override
  bool updateShouldNotify(_PrebuildScope oldWidget) =>
      !identical(prebuild, oldWidget.prebuild);
}

/// 包著 [child] 的那一層沿用它的 key（列有 key 時，增刪重排照樣對得上）；
/// 包一層 [ValueKey]，[GlobalKey] 才不會用到兩次。
Key? _slotKey(Widget child) => switch (child.key) {
  final key? => ValueKey<Key>(key),
  null => null,
};
