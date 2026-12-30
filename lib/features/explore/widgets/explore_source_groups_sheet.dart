import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/search/widgets/close_sheet_then.dart';
import 'package:night_reader/shared/widgets/lists/kept_rows.dart';
import 'package:night_reader/shared/widgets/lists/paced_rows.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/features/source_manager/widgets/source_group_dialogs.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 選了分組後面板開始收，再叫 [onSelected]：分組（全部是 null）與面板上緣在
/// 畫面的哪個高度。
Future<void> showExploreSourceGroupsSheet(
  BuildContext context,
  ExploreProvider provider, {
  required void Function(String? group, double sheetTop) onSelected,
}) => AppBottomSheet.showCustom<void>(
  context: context,
  isScrollControlled: true,
  builder: (_) => _ExploreSourceGroupsSheet(provider, onSelected),
);

class _ExploreSourceGroupsSheet extends StatefulWidget {
  const _ExploreSourceGroupsSheet(this.provider, this.onSelected);

  final ExploreProvider provider;
  final void Function(String? group, double sheetTop) onSelected;

  @override
  State<_ExploreSourceGroupsSheet> createState() =>
      _ExploreSourceGroupsSheetState();
}

class _ExploreSourceGroupsSheetState extends State<_ExploreSourceGroupsSheet> {
  ExploreProvider get provider => widget.provider;

  /// 選分組時面板邊收起邊換打勾的位置，底下的書源清單也在同一格換掉；內容
  /// 沒變的列不跟著重建。
  final KeptRows _rows = KeptRows();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: provider,
      builder: (context, _) {
        final userGroups = provider.orderedUserGroups;
        final validationGroups = provider.validationGroups;
        final groupIds = [for (final group in userGroups) _groupId(group)];
        final primaryCount = userGroups.length + 1;
        final itemCount =
            primaryCount +
            (validationGroups.isEmpty ? 0 : validationGroups.length + 1);
        return AppBottomSheet(
          title: '書源分組',
          trailing: GlassIconButton(
            icon: Icons.add_rounded,
            tooltip: '新增分組',
            onPressed: provider.canManageGroups
                ? () => _createGroup(context)
                : null,
          ),
          scrollableContent: DragReorder(
            ids: groupIds,
            enabled: provider.canManageGroups,
            // 上面還有固定的「全部」，能拖的列不會是卡片的第一列。
            look: const DragReorderLook.slices(roundTop: false),
            onReorder: (move) =>
                provider.reorderUserGroups(move.applyTo(userGroups, _groupId)),
            child: PacedRows(
              unseen: AppBottomSheet.isOpening,
              // 第一格要建面板的外框與頁首；面板下一格也還在畫面下緣之外，
              // 列從下一格開始建就趕得上。
              first: 0,
              builder: (context, pace) => LayoutBuilder(
                builder: (context, constraints) => ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: AppGrouped.sectionGap),
                  itemCount: itemCount,
                  findChildIndexCallback: DragReorder.indexFinder(
                    groupIds,
                    leading: 1,
                  ),
                  itemBuilder: (context, index) => _buildItem(
                    index,
                    userGroups: userGroups,
                    validationGroups: validationGroups,
                    paced: (row) => pace.row(
                      context,
                      row,
                      constraints.maxWidth - AppGrouped.margin * 2,
                    ),
                  ),
                ),
              ),
            ),
          ),
          children: const [],
        );
      },
    );
  }

  Widget _buildItem(
    int index, {
    required List<String> userGroups,
    required List<String> validationGroups,
    required Widget Function(Widget row) paced,
  }) {
    final primaryCount = userGroups.length + 1;
    final selectedGroup = provider.selectedGroup;
    final canEdit = provider.canManageGroups;
    if (index == 0) {
      const key = ValueKey('all');
      final kindName = provider.kind.sourceLabel;
      final count = provider.totalSourceCount;
      final selected = selectedGroup == null;
      return _rows.of(
        key,
        (index, primaryCount, kindName, count, selected, false),
        () => GroupedSliceItem(
          key: key,
          index: index,
          count: primaryCount,
          child: paced(
            _AllSourcesRow(
              kindName: kindName,
              count: count,
              selected: selected,
              onTap: () => _selectGroup(context, null),
            ),
          ),
        ),
      );
    }
    if (index < primaryCount) {
      final group = userGroups[index - 1];
      final id = _groupId(group);
      final key = ValueKey(id);
      final count = provider.groupCounts[group] ?? 0;
      final selected = selectedGroup == group;
      return _rows.of(
        key,
        (index, primaryCount, group, count, selected, canEdit),
        () => DragReorderItem(
          key: key,
          id: id,
          onHold: (_) => _editGroup(context, group),
          child: GroupedSliceItem(
            index: index,
            count: primaryCount,
            // 外層要留著拖動排序認得的樣子，只把列的內容分幾格建。
            child: paced(
              _UserGroupRow(
                group: group,
                count: count,
                selected: selected,
                canEdit: canEdit,
                onTap: () => _selectGroup(context, group),
                onEdit: () => _editGroup(context, group),
              ),
            ),
          ),
        ),
      );
    }

    final validationIndex = index - primaryCount - 1;
    if (validationIndex < 0) {
      return const SizedBox(
        key: ValueKey('validation-gap'),
        height: AppGrouped.sectionGap,
      );
    }
    final group = validationGroups[validationIndex];
    final key = ValueKey('validation:$group');
    final count = provider.groupCounts[group] ?? 0;
    final selected = selectedGroup == group;
    return _rows.of(
      key,
      (validationIndex, validationGroups.length, group, count, selected, false),
      () => GroupedSliceItem(
        key: key,
        index: validationIndex,
        count: validationGroups.length,
        child: paced(
          _ValidationGroupRow(
            group: group,
            count: count,
            selected: selected,
            onTap: () => _selectGroup(context, group),
          ),
        ),
      ),
    );
  }

  /// 分組名稱由使用者取，加上前綴才不會和固定列的 key 撞名。
  static String _groupId(String group) => 'group:$group';

  Future<void> _createGroup(BuildContext context) async {
    final name = await showSourceGroupNameDialog(context, title: '新增分組');
    if (name == null || !context.mounted) return;
    await _editGroup(context, name);
  }

  Future<void> _editGroup(BuildContext context, String group) async {
    if (!provider.canManageGroups) return;
    final kind = provider.kind;
    final sources = provider.sourcesForGroupEditing;
    final original = {
      for (final source in sources)
        if (source.groupTags.contains(group)) source.bookSourceUrl,
    };
    final selected = await showSourceGroupMemberPicker(
      context,
      actionLabel: original.isEmpty ? '加入' : '編輯',
      group: group,
      sources: sources,
      selectedUrls: original,
    );
    if (selected == null || selected.isEmpty || !context.mounted) return;
    try {
      await provider.saveGroupMembers(
        kind: kind,
        group: group,
        original: original,
        selected: selected,
      );
      if (context.mounted) Navigator.pop(context);
    } catch (error) {
      if (context.mounted) _showFailure(context, error);
    }
  }

  void _showFailure(BuildContext context, Object error) {
    AppNotice.of(context).show(failureMessage('儲存分組', error));
  }

  void _selectGroup(BuildContext context, String? group) {
    final onSelected = widget.onSelected;
    closeSheetThen(context, (sheetTop) => onSelected(group, sheetTop));
  }
}

class _AllSourcesRow extends StatelessWidget
    implements GroupedRowLike, PaceableRow {
  const _AllSourcesRow({
    required this.kindName,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String kindName;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  bool get hasLeading => false;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => build(context).skeletonShape(context, width: width);

  @override
  GroupedRow build(BuildContext context) => GroupedRow(
    title: '全部・$kindName',
    value: '$count',
    trailing: selected
        ? Icon(Icons.check_rounded, color: AppChrome.of(context).sectionText)
        : null,
    showChevron: false,
    onTap: onTap,
  );
}

class _UserGroupRow extends StatelessWidget
    implements GroupedRowLike, PaceableRow {
  const _UserGroupRow({
    required this.group,
    required this.count,
    required this.selected,
    required this.canEdit,
    required this.onTap,
    required this.onEdit,
  });

  final String group;
  final int count;
  final bool selected;
  final bool canEdit;
  final VoidCallback onTap;
  final VoidCallback onEdit;

  @override
  bool get hasLeading => false;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) =>
      // 算高度只要右側多寬：打勾與拖動把手換成一樣寬的空位。
      _row(
        SizedBox(width: AppSpacing.sm + _iconSize + (selected ? _iconSize : 0)),
      ).skeletonShape(context, width: width);

  static const double _iconSize = 24;

  @override
  Widget build(BuildContext context) {
    final color = AppChrome.of(context).sectionText;
    return _row(
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selected)
            Icon(Icons.check_rounded, size: _iconSize, color: color),
          DragReorderHandle(
            enabled: canEdit,
            child: Padding(
              padding: const EdgeInsets.only(left: AppSpacing.sm),
              child: Icon(
                Icons.drag_handle_rounded,
                size: _iconSize,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  GroupedRow _row(Widget trailing) => GroupedRow(
    title: group,
    translateTitle: false,
    value: '$count',
    trailing: trailing,
    showChevron: false,
    onTap: onTap,
    onLongPress: canEdit ? onEdit : null,
  );
}

class _ValidationGroupRow extends StatelessWidget
    implements GroupedRowLike, PaceableRow {
  const _ValidationGroupRow({
    required this.group,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String group;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  bool get hasLeading => false;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => build(context).skeletonShape(context, width: width);

  @override
  GroupedRow build(BuildContext context) => GroupedRow(
    title: group,
    value: '$count',
    trailing: selected
        ? Icon(Icons.check_rounded, color: AppChrome.of(context).sectionText)
        : null,
    showChevron: false,
    onTap: onTap,
  );
}
