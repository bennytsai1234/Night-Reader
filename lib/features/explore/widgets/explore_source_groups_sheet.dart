import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/source_manager/widgets/source_group_dialogs.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

Future<void> showExploreSourceGroupsSheet(
  BuildContext context,
  ExploreProvider provider,
) => AppBottomSheet.showCustom<void>(
  context: context,
  isScrollControlled: true,
  builder: (_) => _ExploreSourceGroupsSheet(provider),
);

class _ExploreSourceGroupsSheet extends StatelessWidget {
  const _ExploreSourceGroupsSheet(this.provider);

  final ExploreProvider provider;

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
            slidesChanges: true,
            onReorder: (move) =>
                provider.reorderUserGroups(move.applyTo(userGroups, _groupId)),
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: AppGrouped.sectionGap),
              itemCount: itemCount,
              findChildIndexCallback: DragReorder.indexFinder(
                groupIds,
                leading: 1,
              ),
              itemBuilder: (context, index) {
                if (index < primaryCount) {
                  final slice = GroupedSliceItem(
                    key: index == 0 ? const ValueKey('all') : null,
                    index: index,
                    count: primaryCount,
                    child: index == 0
                        ? _AllSourcesRow(
                            kindName: provider.kind.sourceLabel,
                            count: provider.totalSourceCount,
                            selected: provider.selectedGroup == null,
                            onTap: () => _selectGroup(context, null),
                          )
                        : _UserGroupRow(
                            group: userGroups[index - 1],
                            count:
                                provider.groupCounts[userGroups[index - 1]] ??
                                0,
                            selected:
                                provider.selectedGroup == userGroups[index - 1],
                            canEdit: provider.canManageGroups,
                            onTap: () =>
                                _selectGroup(context, userGroups[index - 1]),
                            onEdit: () =>
                                _editGroup(context, userGroups[index - 1]),
                          ),
                  );
                  if (index == 0) return slice;
                  return DragReorderItem(
                    key: ValueKey(groupIds[index - 1]),
                    id: groupIds[index - 1],
                    onHold: (_) => _editGroup(context, userGroups[index - 1]),
                    child: slice,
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
                return GroupedSliceItem(
                  key: ValueKey('validation:$group'),
                  index: validationIndex,
                  count: validationGroups.length,
                  child: _ValidationGroupRow(
                    group: group,
                    count: provider.groupCounts[group] ?? 0,
                    selected: provider.selectedGroup == group,
                    onTap: () => _selectGroup(context, group),
                  ),
                );
              },
            ),
          ),
          children: const [],
        );
      },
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
    provider.setGroupFilter(group);
    Navigator.pop(context);
  }
}

class _AllSourcesRow extends StatelessWidget implements GroupedRowLike {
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
  Widget build(BuildContext context) => GroupedRow(
    title: '全部・$kindName',
    value: '$count',
    trailing: selected
        ? Icon(Icons.check_rounded, color: AppChrome.of(context).sectionText)
        : null,
    showChevron: false,
    onTap: onTap,
  );
}

class _UserGroupRow extends StatelessWidget implements GroupedRowLike {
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
  Widget build(BuildContext context) => GroupedRow(
    title: group,
    translateTitle: false,
    value: '$count',
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (selected)
          Icon(Icons.check_rounded, color: AppChrome.of(context).sectionText),
        DragReorderHandle(
          enabled: canEdit,
          child: Padding(
            padding: const EdgeInsets.only(left: AppSpacing.sm),
            child: Icon(
              Icons.drag_handle_rounded,
              color: AppChrome.of(context).sectionText,
            ),
          ),
        ),
      ],
    ),
    showChevron: false,
    onTap: onTap,
    onLongPress: canEdit ? onEdit : null,
  );
}

class _ValidationGroupRow extends StatelessWidget implements GroupedRowLike {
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
  Widget build(BuildContext context) => GroupedRow(
    title: group,
    value: '$count',
    trailing: selected
        ? Icon(Icons.check_rounded, color: AppChrome.of(context).sectionText)
        : null,
    showChevron: false,
    onTap: onTap,
  );
}
