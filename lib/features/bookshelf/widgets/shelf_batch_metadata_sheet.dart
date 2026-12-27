import 'package:flutter/material.dart';

import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/taxonomy/book_taxonomy.dart';
import 'package:night_reader/core/taxonomy/taxonomy_display.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

const List<ShelfStatus> _shelfStatuses = [
  ShelfStatus.ongoing,
  ShelfStatus.completed,
  ShelfStatus.hiatus,
  ShelfStatus.unknown,
];

/// 多選後批次改分類／連載狀態；回傳更新的本數，取消時回傳 null。
Future<int?> showShelfBatchMetadataSheet(
  BuildContext context,
  BookshelfProvider provider,
  List<Book> books,
) {
  return AppBottomSheet.showCustom<int>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ShelfBatchMetadataSheet(provider: provider, books: books),
  );
}

class _ShelfBatchMetadataSheet extends StatefulWidget {
  const _ShelfBatchMetadataSheet({required this.provider, required this.books});

  final BookshelfProvider provider;
  final List<Book> books;

  @override
  State<_ShelfBatchMetadataSheet> createState() =>
      _ShelfBatchMetadataSheetState();
}

class _ShelfBatchMetadataSheetState extends State<_ShelfBatchMetadataSheet> {
  bool _saving = false;
  bool _categoryChanged = false;
  String? _categoryId;
  ShelfStatus? _status;

  BookTaxonomy get _taxonomy => widget.provider.taxonomy;

  String _categoryValue(BuildContext context) {
    if (_categoryChanged) {
      final path = taxonomyCategoryPathLabel(context, _taxonomy, _categoryId);
      return path.isEmpty ? context.ui('未分類') : path;
    }
    final ids = {
      for (final book in widget.books)
        widget.provider.classificationOf(book)?.categoryId,
    };
    if (ids.length != 1) return context.ui('多個分類');
    final id = ids.first;
    final path = taxonomyCategoryPathLabel(context, _taxonomy, id);
    return path.isEmpty ? context.ui('未分類') : path;
  }

  Future<void> _pickCategory() async {
    final picked = await AppBottomSheet.showCustom<_BatchCategoryPick>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ShelfBatchCategoryPicker(
        taxonomy: _taxonomy,
        categoryChanged: _categoryChanged,
        categoryId: _categoryId,
      ),
    );
    if (!mounted || picked == null) return;
    setState(() {
      _categoryChanged = picked.changed;
      _categoryId = picked.categoryId;
    });
  }

  Future<void> _save() async {
    if (_saving || (!_categoryChanged && _status == null)) return;
    setState(() => _saving = true);
    try {
      final updated = await widget.provider.batchEditShelfMetadata(
        widget.books.map((book) => book.bookUrl),
        status: _status,
        updateCategory: _categoryChanged,
        categoryId: _categoryId,
      );
      if (!mounted) return;
      Navigator.pop(context, updated);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: UiText('更新失敗')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSave = !_saving && (_categoryChanged || _status != null);
    return PopScope(
      canPop: !_saving,
      child: IgnorePointer(
        ignoring: _saving,
        child: AppBottomSheet(
          title: '分類與狀態',
          showDragHandle: false,
          maxHeightFactor: 0.84,
          trailing: GlassTextButton(
            label: _saving ? '儲存中…' : '儲存',
            emphasized: true,
            onPressed: canSave ? _save : null,
          ),
          children: [
            GroupedSection(
              margin: EdgeInsets.zero,
              topGap: 0,
              children: [
                GroupedRow(
                  title: '書架分類',
                  value: _categoryValue(context),
                  translateValue: false,
                  showChevron: true,
                  onTap: _pickCategory,
                ),
              ],
            ),
            GroupedSection(
              margin: EdgeInsets.zero,
              children: [
                const GroupedRow(title: '連載狀態', showChevron: false),
                _StatusChoiceRow(
                  label: '保持原樣',
                  selected: _status == null,
                  onTap: () => setState(() => _status = null),
                ),
                for (final status in _shelfStatuses)
                  _StatusChoiceRow(
                    label: status.label,
                    selected: _status == status,
                    onTap: () => setState(() => _status = status),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusChoiceRow extends StatelessWidget {
  const _StatusChoiceRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GroupedRow(
      title: label,
      showChevron: false,
      onTap: onTap,
      trailing: selected
          ? Icon(
              Icons.check_rounded,
              size: 20,
              color: Theme.of(context).colorScheme.primary,
            )
          : null,
    );
  }
}

class _BatchCategoryPick {
  const _BatchCategoryPick.keep() : changed = false, categoryId = null;
  const _BatchCategoryPick.clear() : changed = true, categoryId = null;
  const _BatchCategoryPick.set(this.categoryId) : changed = true;

  final bool changed;
  final String? categoryId;
}

class _ShelfBatchCategoryPicker extends StatelessWidget {
  const _ShelfBatchCategoryPicker({
    required this.taxonomy,
    required this.categoryChanged,
    required this.categoryId,
  });

  final BookTaxonomy taxonomy;
  final bool categoryChanged;
  final String? categoryId;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    Widget check() => Icon(
      Icons.check_rounded,
      size: 20,
      color: Theme.of(context).colorScheme.primary,
    );
    void addRows(String? parentId, int depth) {
      for (final category in taxonomy.childrenOf(parentId)) {
        rows.add(
          GroupedRow(
            title: taxonomyText(context, category.name),
            translateTitle: false,
            titleWidget: Padding(
              padding: EdgeInsets.only(left: depth * 16.0),
              child: UiText(
                taxonomyText(context, category.name),
                translate: false,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            leading: GroupedIconTile(
              taxonomy.childrenOf(category.id).isNotEmpty
                  ? Icons.folder_rounded
                  : Icons.label_outline_rounded,
              tint: categoryChanged && categoryId == category.path
                  ? AppTint.gold
                  : AppTint.azurite,
            ),
            trailing: categoryChanged && categoryId == category.path
                ? check()
                : null,
            showChevron: false,
            onTap: () =>
                Navigator.pop(context, _BatchCategoryPick.set(category.path)),
          ),
        );
        addRows(category.id, depth + 1);
      }
    }

    addRows(null, 0);
    return AppBottomSheet(
      title: '選擇書架分類',
      maxHeightFactor: 0.84,
      children: [
        GroupedSection(
          margin: EdgeInsets.zero,
          topGap: 0,
          children: [
            GroupedRow(
              title: '保持原樣',
              leading: const GroupedIconTile(
                Icons.radio_button_unchecked_rounded,
                tint: AppTint.azurite,
              ),
              trailing: !categoryChanged ? check() : null,
              showChevron: false,
              onTap: () =>
                  Navigator.pop(context, const _BatchCategoryPick.keep()),
            ),
            GroupedRow(
              title: '清除分類',
              leading: const GroupedIconTile(
                Icons.remove_circle_outline_rounded,
                tint: AppTint.gold,
              ),
              trailing: categoryChanged && categoryId == null ? check() : null,
              showChevron: false,
              onTap: () =>
                  Navigator.pop(context, const _BatchCategoryPick.clear()),
            ),
            ...rows,
          ],
        ),
      ],
    );
  }
}
