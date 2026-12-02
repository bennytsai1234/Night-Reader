import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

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
        return AppBottomSheet(
          title: '書架分組',
          trailing: GlassIconButton(
            icon: Icons.add_rounded,
            tooltip: '新增分組',
            onPressed: () => _createGroup(context, provider),
          ),
          children: [
            GroupedSection(
              children: [
                for (final (index, group) in provider.groups.indexed)
                  _ShelfGroupRow(
                    provider: provider,
                    group: group,
                    index: index,
                  ),
                _addRow(context, provider),
              ],
            ),
          ],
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
      onTap: () => _showGroupMenu(context, provider, group, index),
      onLongPress: () => _showGroupMenu(context, provider, group, index),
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

Future<void> _showGroupMenu(
  BuildContext rowContext,
  BookshelfProvider provider,
  BookGroup group,
  int index,
) async {
  final action = await showGlassMenu<String>(
    context: rowContext,
    anchor: globalRectOf(rowContext),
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
  if (action == null || !rowContext.mounted) return;
  switch (action) {
    case 'rename':
      await _renameGroup(rowContext, provider, group);
    case 'up':
      await provider.moveGroup(group, -1);
    case 'down':
      await provider.moveGroup(group, 1);
    case 'delete':
      await _deleteGroup(rowContext, provider, group);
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
    destructive: true,
  );
  if (!confirmed || !context.mounted) return;
  try {
    await provider.deleteGroup(group);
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
    builder: (dialogContext, setDialogState, fields) => AppAlert<bool>(
      title: title,
      onAction: (confirmed) {
        if (!confirmed) {
          Navigator.pop(dialogContext);
          return;
        }
        final name = fields.single.text.trim();
        if (name.isEmpty) {
          setDialogState(() => inputError = '請輸入分組名稱');
          return;
        }
        Navigator.pop(dialogContext, name);
      },
      content: AlertTextField(
        controller: fields.single,
        autofocus: true,
        errorText: inputError,
        onChanged: (_) {
          if (inputError != null) {
            setDialogState(() => inputError = null);
          }
        },
      ),
      actions: const [
        AppAlertAction(label: '取消', value: false),
        AppAlertAction(label: '確定', value: true, isDefault: true),
      ],
    ),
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
  late final Set<int> _selected;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.addOnly) {
      // 多選是加入：不預先勾書上現有的分組，按完成只把這次勾的加進去。
      _selected = <int>{};
      return;
    }
    // 單本：照書上現在的分組勾，取消勾選就是移出。
    final group = widget.books.isEmpty ? 0 : widget.books.first.group;
    _selected = {
      for (final item in widget.provider.groups)
        if (group & item.groupId != 0) item.groupId,
    };
  }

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
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: UiText(message)));
}

void _showFailure(BuildContext context, String action, Object error) {
  _showMessage(context, failureMessage(action, error));
}
