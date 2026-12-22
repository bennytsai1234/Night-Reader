import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 書架分組管理：新增、改名、調整順序、刪除。刪除只拿掉分組與書的歸屬，
/// 不會刪書。
Future<void> showShelfGroupsSheet(
  BuildContext context,
  BookshelfProvider provider,
) {
  return AppBottomSheet.showCustom<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ShelfGroupsSheet(provider: provider),
  );
}

/// 把一本或好幾本書加進／移出分組；回傳是否按了「完成」。
///
/// [addOnly] 是多選的「加入分組」：每一本原本待的分組都留著，只把這次勾的
/// 加進去（同 Legado）；單本長按的「加入分組」照書上現在的分組勾，取消勾選
/// 就是移出。
Future<bool> showBookGroupsSheet(
  BuildContext context,
  BookshelfProvider provider,
  List<Book> books, {
  bool addOnly = false,
}) async {
  final applied = await AppBottomSheet.showCustom<bool>(
    context: context,
    isScrollControlled: true,
    builder: (_) =>
        _BookGroupsSheet(provider: provider, books: books, addOnly: addOnly),
  );
  return applied ?? false;
}

class _ShelfGroupsSheet extends StatelessWidget {
  const _ShelfGroupsSheet({required this.provider});

  final BookshelfProvider provider;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: provider,
      builder: (context, _) {
        return DragReorder(
          ids: [for (final group in provider.groups) group.groupId],
          onReorder: (move) =>
              _reorderGroups(context, () => provider.reorderGroup(move)),
          look: const DragReorderLook.section(
            separatorIndent: AppGrouped.separatorIndentWithIcon,
          ),
          child: AppBottomSheet(
            title: '書架分組',
            children: [
              GroupedSection(
                separatorIndent: DragReorderLook.sectionSeparator,
                children: [
                  for (final (index, group) in provider.groups.indexed)
                    DragReorderItem(
                      key: ValueKey(group.groupId),
                      id: group.groupId,
                      onHold: (rect) =>
                          _showGroupMenu(context, rect, provider, group, index),
                      child: _ShelfGroupRow(
                        provider: provider,
                        group: group,
                        index: index,
                      ),
                    ),
                  DragReorderItem(id: 'add', child: _addRow(context, provider)),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 分組列自己取列上的位置開選單（錨點才是那一列，不是整個面板）。
class _ShelfGroupRow extends StatelessWidget implements GroupedRowLike {
  const _ShelfGroupRow({
    required this.provider,
    required this.group,
    required this.index,
  });

  final BookshelfProvider provider;
  final BookGroup group;
  final int index;

  @override
  bool get hasLeading => true;

  @override
  Widget build(BuildContext context) {
    void showMenu() =>
        _showGroupMenu(context, globalRectOf(context), provider, group, index);
    return GroupedRow(
      translateTitle: false,
      title: group.groupName,
      leading: const GroupedIconTile(Icons.folder_rounded, tint: AppTint.gold),
      trailing: Icon(
        Icons.more_horiz_rounded,
        size: 20,
        color: AppChrome.of(context).sectionText,
      ),
      showChevron: false,
      onTap: showMenu,
      onLongPress: showMenu,
    );
  }
}

GroupedRow _addRow(BuildContext context, BookshelfProvider provider) {
  return GroupedRow(
    accent: true,
    title: '新增分組',
    leading: const GroupedIconTile(Icons.add_rounded, tint: AppTint.gold),
    showChevron: false,
    onTap: () => _createGroup(context, provider),
  );
}

Future<void> _reorderGroups(
  BuildContext context,
  Future<void> Function() reorder,
) async {
  try {
    await reorder();
  } catch (error) {
    if (context.mounted) _showFailure(context, '調整分組順序', error);
  }
}

/// [anchor] 是那一列在螢幕上的範圍。
Future<void> _showGroupMenu(
  BuildContext context,
  Rect anchor,
  BookshelfProvider provider,
  BookGroup group,
  int index,
) async {
  final action = await showGlassMenu<String>(
    context: context,
    anchor: anchor,
    entries: [
      const GlassMenuItem(
        value: 'rename',
        label: '重新命名',
        icon: Icons.edit_outlined,
      ),
      GlassMenuItem(
        value: 'up',
        label: '上移',
        icon: Icons.arrow_upward_rounded,
        enabled: index > 0,
      ),
      GlassMenuItem(
        value: 'down',
        label: '下移',
        icon: Icons.arrow_downward_rounded,
        enabled: index < provider.groups.length - 1,
      ),
      const GlassMenuDivider(),
      const GlassMenuItem(
        value: 'delete',
        label: '刪除分組',
        icon: Icons.delete_outline_rounded,
        destructive: true,
      ),
    ],
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case 'rename':
      await _renameGroup(context, provider, group);
    case 'up':
      await _reorderGroups(context, () => provider.moveGroup(group, -1));
    case 'down':
      await _reorderGroups(context, () => provider.moveGroup(group, 1));
    case 'delete':
      await _deleteGroup(context, provider, group);
  }
}

Future<void> _createGroup(
  BuildContext context,
  BookshelfProvider provider,
) async {
  final name = await _askGroupName(context, title: '新增分組');
  if (name == null || !context.mounted) return;
  try {
    final group = await provider.createGroup(name);
    if (group == null && context.mounted) {
      _showMessage(context, '分組已達上限');
    }
  } catch (error) {
    if (context.mounted) _showFailure(context, '建立分組', error);
  }
}

Future<void> _renameGroup(
  BuildContext context,
  BookshelfProvider provider,
  BookGroup group,
) async {
  final name = await _askGroupName(
    context,
    title: '重新命名分組',
    initial: group.groupName,
  );
  if (name == null || !context.mounted || name == group.groupName) return;
  try {
    await provider.renameGroup(group, name);
  } catch (error) {
    if (context.mounted) _showFailure(context, '重新命名分組', error);
  }
}

Future<void> _deleteGroup(
  BuildContext context,
  BookshelfProvider provider,
  BookGroup group,
) async {
  final confirmed = await showAppConfirm(
    context: context,
    title: '刪除分組「${group.groupName}」？',
    message: '書不會刪除，只拿掉這個分組。',
    confirmLabel: '刪除',
  );
  if (!confirmed || !context.mounted) return;
  // [context] 是這個分組的那一列，刪掉後就不在畫面上了，先取好提示。
  final notices = AppNotice.of(context);
  try {
    await provider.deleteGroup(group);
    notices.show('已刪除分組');
  } catch (error) {
    if (context.mounted) _showFailure(context, '刪除分組', error);
  }
}

Future<String?> _askGroupName(
  BuildContext context, {
  required String title,
  String? initial,
}) {
  String? inputError;
  return showStatefulAppAlert<String>(
    context: context,
    fieldTexts: [initial ?? ''],
    builder: (dialogContext, setDialogState, fields) {
      void confirm() {
        final name = fields.single.text.trim();
        if (name.isEmpty) {
          setDialogState(() => inputError = '請輸入分組名稱');
          return;
        }
        Navigator.pop(dialogContext, name);
      }

      return AppAlert<bool>(
        title: title,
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
          onSubmitted: (_) => confirm(),
        ),
        actions: const [
          AppAlertAction(label: '取消', value: false),
          AppAlertAction(label: '確定', value: true),
        ],
      );
    },
  );
}

class _BookGroupsSheet extends StatefulWidget {
  const _BookGroupsSheet({
    required this.provider,
    required this.books,
    required this.addOnly,
  });

  final BookshelfProvider provider;
  final List<Book> books;
  final bool addOnly;

  @override
  State<_BookGroupsSheet> createState() => _BookGroupsSheetState();
}

class _BookGroupsSheetState extends State<_BookGroupsSheet> {
  // 多選只加入新分組，單本則能改變已有的歸屬。
  late final Set<int> _initial = {
    if (!widget.addOnly && widget.books.isNotEmpty)
      for (final item in widget.provider.groups)
        if (widget.books.first.group & item.groupId != 0) item.groupId,
  };
  late final Set<int> _selected = {..._initial};
  bool _saving = false;

  void _toggle(int groupId) {
    setState(() {
      if (!_selected.remove(groupId)) _selected.add(groupId);
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final urls = [for (final book in widget.books) book.bookUrl];
      if (widget.addOnly) {
        await widget.provider.addBooksToGroups(urls, _selected);
      } else {
        await widget.provider.setBookGroups(urls, _selected);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() => _saving = false);
        _showFailure(context, '儲存分組', error);
      }
    }
  }

  Future<void> _createGroup() async {
    final name = await _askGroupName(context, title: '新增分組');
    if (name == null || !mounted) return;
    try {
      final group = await widget.provider.createGroup(name);
      if (group == null) {
        if (mounted) _showMessage(context, '分組已達上限');
        return;
      }
      setState(() => _selected.add(group.groupId));
    } catch (error) {
      if (mounted) _showFailure(context, '建立分組', error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.provider,
      builder: (context, _) => AppBottomSheet(
        title: '加入分組',
        dirty: !setEquals(_initial, _selected),
        saving: _saving,
        trailing: GlassTextButton(
          label: '完成',
          emphasized: true,
          onPressed: _saving ? null : _save,
        ),
        children: [
          GroupedSection(
            children: [
              for (final group in widget.provider.groups)
                GroupedCheckRow(
                  translate: false,
                  title: group.groupName,
                  exclusive: false,
                  leading: const GroupedIconTile(
                    Icons.folder_rounded,
                    tint: AppTint.gold,
                  ),
                  selected: _selected.contains(group.groupId),
                  onTap: _saving ? null : () => _toggle(group.groupId),
                ),
              GroupedRow(
                accent: true,
                title: '新增分組',
                leading: const GroupedIconTile(
                  Icons.add_rounded,
                  tint: AppTint.gold,
                ),
                showChevron: false,
                enabled: !_saving,
                onTap: _createGroup,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

void _showMessage(BuildContext context, String message) {
  AppNotice.of(context).show(message);
}

void _showFailure(BuildContext context, String action, Object error) {
  _showMessage(context, failureMessage(action, error));
}
