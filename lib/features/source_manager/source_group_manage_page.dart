import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';

import 'source_manager_provider.dart';
import 'widgets/source_group_dialogs.dart';

class SourceGroupManagePage extends StatelessWidget {
  const SourceGroupManagePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        title: '書源分組管理',
        actions: [
          Consumer<SourceManagerProvider>(
            builder: (context, provider, _) => GlassIconButton(
              icon: Icons.add_rounded,
              tooltip: '新增分組',
              onPressed: provider.isMutationBusy
                  ? null
                  : () => _showEditDialog(context),
            ),
          ),
        ],
      ),
      body: Consumer<SourceManagerProvider>(
        builder: (context, provider, child) {
          final groups = provider.userGroups;
          final mutationEnabled = !provider.isMutationBusy;

          if (groups.isEmpty) {
            return Padding(
              padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
              child: AppStateView(
                icon: Icons.folder_outlined,
                title: '尚未建立自訂分組',
                actions: [
                  AppStateAction(
                    label: '新增分組',
                    icon: Icons.add_rounded,
                    onPressed: mutationEnabled
                        ? () => _showEditDialog(context)
                        : null,
                  ),
                ],
              ),
            );
          }

          return SwipeActionsGroup(
            child: GroupedListView(
              children: [
                GroupedSection(
                  sliced: true,
                  children: [
                    for (final group in groups)
                      SwipeActions(
                        key: ValueKey(group),
                        enabled: mutationEnabled,
                        leading: [
                          SwipeAction(
                            label: '分享',
                            icon: Icons.share_outlined,
                            color: AppTint.azurite.color,
                            onPressed: () =>
                                _shareGroup(context, provider, group),
                          ),
                        ],
                        trailing: [
                          SwipeAction(
                            label: '重新命名',
                            icon: Icons.edit_outlined,
                            color: AppTint.tea.color,
                            onPressed: () =>
                                _showEditDialog(context, oldName: group),
                          ),
                          SwipeAction(
                            label: '刪除',
                            icon: Icons.delete_outline_rounded,
                            color: AppTint.rust.color,
                            destructive: true,
                            onPressed: () =>
                                _confirmDelete(context, provider, group),
                          ),
                        ],
                        child: _GroupRow(
                          group: group,
                          enabled: mutationEnabled,
                          onMenu: (row) =>
                              _showGroupMenu(context, row, provider, group),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// [context] 是整頁的：選單從 [row] 那一列長出來，選完要接著做的事不能靠
  /// 那一列，鍵盤把清單縮短時它可能已經收掉了。
  Future<void> _showGroupMenu(
    BuildContext context,
    BuildContext row,
    SourceManagerProvider provider,
    String group,
  ) async {
    final action = await showGlassMenu<String>(
      context: context,
      anchor: globalRectOf(row),
      entries: const [
        GlassMenuItem(
          value: 'share',
          label: '分享此分組書源',
          icon: Icons.share_outlined,
        ),
        GlassMenuItem(
          value: 'rename',
          label: '重新命名分組',
          icon: Icons.edit_outlined,
        ),
        GlassMenuDivider(),
        GlassMenuItem(
          value: 'delete',
          label: '刪除分組',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );
    if (action == null || !context.mounted) return;
    // 選單開著時分組可能被別處拿掉（例如同步），沒有東西可做。
    if (!provider.userGroups.contains(group)) return;
    switch (action) {
      case 'share':
        _shareGroup(context, provider, group);
      case 'rename':
        await _showEditDialog(context, oldName: group);
      case 'delete':
        await _confirmDelete(context, provider, group);
    }
  }

  void _shareGroup(
    BuildContext context,
    SourceManagerProvider p,
    String groupName,
  ) async {
    final urls = p.sourceUrlsInGroup(groupName);

    if (urls.isEmpty) {
      AppNotice.of(context).show('這個分組沒有書源');
      return;
    }

    try {
      await p.shareSourcesByUrls(urls, fileName: '$groupName.legado');
    } catch (error) {
      if (context.mounted) {
        AppNotice.of(context).show(failureMessage('分享分組', error));
      }
    }
  }

  Future<void> _showEditDialog(BuildContext context, {String? oldName}) async {
    final provider = context.read<SourceManagerProvider>();
    final name = await showSourceGroupNameDialog(
      context,
      title: oldName == null ? '新增分組' : '重新命名分組',
      initial: oldName,
    );
    if (name == null || !context.mounted || name == oldName) return;
    try {
      if (oldName == null) {
        // 分組由書源組成：選完至少一個成員才寫入資料庫。
        final urls = await showSourceGroupMemberPicker(
          context,
          actionLabel: '加入',
          group: name,
          sources: provider.allSources,
        );
        if (urls == null || urls.isEmpty) {
          if (context.mounted) {
            AppNotice.of(context).show('沒選書源，沒有建立「$name」');
          }
          return;
        }
        await provider.selectionAddToGroups(urls, name);
      } else {
        await provider.renameGroup(oldName, name);
      }
    } catch (error) {
      if (context.mounted) {
        AppNotice.of(context).show(failureMessage('儲存分組', error));
      }
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    SourceManagerProvider provider,
    String name,
  ) async {
    final notices = AppNotice.of(context);
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除分組「$name」？',
      message: '書源不會刪除，只拿掉這個分組。',
      confirmLabel: '刪除',
    );
    if (!confirmed || !provider.userGroups.contains(name)) return;
    try {
      await provider.deleteGroup(name);
      // 確認框開著時清單被別的工作占住（例如開始校驗）就不會刪，不能說刪了。
      if (!provider.userGroups.contains(name)) notices.show('已刪除分組');
    } catch (error) {
      notices.show(failureMessage('刪除分組', error));
    }
  }
}

/// 分組列：不透明底讓滑動動作藏在列下方；選單錨點取列本身的範圍。
class _GroupRow extends StatelessWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const _GroupRow({
    required this.group,
    required this.enabled,
    required this.onMenu,
  });

  final String group;
  final bool enabled;
  final ValueChanged<BuildContext> onMenu;

  @override
  bool get hasLeading => true;

  GroupedRow _row(BuildContext context) => GroupedRow(
    translateTitle: false,
    title: group,
    leading: const GroupedIconTile(Icons.folder_rounded, tint: AppTint.gold),
    enabled: enabled,
    showChevron: false,
    onTap: () => onMenu(context),
    onLongPress: () => onMenu(context),
  );

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => _row(context).skeletonShape(context, width: width);

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppChrome.of(context).groupedSurface,
      child: _row(context),
    );
  }
}
