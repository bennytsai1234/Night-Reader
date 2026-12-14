import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/source_manager/widgets/source_group_dialogs.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

Future<void> showExploreSourceGroupsSheet(
  BuildContext context,
  ExploreProvider provider, {
  required TextEditingController searchController,
}) => AppBottomSheet.showCustom<void>(
  context: context,
  isScrollControlled: true,
  builder: (_) => _ExploreSourceGroupsSheet(
    provider: provider,
    searchController: searchController,
  ),
);

class _ExploreSourceGroupsSheet extends StatelessWidget {
  const _ExploreSourceGroupsSheet({
    required this.provider,
    required this.searchController,
  });

  final ExploreProvider provider;
  final TextEditingController searchController;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: provider,
      builder: (context, _) {
        final userGroups = provider.orderedUserGroups;
        final validationGroups = provider.validationGroups;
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
          scrollableContent: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.only(bottom: AppGrouped.sectionGap),
            itemCount: itemCount,
            onReorderItem: (oldIndex, newIndex) => unawaited(
              _reorder(userGroups, primaryCount, oldIndex, newIndex),
            ),
            itemBuilder: (context, index) {
              if (index < primaryCount) {
                final key = index == 0
                    ? const ValueKey('all')
                    : ValueKey('group:${userGroups[index - 1]}');
                return GroupedSliceItem(
                  key: key,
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
                              provider.groupCounts[userGroups[index - 1]] ?? 0,
                          selected:
                              provider.selectedGroup == userGroups[index - 1],
                          canEdit: provider.canManageGroups,
                          dragIndex: index,
                          onTap: () =>
                              _selectGroup(context, userGroups[index - 1]),
                          onEdit: () =>
                              _editGroup(context, userGroups[index - 1]),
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
          children: const [],
        );
      },
    );
  }

  Future<void> _createGroup(BuildContext context) async {
    final name = await showSourceGroupNameDialog(context, title: '新增分組');
    if (name == null || !context.mounted) return;
    final sources = provider.sourcesForGroupEditing;
    final existingMembers = {
      for (final source in sources)
        if (source.groupTags.contains(name)) source.bookSourceUrl,
    };
    final selectedUrls = await showSourceGroupMemberPicker(
      context,
      actionLabel: '加入',
      group: name,
      sources: sources,
      selectedUrls: existingMembers,
    );
    if (selectedUrls == null || selectedUrls.isEmpty || !context.mounted) {
      return;
    }
    try {
      final candidateUrls = sources
          .map((source) => source.bookSourceUrl)
          .toSet();
      await provider.saveGroupMembers(
        group: name,
        candidateUrls: candidateUrls,
        selectedUrls: selectedUrls,
        addOnly: true,
      );
      if (!context.mounted) return;
      searchController.clear();
      provider.selectGroupAndClearSearch(name);
      Navigator.pop(context);
    } catch (error) {
      if (context.mounted) _showFailure(context, error);
    }
  }

  Future<void> _editGroup(BuildContext context, String group) async {
    if (!provider.canManageGroups) return;
    final sources = provider.sourcesForGroupEditing;
    final candidateUrls = {for (final source in sources) source.bookSourceUrl};
    final selectedUrls = {
      for (final source in sources)
        if (source.groupTags.contains(group)) source.bookSourceUrl,
    };
    final updatedUrls = await showSourceGroupMemberPicker(
      context,
      actionLabel: '編輯',
      group: group,
      sources: sources,
      selectedUrls: selectedUrls,
    );
    if (updatedUrls == null || !context.mounted) return;
    try {
      await provider.saveGroupMembers(
        group: group,
        candidateUrls: candidateUrls,
        selectedUrls: updatedUrls,
      );
      if (!context.mounted) return;
      searchController.clear();
      provider.selectGroupAndClearSearch(group);
      Navigator.pop(context);
    } catch (error) {
      if (context.mounted) _showFailure(context, error);
    }
  }

  Future<void> _reorder(
    List<String> userGroups,
    int primaryCount,
    int oldIndex,
    int newIndex,
  ) async {
    if (oldIndex <= 0 ||
        oldIndex >= primaryCount ||
        newIndex <= 0 ||
        newIndex >= primaryCount) {
      return;
    }
    final oldGroupIndex = oldIndex - 1;
    final newGroupIndex = newIndex - 1;
    final reordered = List<String>.of(userGroups);
    final group = reordered.removeAt(oldGroupIndex);
    reordered.insert(newGroupIndex, group);
    await provider.reorderUserGroups(reordered);
  }

  void _showFailure(BuildContext context, Object error) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: UiText(failureMessage('儲存分組', error))));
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
    required this.dragIndex,
    required this.onTap,
    required this.onEdit,
  });

  final String group;
  final int count;
  final bool selected;
  final bool canEdit;
  final int dragIndex;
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
        ReorderableDragStartListener(
          index: dragIndex,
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
