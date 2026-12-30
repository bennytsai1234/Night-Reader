/// @docImport 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
library;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

/// 面板的骨架要量過每一段字才知道多高，全部擠在哪一格，那一格都太重。這裡
/// 由上往下一列一列量，每一格量到上限就停；量過的字 [GroupedItemShape] 記著，
/// 都量完（[onMeasured]）換成 [AppBottomSheet] 的內容時全部沿用。
///
/// 面板還整個在畫面外的那一格（[hidden]）只量不畫。開始露出來之後，上限只管
/// 還露不到、也不影響面板高度的列：
///
/// - 這一格會露出來的列當下量完，不管花多久，不露出空的卡片。
/// - 面板多高在露出來的第一格就定下來：量到確定超過面板最高的高度，或整份
///   量完。
///
/// 照時間停，不照列數：各面板每一列輕重差很多，手機也有快有慢。
class SheetMeasuring extends StatefulWidget {
  const SheetMeasuring({
    super.key,
    required this.children,
    required this.hidden,
    required this.onMeasured,
  });

  /// 這個面板交給 [AppBottomSheet] 的內容。
  final List<Widget> children;
  final bool hidden;
  final VoidCallback onMeasured;

  /// 看不到的那一格還要建面板的外框與頁首。
  static const Duration hiddenBudget = Duration(milliseconds: 2);

  /// 露出來的每一格還要畫骨架與滑動。
  static const Duration shownBudget = Duration(milliseconds: 3);

  /// 每一格量字用的時鐘，交回從這一格開始量到現在多久。
  @visibleForTesting
  static Duration Function() Function() startClock = stopwatchClock;

  @visibleForTesting
  static Duration Function() stopwatchClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  @override
  State<SheetMeasuring> createState() => _SheetMeasuringState();
}

class _SheetMeasuringState extends State<SheetMeasuring> {
  /// 由上往下已經量了幾列。
  int _measured = 0;

  /// 量過的列一共多高。
  double _top = 0;

  /// 正在滑入的面板；沒有動畫可看時當作整個露出來。
  late final Animation<double>? _slide = context
      .findAncestorWidgetOfExactType<BottomSheet>()
      ?.animationController;

  /// 這一格內容露出多高，[room] 是內容最高能有多高。面板還沒排好，照它最高的
  /// 高度算，也不扣頁首：寧可多量一列。
  double _exposed(BuildContext context, double room) {
    final sheet =
        room +
        AppGlass.sheetHeaderHeight +
        MediaQuery.paddingOf(context).bottom;
    return sheet * AppMotion.sheetCurve.transform(_slide?.value ?? 1);
  }

  /// 一列最少多高；說不準的當作 0，不拿它斷定面板高度。
  static double _atLeast(Widget row) =>
      row is GroupedRow || row is GroupedSwitchRow
      ? AppGrouped.rowMinHeight
      : 0;

  void _measure(
    BuildContext context,
    List<({Widget row, double width, double gap})> rows,
    double room,
  ) {
    final hidden = widget.hidden;
    final exposed = hidden ? 0.0 : _exposed(context, room);
    final budget = hidden
        ? SheetMeasuring.hiddenBudget
        : SheetMeasuring.shownBudget;
    // 還沒量的列最少一共多高；加上量過的超過 [room]，面板就是最高的高度。
    var rest = rows
        .skip(_measured)
        .fold(0.0, (sum, item) => sum + item.gap + _atLeast(item.row));
    final elapsed = SheetMeasuring.startClock();
    while (_measured < rows.length) {
      final (:row, :width, :gap) = rows[_measured];
      final needed = !hidden && (_top + gap < exposed || _top + rest < room);
      if (!needed && elapsed() >= budget) break;
      final shape = GroupedItemShape.of(row, context: context, width: width);
      _top += gap + shape.height;
      rest -= gap + _atLeast(row);
      _measured++;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_measured >= rows.length) {
        widget.onMeasured();
      } else {
        setState(() {});
      }
    });
  }

  /// 每一項的樣子；還沒量到的列（[_Unknown]）都在畫面下緣外。
  List<GroupedItemShape> _shapes(
    BuildContext context,
    List<Widget> items,
    double width,
  ) {
    var row = 0;
    Widget known(Widget child) => row++ < _measured ? child : const _Unknown();
    return [
      for (final item in items)
        GroupedItemShape.of(
          item is GroupedSection
              ? item.withRows([for (final child in item.children) known(child)])
              : known(item),
          context: context,
          width: width,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => GroupedMarginScope(
    child: LayoutBuilder(
      builder: (context, constraints) {
        // 內距和 [AppBottomSheet] 的內容一樣，不一樣就沿用不到、面板也會跳。
        final width = constraints.maxWidth - AppGrouped.margin * 2;
        final items = GroupedListView.itemsOf(widget.children);
        _measure(context, [
          for (final item in items)
            if (item is GroupedSection)
              for (final (i, row) in item.children.indexed)
                (
                  row: row,
                  width: width - item.marginOf(context).horizontal,
                  gap: i == 0 ? item.topGap : AppGlass.hairline,
                )
            else
              (row: item, width: width, gap: 0),
        ], constraints.maxHeight - AppGrouped.sectionGap);
        if (widget.hidden) return const SizedBox.shrink();
        final shapes = _shapes(context, items, width);
        final chrome = AppChrome.of(context);
        return ColoredBox(
          color: chrome.groupedBackground,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
            child: SizedBox(
              height: shapes.fold<double>(
                AppGrouped.sectionGap,
                (height, shape) => height + shape.height,
              ),
              // 量完換上的內容也在 [Skeleton] 底下畫：這裡不一起呼吸，骨架
              // 會先停在最深、下一格突然變淺。
              child: Skeleton(
                child: GroupedListSkeleton(
                  shapes: shapes,
                  top: 0,
                  cardFill: chrome.groupedSurface,
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// 還沒量、也還露不到的一列：先佔最少的高度。
class _Unknown extends StatelessWidget implements GroupedSkeletonItem {
  const _Unknown();

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => const GroupedItemShape(AppGrouped.rowMinHeight);

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
