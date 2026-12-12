import 'dart:async';

import 'package:night_reader/core/exception/user_error.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';

import 'source_manager_provider.dart';

import 'package:night_reader/core/chinese/ui_language.dart';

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
                primaryAction: AppStateAction(
                  label: '新增分組',
                  icon: Icons.add,
                  onPressed: mutationEnabled
                      ? () => _showEditDialog(context)
                      : null,
                ),
              ),
            );
          }

          return SwipeActionsGroup(
            child: GroupedListView(
              children: [
                GroupedSection(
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
                          onMenu: (rowContext) =>
                              _showGroupMenu(rowContext, provider, group),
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

  Future<void> _showGroupMenu(
    BuildContext rowContext,
    SourceManagerProvider provider,
    String group,
  ) async {
    final action = await showGlassMenu<String>(
      context: rowContext,
      anchor: globalRectOf(rowContext),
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
    if (action == null || !rowContext.mounted) return;
    switch (action) {
      case 'share':
        _shareGroup(rowContext, provider, group);
      case 'rename':
        await _showEditDialog(rowContext, oldName: group);
      case 'delete':
        await _confirmDelete(rowContext, provider, group);
    }
  }

  void _shareGroup(
    BuildContext context,
    SourceManagerProvider p,
    String groupName,
  ) async {
    final urls = p.sourceUrlsInGroup(groupName);

    if (urls.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: UiText('該分組下無書源')));
      return;
    }

    try {
      await p.shareSourcesByUrls(urls, fileName: '$groupName.legado');
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: UiText(failureMessage('分享分組', error))),
        );
      }
    }
  }

  Future<void> _showEditDialog(BuildContext context, {String? oldName}) async {
    final provider = context.read<SourceManagerProvider>();
    final pageContext = context;
    String? inputError;
    await showStatefulAppAlert<void>(
      context: context,
      fieldTexts: [oldName ?? ''],
      builder: (dialogContext, setDialogState, fields) {
        Future<void> confirm() async {
          final name = fields.single.text.trim();
          if (name.isEmpty) {
            setDialogState(() => inputError = '請輸入分組名稱');
            return;
          }
          Navigator.pop(dialogContext);
          try {
            if (oldName == null) {
              // 分組由書源組成：接著選要放進這個分組的書源，沒選就不建立。
              final urls = await Navigator.push<Set<String>>(
                pageContext,
                MaterialPageRoute(
                  builder: (_) => _GroupSourcePickerPage(
                    group: name,
                    sources: provider.allSources,
                  ),
                ),
              );
              if (urls == null || urls.isEmpty) {
                // 分組由書源組成，沒選書源就不建立；離開時說一聲，名字不是
                // 悄悄白打。
                if (pageContext.mounted) {
                  ScaffoldMessenger.of(
                    pageContext,
                  ).showSnackBar(SnackBar(content: UiText('沒選書源，沒有建立「$name」')));
                }
                return;
              }
              await provider.selectionAddToGroups(urls, name);
            } else {
              await provider.renameGroup(oldName, name);
            }
          } catch (error) {
            if (pageContext.mounted) {
              ScaffoldMessenger.of(pageContext).showSnackBar(
                SnackBar(content: UiText(failureMessage('儲存分組', error))),
              );
            }
          }
        }

        return AppAlert<bool>(
          title: oldName == null ? '新增分組' : '重新命名分組',
          onAction: (confirmed) =>
              confirmed ? confirm() : Navigator.pop(dialogContext),
          content: AlertTextField(
            controller: fields.single,
            autofocus: true,
            errorText: inputError,
            onChanged: (_) {
              if (inputError != null) {
                setDialogState(() => inputError = null);
              }
            },
            onSubmitted: (_) => unawaited(confirm()),
          ),
          actions: const [
            AppAlertAction(label: '取消', value: false),
            AppAlertAction(label: '確定', value: true, isDefault: true),
          ],
        );
      },
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    SourceManagerProvider provider,
    String name,
  ) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除分組「$name」？',
      message: '書源不會刪除，只拿掉這個分組。',
      confirmLabel: '刪除',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await provider.deleteGroup(name);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: UiText(failureMessage('刪除分組', error))),
        );
      }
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

/// 新增分組時選擇要加入的書源；回傳選中的書源網址。
class _GroupSourcePickerPage extends StatefulWidget {
  const _GroupSourcePickerPage({required this.group, required this.sources});

  final String group;
  final List<BookSource> sources;

  @override
  State<_GroupSourcePickerPage> createState() => _GroupSourcePickerPageState();
}

class _GroupSourcePickerPageState extends State<_GroupSourcePickerPage> {
  final _searchController = TextEditingController();
  final Set<String> _selected = <String>{};
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.toLowerCase();
    final sources = query.isEmpty
        ? widget.sources
        : widget.sources
              .where(
                (s) =>
                    s.bookSourceName.toLowerCase().contains(query) ||
                    s.bookSourceUrl.toLowerCase().contains(query),
              )
              .toList();
    final padding = MediaQuery.paddingOf(context);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        title: '${context.ui('加入')}「${widget.group}」',
        translateTitle: false,
        actions: [
          GlassTextButton(
            label: _selected.isEmpty ? '完成' : '完成（${_selected.length}）',
            emphasized: true,
            onPressed: _selected.isEmpty
                ? null
                : () => Navigator.pop(context, Set<String>.of(_selected)),
          ),
        ],
        bottom: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
          child: SearchField(
            controller: _searchController,
            hintText: '搜尋書源名稱、網址',
            glass: true,
            onChanged: (value) => setState(() => _query = value.trim()),
          ),
        ),
        bottomHeight: SearchField.height,
      ),
      body: Builder(
        builder: (bodyContext) {
          final bodyPadding = MediaQuery.paddingOf(bodyContext);
          return ListView.builder(
            padding:
                EdgeInsets.only(
                  top: bodyPadding.top,
                  bottom: padding.bottom + AppGrouped.sectionGap,
                ) +
                ReadableWidth.insetOf(context),
            itemCount: sources.length,
            itemBuilder: (context, index) {
              final source = sources[index];
              final url = source.bookSourceUrl;
              return GroupedSliceItem(
                index: index,
                count: sources.length,
                child: GroupedCheckRow(
                  translate: false,
                  title: source.bookSourceName,
                  subtitle: url,
                  selected: _selected.contains(url),
                  onTap: () => setState(() {
                    if (!_selected.remove(url)) _selected.add(url);
                  }),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
