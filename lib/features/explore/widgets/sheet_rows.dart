import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 底部面板滑入時，清單的列分幾格建，露出來的那幾列一定已經建好（ADR 0037
/// 策略一）。
///
/// 第一格面板整個在畫面下緣之外，只留每一列真正的高度，不和面板的外框擠在同
/// 一格建。之後每格由上往下補 [perFrame] 列；手機忙、兩格隔得久時面板一次滑出
/// 一大段，那一段裡還沒建的當下全部補完，不會露出空白。
///
/// 系統關閉動畫時一打開就看得到，整份一次建完。
class SheetRows extends StatefulWidget {
  const SheetRows({super.key, this.perFrame = 3, required this.builder});

  final int perFrame;
  final Widget Function(BuildContext context, SheetRowPace pace) builder;

  @override
  State<SheetRows> createState() => _SheetRowsState();
}

class _SheetRowsState extends State<SheetRows> {
  SheetRowPace? _pace;

  /// 面板自己的動畫；都建好或一開始就不分格時是 null。
  AnimationController? _entrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pace != null) return;
    final entrance = context
        .findAncestorWidgetOfExactType<BottomSheet>()
        ?.animationController;
    final paced =
        entrance?.value == 0 && !MediaQuery.disableAnimationsOf(context);
    _pace = SheetRowPace._(paced);
    if (paced) _entrance = entrance!..addListener(_onFrame);
  }

  @override
  void dispose() {
    _entrance?.removeListener(_onFrame);
    super.dispose();
  }

  /// 動畫這一格走到哪已經定了、畫面還沒建：現在補的列同一格就畫得出來。
  void _onFrame() {
    final entrance = _entrance!;
    final sheet = _sheetBox();
    if (sheet == null) return;
    final revealed =
        sheet.size.height * AppMotion.sheetCurve.transform(entrance.value);
    _pace!._advance(
      sheet,
      revealed: entrance.isCompleted ? double.infinity : revealed,
      perFrame: widget.perFrame,
    );
    if (_pace!._waiting.isNotEmpty) return;
    _pace!._paced = false;
    entrance.removeListener(_onFrame);
    _entrance = null;
  }

  RenderBox? _sheetBox() {
    RenderBox? box;
    context.visitAncestorElements((element) {
      if (element.widget is! BottomSheet) return true;
      box = element.findRenderObject() as RenderBox?;
      return false;
    });
    return box?.hasSize ?? false ? box : null;
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _pace!);
}

/// [SheetRows] 這一次的隊伍。
class SheetRowPace {
  SheetRowPace._(this._paced);

  /// 還在分格；之後才捲到的列照平常直接建。
  bool _paced;
  final List<_SheetRowState> _waiting = [];

  /// 一列，[width] 是卡片的寬度。
  Widget row(Widget row, double width) =>
      _SheetRow(pace: this, width: width, child: row);

  void _advance(
    RenderBox sheet, {
    required double revealed,
    required int perFrame,
  }) {
    final rows = [
      for (final row in _waiting) (row: row, top: row._topIn(sheet)),
    ]..sort((a, b) => a.top.compareTo(b.top));
    for (final (i, (:row, :top)) in rows.indexed) {
      if (i >= perFrame && top >= revealed) break;
      _waiting.remove(row);
      row._show();
    }
  }
}

class _SheetRow extends StatefulWidget implements GroupedSkeletonItem {
  const _SheetRow({
    required this.pace,
    required this.width,
    required this.child,
  });

  final SheetRowPace pace;
  final double width;
  final Widget child;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(child, context: context, width: width);

  @override
  State<_SheetRow> createState() => _SheetRowState();
}

class _SheetRowState extends State<_SheetRow> {
  late bool _ready = !widget.pace._paced;

  @override
  void initState() {
    super.initState();
    if (!_ready) widget.pace._waiting.add(this);
  }

  @override
  void dispose() {
    widget.pace._waiting.remove(this);
    super.dispose();
  }

  double _topIn(RenderBox sheet) => (context.findRenderObject()! as RenderBox)
      .localToGlobal(Offset.zero, ancestor: sheet)
      .dy;

  void _show() => setState(() => _ready = true);

  @override
  Widget build(BuildContext context) => _ready
      ? widget.child
      : SizedBox(
          height: widget.skeletonShape(context, width: widget.width).height,
        );
}
