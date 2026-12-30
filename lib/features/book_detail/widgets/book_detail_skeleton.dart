import 'package:flutter/material.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:provider/provider.dart';

import 'book_info_intro.dart';
import 'book_info_toc_bar.dart';
import 'mine_scan_row.dart';

/// 書籍詳情頁首以下的資訊分組、簡介與目錄標題的骨架。放在 [Skeleton] 底下
/// 才會呼吸。
///
/// 只畫書架上的書（[book]）上有依據的部分：分類、字數、最新章節照真正的文字
/// 量（來源一列的書源名稱位置看書源狀態膠囊多寬，等資料，留白）；簡介有字才畫，沒有的話還不知道書源給不給，從那裡往下留白；
/// 有雷點時小說多留掃雷那一列；知道章數才畫目錄標題列。書源狀態的字與章名
/// 要等資料，留白。資料到了直接照骨架換場換成內容，不先變形。
class BookDetailSkeleton extends StatelessWidget {
  const BookDetailSkeleton({super.key, required this.book});

  /// 進頁時手上書架上的書。
  final Book book;

  static final TextStyle _headerStyle = AppTextStyles.bodyBase.copyWith(
    fontWeight: FontWeight.w600,
    height: 1.3,
  );

  @override
  Widget build(BuildContext context) {
    final total = book.totalChapterNum;
    final intro = book.getShownIntro();
    final hasMines =
        book.bookKind == BookSourceKind.novel &&
        context.select<SettingsProvider?, bool>(
          (settings) => settings?.mineWords.isNotEmpty ?? false,
        );
    return ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 書源狀態的小膠囊要等資料才知道寫什麼，留白；書源名稱排在它左邊，
          // 位置跟著它的寬度，也留白（本地書沒有膠囊，照畫）。
          _Shaped(
            BookInfoDetails(
              book: book.isLocal ? book : book.copyWith(originName: ''),
              statusChip: const SizedBox.shrink(),
              mineScan: hasMines ? MineScanRow.scanning() : null,
            ),
          ),
          if (intro.isNotEmpty) ...[
            _Shaped(BookInfoIntro(book: book)),
            if (total > 0) _tocBar('目錄（共 $total 章）'),
          ],
        ],
      ),
    );
  }

  /// 同 BookInfoTocBar：粗字寫章數，右側三顆小圓鈕，上下一樣。
  Widget _tocBar(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppGrouped.margin + AppGrouped.rowPadding,
      AppGrouped.sectionGap,
      AppGrouped.margin,
      AppGrouped.sectionGap,
    ),
    child: Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            heightFactor: 1,
            // 和目錄列一樣，字大時照可用寬度換行。
            child: SkeletonText(title, style: _headerStyle),
          ),
        ),
        for (var i = 0; i < 3; i++)
          Padding(
            padding: EdgeInsets.only(
              left: i == 0
                  ? BookInfoTocBar.buttonGap / 2
                  : BookInfoTocBar.buttonGap,
            ),
            child: const _TocButton(),
          ),
      ],
    ),
  );
}

/// 目錄標題列的小圓鈕：和真正的圓鈕同一個底，中間是圖示。
class _TocButton extends StatelessWidget {
  const _TocButton();

  static const double _size = BookInfoTocBar.buttonSize;
  static const double _iconSize = BookInfoTocBar.iconSize;

  @override
  Widget build(BuildContext context) {
    final fill = AppChrome.of(context).glassTint;
    return SizedBox(
      width: _size,
      child: SkeletonShapes(
        height: _size,
        shapes: (_) => [
          SkeletonShape(
            Offset.zero & const Size.square(_size),
            radius: const BorderRadius.all(Radius.circular(_size / 2)),
            fill: fill,
          ),
          ...groupedGlyphShape(_iconSize).marksAt(
            const Offset((_size - _iconSize) / 2, (_size - _iconSize) / 2),
          ),
        ],
      ),
    );
  }
}

/// [item] 的骨架：照它排出來的字與元件（[GroupedItemShape.of]），分組卡片
/// 的底照卡片的範圍鋪。
class _Shaped extends StatelessWidget {
  const _Shaped(this.item);

  final Widget item;

  @override
  Widget build(BuildContext context) {
    final card = AppChrome.of(context).groupedSurface;
    return LayoutBuilder(
      builder: (context, constraints) {
        final shape = GroupedItemShape.of(
          item,
          context: context,
          width: constraints.maxWidth,
        );
        return SkeletonShapes(
          height: shape.height,
          shapes: (_) => [
            if (shape.card case final rect?)
              SkeletonShape(rect, radius: AppGrouped.cardRadius, fill: card),
            ...shape.marks,
          ],
        );
      },
    );
  }
}
