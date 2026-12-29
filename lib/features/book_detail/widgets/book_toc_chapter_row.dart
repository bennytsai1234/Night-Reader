import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/book/locked_chapter_icon.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import '../book_detail_provider.dart';

/// 書籍詳情目錄的第 [row] 列（[BookDetailProvider.filteredChapters]）：分卷
/// 或章節。頁面與資料到了之後的骨架（`BookDetailSkeleton`）用同一個，骨架
/// 照它排。[onOpen] 是點了章節，[onToggleVolume] 是點了第幾個分卷（連同
/// 那一列），
/// [volumeMotion] 是分卷展開、收起的動畫。
Widget bookTocRow(
  BuildContext context,
  BookDetailProvider provider,
  int row, {
  ValueChanged<BookChapter>? onOpen,
  RowMotion<int>? volumeMotion,
  void Function(BuildContext title, int position)? onToggleVolume,
}) {
  final chapter = provider.filteredChapters[row];
  final position = provider.displayPositionAt(row);
  final volumes = provider.tocVolumes;
  if (chapter.isVolume) {
    return TocVolumeRow(
      title: context.zh(provider.tocTitleAt(row)),
      count: volumes.countOf(position),
      collapsed: provider.groupsVolumes
          ? provider.isVolumeCollapsed(position)
          : null,
      turn: provider.groupsVolumes
          ? volumeMotion?.turnOf(
              position,
              open: !provider.isVolumeCollapsed(position),
            )
          : null,
      onToggle: onToggleVolume == null
          ? null
          : () => onToggleVolume(context, position),
    );
  }
  return BookTocChapterRow(
    title: context.zh(provider.tocTitleAt(row)),
    indented: provider.groupsVolumes && volumes.volumeOf(position) >= 0,
    isCurrent: chapter.index == provider.book.chapterIndex,
    isLocked: chapter.isLocked,
    onTap: onOpen == null ? null : () => onOpen(chapter),
  );
}

/// 目錄的一列章節：目前閱讀章節以主色加粗，右側「目前」；付費還沒買的章節
/// 右側鎖頭，目前這章是付費章節時也只畫鎖頭（章名照樣主色加粗）。
class BookTocChapterRow extends StatelessWidget implements GroupedSkeletonItem {
  const BookTocChapterRow({
    super.key,
    required this.title,
    required this.indented,
    required this.isCurrent,
    required this.isLocked,
    required this.onTap,
  });

  final String title;

  /// 卷內的章往右縮一個字（目錄照卷分組時）。
  final bool indented;
  final bool isCurrent;
  final bool isLocked;
  final VoidCallback? onTap;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => _row(context).skeletonShape(context, width: width);

  @override
  Widget build(BuildContext context) => _row(context);

  GroupedRow _row(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GroupedRow(
      title: title,
      translateTitle: false,
      titleWidget: Padding(
        padding: EdgeInsets.only(left: indented ? tocChapterIndent : 0),
        child: DragOverflowText(
          child: UiText(
            title,
            translate: false,
            maxLines: 1,
            style: AppTextStyles.bodyBase.copyWith(
              height: 1.3,
              color: isCurrent ? scheme.primary : scheme.onSurface,
              fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
      showChevron: false,
      trailing: isLocked
          ? const LockedChapterIcon()
          : isCurrent
          ? UiText(
              '目前',
              style: AppTextStyles.labelSm.copyWith(color: scheme.primary),
            )
          : null,
      onTap: onTap,
    );
  }
}

/// 目錄一列的高度（含下面的分隔線）：書籍詳情、閱讀器與借源面板的目錄都一樣，
/// 分卷和章節也一樣。一般字級 48，字放大到放不下（[GroupedRow] 的上下內距加
/// 一行章名）時跟著長高。閱讀器與借源面板的捲動定位用同一個值換算。
double tocRowExtentOf(BuildContext context) => math.max(
  48.0,
  AppSpacing.md * 2 +
      MediaQuery.textScalerOf(context).scale(AppTextStyles.bodyBase.fontSize!) *
          1.3 +
      2,
);
