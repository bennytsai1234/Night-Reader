import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/ai_find/ai_find_avoid.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:night_reader/shared/widgets/lists/kept_rows.dart';

/// AI 找書「不想看的」清單：一項一列，
/// 點了修改、往左滑刪除（提示可「復原」），最後一列「新增」。改了就存，
/// 跟著設定同步。
class AiFindAvoidPage extends StatefulWidget {
  const AiFindAvoidPage({super.key, required this.prefs});

  final SharedPreferences prefs;

  @override
  State<AiFindAvoidPage> createState() => _AiFindAvoidPageState();
}

class _AiFindAvoidPageState extends State<AiFindAvoidPage> {
  late List<String> _items = AiFindAvoid.read(widget.prefs);
  final UndoNotice _undoNotice = UndoNotice();
  final KeptRows _rows = KeptRows();

  Future<void> _save(List<String> items) async {
    setState(() => _items = items);
    await AiFindAvoid.write(widget.prefs, items);
  }

  /// 刪掉第 [index] 項（往左滑，或修改時清空），提示可「復原」。
  Future<void> _remove(int index) async {
    final item = _items[index];
    await _save([..._items]..removeAt(index));
    if (!mounted) return;
    _undoNotice.show(
      context,
      message: (count) => count == 1 ? '已刪除' : '已刪除 $count 項',
      undo: () => _restore(item, index),
    );
  }

  /// 「復原」把 [item] 放回第 [index] 項；提示可能在離開這一頁之後才按到，
  /// 所以照存起來的清單放，不用頁面裡的。
  Future<void> _restore(String item, int index) async {
    final items = AiFindAvoid.read(widget.prefs);
    if (items.contains(item)) return;
    final restored = [...items]..insert(math.min(index, items.length), item);
    await AiFindAvoid.write(widget.prefs, restored);
    if (mounted) setState(() => _items = restored);
  }

  /// 新增時 [index] 是 null；一次打「女頻、後宮」是兩項。修改成好幾項時
  /// 第一項換掉原本那項，其餘接在它後面。
  Future<void> _edit({int? index}) async {
    final typed = await showAppPrompt(
      context: context,
      title: index == null ? '新增不想看的' : '修改',
      initialText: index == null ? '' : _items[index],
      hintText: '例如：女頻、後宮',
      // 修改時清空等於刪掉那一項。
      allowEmpty: index != null,
    );
    if (typed == null || !mounted) return;
    final others = [
      for (var i = 0; i < _items.length; i++)
        if (i != index) _items[i],
    ];
    final added = AiFindAvoid.split(typed, existing: others);
    if (index == null) {
      if (added.isNotEmpty) await _save([..._items, ...added]);
      return;
    }
    // 修改成空的、或改成清單裡已經有的，就是刪掉那一項。
    if (added.isEmpty) return _remove(index);
    await _save([...others.take(index), ...added, ...others.skip(index)]);
  }

  /// 沿用的列不跟著順序重建：回呼照項目現在的位置找，不記是第幾項。
  Widget _swipeRow(String item) => SwipeActions(
    key: ValueKey(item),
    trailing: [
      SwipeAction(
        label: '刪除',
        icon: Icons.delete_outline_rounded,
        color: AppTint.rust.color,
        destructive: true,
        onPressed: () => unawaited(_remove(_items.indexOf(item))),
      ),
    ],
    child: _ItemRow(
      title: item,
      onTap: () => unawaited(_edit(index: _items.indexOf(item))),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    extendBodyBehindAppBar: true,
    appBar: const GlassNavHeader(title: '不想看的'),
    body: SwipeActionsGroup(
      child: GroupedListView(
        children: [
          GroupedSection(
            // 用久了可能幾十項：只建畫面附近的列，刪一項時其他列照舊。
            sliced: true,
            children: [
              for (final item in _items)
                _rows.of(item, item, () => _swipeRow(item)),
              GroupedRow(
                title: '新增',
                accent: true,
                showChevron: false,
                onTap: () => unawaited(_edit()),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// 一項：不透明底讓滑動動作藏在列下方（同書源分組管理）。
class _ItemRow extends StatelessWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const _ItemRow({required this.title, required this.onTap});

  final String title;
  final VoidCallback onTap;

  @override
  bool get hasLeading => false;

  // 使用者自己寫的字照原文，不跟著介面語言轉繁簡（ADR 0066）。
  GroupedRow get _row => GroupedRow(
    title: title,
    translateTitle: false,
    showChevron: false,
    onTap: onTap,
  );

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => _row.skeletonShape(context, width: width);

  @override
  Widget build(BuildContext context) =>
      ColoredBox(color: AppChrome.of(context).groupedSurface, child: _row);
}
